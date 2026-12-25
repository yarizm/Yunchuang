import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:epubx/epubx.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as path;
import 'package:xml/xml.dart' as xml;

import '../models/html_text_document.dart';
import 'txt_parser.dart';

class EpubLinkTarget {
  final int chapterIndex;
  final String? anchor;

  const EpubLinkTarget({
    required this.chapterIndex,
    this.anchor,
  });
}

class _ExtractedEpubChapter {
  final String? fileName;
  final String title;
  final String content;

  const _ExtractedEpubChapter({
    required this.fileName,
    required this.title,
    required this.content,
  });
}

class _OpfManifestEntry {
  final String id;
  final String href;
  final String mediaType;
  final Set<String> properties;

  const _OpfManifestEntry({
    required this.id,
    required this.href,
    required this.mediaType,
    required this.properties,
  });
}

/// Parses EPUB files into chapters and metadata using `epubx` plus direct OPF /
/// EPUB 3 `<nav>` / `<spine>` extraction so nested subchapters and pure EPUB 3
/// books without `toc.ncx` never lose chapters.
class EpubParser {
  static const backgroundStripThresholdChars = 64 * 1024;

  /// 从 EPUB 里找封面图的字节。
  ///
  /// 之前依赖 epubx 的 `CoverImage`，它只认 EPUB2 的 `<meta name="cover">`
  /// 且要把图解码一遍，解不开就当没有封面；更糟的是拿到之后取的却是
  /// `Images` 里的**第一张**图——插图本的封面就成了随便哪张插图。这里直接
  /// 按规范找：EPUB3 的 `properties="cover-image"`、EPUB2 的 meta 指向的
  /// manifest 项，都没有再退到文件名带 cover 的图。字节原样返回，不解码。
  static List<int>? findCoverBytes(EpubBook epub) {
    final images = epub.Content?.Images;
    if (images == null || images.isEmpty) return null;
    final manifest = epub.Schema?.Package?.Manifest?.Items ?? const [];
    final metaItems = epub.Schema?.Package?.Metadata?.MetaItems ?? const [];

    String? href;
    for (final item in manifest) {
      final properties =
          item.Properties?.toLowerCase().split(RegExp(r'\s+')) ?? const [];
      if (properties.contains('cover-image')) {
        href = item.Href;
        break;
      }
    }
    if (href == null) {
      for (final meta in metaItems) {
        if (meta.Name?.toLowerCase() != 'cover') continue;
        final id = meta.Content;
        if (id == null || id.isEmpty) continue;
        for (final item in manifest) {
          if (item.Id == id) {
            href = item.Href;
            break;
          }
        }
        if (href != null) break;
      }
    }
    href ??= images.keys.cast<String?>().firstWhere(
          (key) => key!.toLowerCase().contains('cover'),
          orElse: () => null,
        );
    if (href == null) return null;

    // Images 的键是 manifest 里的 href；个别生成器会在 manifest 里写成
    // 相对路径而键里带目录，按文件名结尾再兜一次。
    final direct = images[href]?.Content;
    if (direct != null && direct.isNotEmpty) return direct;
    final fileName = href.split('/').last.toLowerCase();
    for (final entry in images.entries) {
      if (entry.key.toLowerCase().endsWith(fileName)) {
        final bytes = entry.value.Content;
        if (bytes != null && bytes.isNotEmpty) return bytes;
      }
    }
    return null;
  }

  static Future<
      ({
        ParsedMetadata metadata,
        List<ParsedChapter> chapters,
        List<int>? coverBytes
      })> parseFile(String filePath) async {
    final bytes = await File(filePath).readAsBytes();
    return parseBytes(bytes);
  }

  static Future<
      ({
        ParsedMetadata metadata,
        List<ParsedChapter> chapters,
        List<int>? coverBytes
      })> parseBytes(List<int> bytes) async {
    final parsed = await _extractBookFromBytes(bytes);
    return (
      metadata: parsed.metadata,
      chapters: [
        for (var i = 0; i < parsed.chapters.length; i++)
          ParsedChapter(
            title: parsed.chapters[i].title,
            content: parsed.chapters[i].content,
            sortOrder: i,
          ),
      ],
      coverBytes: parsed.coverBytes,
    );
  }

  /// Converts chapter HTML to the exact text used by rendering and locators.
  static String stripHtml(String html) {
    return parseHtmlTextDocument(html).plainText;
  }

  static Future<List<String>> stripHtmlBatch(
    Iterable<String> htmlDocuments, {
    int isolateThresholdChars = backgroundStripThresholdChars,
  }) async {
    final documents = htmlDocuments.toList(growable: false);
    if (documents.isEmpty) return const [];
    var totalChars = 0;
    for (final document in documents) {
      totalChars += document.length;
    }
    if (isolateThresholdChars > 0 && totalChars < isolateThresholdChars) {
      return documents.map(stripHtml).toList(growable: false);
    }
    return Isolate.run(
      () => documents.map(stripHtml).toList(growable: false),
    );
  }

  static Future<List<String?>> readChapterFileNames(String filePath) {
    return Isolate.run(() async {
      final bytes = await File(filePath).readAsBytes();
      final parsed = await _extractBookFromBytes(bytes);
      return [for (final chapter in parsed.chapters) chapter.fileName];
    });
  }

  /// 按章节相对路径从 EPUB 压缩包按需提取单张图片字节（或解析 `data:image/` 内联图），
  /// 不将整本电子书所有资源一次性常驻内存。
  static Future<Uint8List?> loadImageBytes(
    String epubFilePath, {
    required String? chapterFileName,
    required String imageSrc,
  }) async {
    final rawSrc = imageSrc.trim();
    if (rawSrc.isEmpty || rawSrc.startsWith('//')) return null;
    if (rawSrc.toLowerCase().startsWith('data:image/')) {
      try {
        return UriData.parse(rawSrc).contentAsBytes();
      } catch (_) {
        return null;
      }
    }

    Uri uri;
    try {
      uri = Uri.parse(rawSrc);
    } on FormatException {
      return null;
    }
    if (uri.hasScheme) return null;
    final hrefPath = _decodeUriComponent(uri.path).trim();
    if (hrefPath.isEmpty) return null;

    final file = File(epubFilePath);
    if (!await file.exists()) return null;

    return Isolate.run(() async {
      final input = InputFileStream(epubFilePath);
      try {
        final archive = ZipDecoder().decodeBuffer(input);
        final rootFilePath = _findRootFilePath(archive);
        final opfDir = rootFilePath == null ? '' : _posixDir(rootFilePath);

        String opfRelative;
        if (hrefPath.startsWith('/')) {
          opfRelative = _normalizeEpubPath(hrefPath.substring(1));
        } else if (chapterFileName != null &&
            chapterFileName.trim().isNotEmpty) {
          final chapterDir = _posixDir(_normalizeEpubPath(chapterFileName));
          opfRelative = _normalizeEpubPath(
            chapterDir.isEmpty
                ? hrefPath
                : path.posix.join(chapterDir, hrefPath),
          );
        } else {
          opfRelative = _normalizeEpubPath(hrefPath);
        }
        final archiveRelative = _normalizeEpubPath(
          opfDir.isEmpty ? opfRelative : path.posix.join(opfDir, opfRelative),
        );

        final entry = _findArchiveEntry(
          archive,
          candidates: [archiveRelative, opfRelative],
        );
        if (entry == null) return null;
        final content = entry.content as List<int>;
        if (content.isEmpty) return null;
        return content is Uint8List ? content : Uint8List.fromList(content);
      } finally {
        await input.close();
      }
    });
  }

  static EpubLinkTarget? resolveChapterHref(
    List<String?> chapterFileNames,
    int sourceChapterIndex,
    String href,
  ) {
    if (sourceChapterIndex < 0 ||
        sourceChapterIndex >= chapterFileNames.length) {
      return null;
    }
    final normalizedHref = href.trim();
    if (normalizedHref.isEmpty || normalizedHref.startsWith('//')) return null;

    Uri uri;
    try {
      uri = Uri.parse(normalizedHref);
    } on FormatException {
      return null;
    }
    if (uri.hasScheme) return null;

    final anchor =
        uri.fragment.isEmpty ? null : _decodeUriComponent(uri.fragment);
    if (uri.path.isEmpty) {
      return EpubLinkTarget(
        chapterIndex: sourceChapterIndex,
        anchor: anchor,
      );
    }

    final sourceFile = chapterFileNames[sourceChapterIndex];
    if (sourceFile == null || sourceFile.trim().isEmpty) return null;
    final sourcePath = _normalizeEpubPath(sourceFile);
    final hrefPath = _decodeUriComponent(uri.path);
    final targetPath = hrefPath.startsWith('/')
        ? _normalizeEpubPath(hrefPath.substring(1))
        : _normalizeEpubPath(
            path.posix.join(path.posix.dirname(sourcePath), hrefPath),
          );

    var targetIndex = chapterFileNames.indexWhere(
      (fileName) =>
          fileName != null && _normalizeEpubPath(fileName) == targetPath,
    );
    if (targetIndex < 0) {
      final basename = path.posix.basename(targetPath);
      final basenameMatches = <int>[];
      for (var index = 0; index < chapterFileNames.length; index++) {
        final fileName = chapterFileNames[index];
        if (fileName != null &&
            path.posix.basename(_normalizeEpubPath(fileName)) == basename) {
          basenameMatches.add(index);
        }
      }
      if (basenameMatches.length == 1) targetIndex = basenameMatches.single;
    }
    if (targetIndex < 0) return null;
    return EpubLinkTarget(chapterIndex: targetIndex, anchor: anchor);
  }

  static Future<
      ({
        ParsedMetadata metadata,
        List<_ExtractedEpubChapter> chapters,
        List<int>? coverBytes,
      })> _extractBookFromBytes(List<int> bytes) async {
    EpubBook? epub;
    try {
      epub = await EpubReader.readBook(bytes);
    } catch (_) {
      // epubx 4.0 在 Windows 下解析嵌套目录的 EPUB3 nav.xhtml 会用反斜杠拼路径抛错，
      // 或遇到 properties="nav scripted"、span 分卷节点、缺失 toc.ncx 时失败；
      // 下面直接从归档的 OPF / NCX / NAV / Spine 兜底解析。
      epub = null;
    }

    final archive = ZipDecoder().decodeBytes(bytes);
    final rootFilePath = _findRootFilePath(archive);
    final opfDir = rootFilePath == null ? '' : _posixDir(rootFilePath);
    final opfDoc = rootFilePath == null
        ? null
        : _parseXmlEntry(
            _findArchiveEntry(archive, candidates: [rootFilePath]));

    final title = _nonEmpty(epub?.Title) ?? _extractOpfTitle(opfDoc) ?? '未知书名';
    final author = _nonEmpty(epub?.Author) ?? _extractOpfAuthor(opfDoc) ?? '';
    final coverBytes = (epub == null ? null : findCoverBytes(epub)) ??
        _findCoverFromArchive(archive, opfDir, opfDoc);

    final manifestById = <String, _OpfManifestEntry>{};
    final spineIdRefs = <String>[];
    String? spineTocId;
    if (opfDoc != null) {
      for (final item in _elementsNamed(opfDoc.rootElement, 'item')) {
        final id = item.getAttribute('id')?.trim();
        final href = item.getAttribute('href')?.trim();
        if (id == null || id.isEmpty || href == null || href.isEmpty) continue;
        final mediaType = item.getAttribute('media-type')?.trim() ?? '';
        final propsRaw = item.getAttribute('properties')?.toLowerCase() ?? '';
        final props = propsRaw
            .split(RegExp(r'\s+'))
            .where((token) => token.isNotEmpty)
            .toSet();
        manifestById[id] = _OpfManifestEntry(
          id: id,
          href: href,
          mediaType: mediaType,
          properties: props,
        );
      }
      for (final spine in _elementsNamed(opfDoc.rootElement, 'spine')) {
        spineTocId ??= spine.getAttribute('toc')?.trim();
        for (final itemRef in _elementsNamed(spine, 'itemref')) {
          final idRef = itemRef.getAttribute('idref')?.trim();
          if (idRef != null && idRef.isNotEmpty) {
            spineIdRefs.add(idRef);
          }
        }
      }
    }

    final htmlByNormPath = <String, String>{};
    final rawHrefByNormPath = <String, String>{};

    if (epub?.Content?.Html != null) {
      for (final entry in epub!.Content!.Html!.entries) {
        final content = entry.value.Content;
        if (content == null) continue;
        final norm = _normalizeEpubPath(entry.key);
        htmlByNormPath[norm] = content;
        rawHrefByNormPath.putIfAbsent(norm, () => entry.key);
      }
    }
    for (final item in manifestById.values) {
      if (!_isHtmlManifestItem(item)) continue;
      final norm = _normalizeEpubPath(item.href);
      rawHrefByNormPath.putIfAbsent(norm, () => item.href);
      if (htmlByNormPath.containsKey(norm)) continue;
      final archivePath = _normalizeEpubPath(
        opfDir.isEmpty ? norm : path.posix.join(opfDir, norm),
      );
      final text = _readUtf8Entry(
        _findArchiveEntry(archive, candidates: [archivePath, norm]),
      );
      if (text != null) {
        htmlByNormPath[norm] = text;
      }
    }

    // 1. 收集 NCX 目录（递归展开全部 SubChapters / 子 navPoint）。
    final ncxEntries =
        <({String normPath, String title, String? html, String? rawHref})>[];
    final hasNcxInManifest = (spineTocId != null &&
            spineTocId.isNotEmpty &&
            manifestById.containsKey(spineTocId)) ||
        manifestById.values.any(
          (item) =>
              item.mediaType.toLowerCase() == 'application/x-dtbncx+xml' ||
              item.href.toLowerCase().endsWith('.ncx'),
        );

    if (hasNcxInManifest &&
        epub != null &&
        (epub.Chapters?.isNotEmpty ?? false)) {
      void collectFromEpubChapters(List<EpubChapter>? list) {
        if (list == null) return;
        for (final ch in list) {
          final rawFile = ch.ContentFileName;
          final norm = rawFile == null || rawFile.trim().isEmpty
              ? ''
              : _normalizeEpubPath(rawFile);
          if (norm.isNotEmpty || (ch.HtmlContent?.trim().isNotEmpty ?? false)) {
            if (norm.isNotEmpty) {
              rawHrefByNormPath.putIfAbsent(norm, () => rawFile!);
              if (ch.HtmlContent != null && !htmlByNormPath.containsKey(norm)) {
                htmlByNormPath[norm] = ch.HtmlContent!;
              }
            }
            ncxEntries.add((
              normPath: norm,
              title: (ch.Title ?? '').trim(),
              html: ch.HtmlContent,
              rawHref: rawFile,
            ));
          }
          collectFromEpubChapters(ch.SubChapters);
        }
      }

      collectFromEpubChapters(epub.Chapters);
    } else if (hasNcxInManifest) {
      final ncxItem = (spineTocId != null ? manifestById[spineTocId] : null) ??
          manifestById.values.firstWhere(
            (item) =>
                item.mediaType.toLowerCase() == 'application/x-dtbncx+xml' ||
                item.href.toLowerCase().endsWith('.ncx'),
          );
      final ncxNorm = _normalizeEpubPath(ncxItem.href);
      final ncxArchivePath = _normalizeEpubPath(
        opfDir.isEmpty ? ncxNorm : path.posix.join(opfDir, ncxNorm),
      );
      final ncxDoc = _parseXmlEntry(
        _findArchiveEntry(archive, candidates: [ncxArchivePath, ncxNorm]),
      );
      if (ncxDoc != null) {
        final ncxDir = _posixDir(ncxNorm);
        for (final entry in _parseNcxNavPoints(ncxDoc, ncxDir)) {
          ncxEntries.add((
            normPath: entry.normPath,
            title: entry.title,
            html: null,
            rawHref: null,
          ));
        }
      }
    }

    // 2. 收集 EPUB 3 <nav epub:type="toc"> 目录（支持任意嵌套与 <span> 分卷标题）。
    final navEntries = <({String normPath, String title})>[];
    for (final item in manifestById.values) {
      if (!item.properties.contains('nav')) continue;
      final navNorm = _normalizeEpubPath(item.href);
      final navHtml = htmlByNormPath[navNorm];
      if (navHtml == null || navHtml.trim().isEmpty) continue;
      final navDir = _posixDir(navNorm);
      navEntries.addAll(_parseEpub3NavToc(navHtml, navDir));
    }

    // 若既无 NCX 也无 properties="nav"，但 epubx 自己解出了 Chapters，同样递归兜底。
    if (ncxEntries.isEmpty &&
        navEntries.isEmpty &&
        epub != null &&
        (epub.Chapters?.isNotEmpty ?? false)) {
      void collectFallbackChapters(List<EpubChapter>? list) {
        if (list == null) return;
        for (final ch in list) {
          final rawFile = ch.ContentFileName;
          final norm = rawFile == null || rawFile.trim().isEmpty
              ? ''
              : _normalizeEpubPath(rawFile);
          ncxEntries.add((
            normPath: norm,
            title: (ch.Title ?? '').trim(),
            html: ch.HtmlContent,
            rawHref: rawFile,
          ));
          collectFallbackChapters(ch.SubChapters);
        }
      }

      collectFallbackChapters(epub.Chapters);
    }

    final titleByNormPath = <String, String>{};
    for (final entry in ncxEntries) {
      if (entry.normPath.isNotEmpty && entry.title.isNotEmpty) {
        titleByNormPath.putIfAbsent(entry.normPath, () => entry.title);
      }
    }
    for (final entry in navEntries) {
      if (entry.normPath.isNotEmpty && entry.title.isNotEmpty) {
        titleByNormPath.putIfAbsent(entry.normPath, () => entry.title);
      }
    }

    final chapters = <_ExtractedEpubChapter>[];
    final seenPaths = <String>{};

    final primaryToc = ncxEntries.isNotEmpty
        ? ncxEntries
        : [
            for (final e in navEntries)
              (normPath: e.normPath, title: e.title, html: null, rawHref: null),
          ];

    for (final entry in primaryToc) {
      if (entry.normPath.isNotEmpty && !seenPaths.add(entry.normPath)) {
        // 同一 XHTML 文件下的 #anchor 子节（如 part1.xhtml#sec2）不再重复入库整份 HTML。
        continue;
      }
      final html = entry.normPath.isNotEmpty
          ? (htmlByNormPath[entry.normPath] ?? entry.html ?? '')
          : (entry.html ?? '');
      if (html.trim().isEmpty) continue;
      final resolvedTitle = entry.title.isNotEmpty
          ? entry.title
          : (_extractHtmlHeadingOrTitle(html) ?? '第${chapters.length + 1}章');
      final fileName = entry.normPath.isNotEmpty
          ? (rawHrefByNormPath[entry.normPath] ??
              entry.rawHref ??
              entry.normPath)
          : entry.rawHref;
      chapters.add(
        _ExtractedEpubChapter(
          fileName: fileName,
          title: resolvedTitle,
          content: html,
        ),
      );
    }

    final hadTocChapters = chapters.isNotEmpty;
    for (final idRef in spineIdRefs) {
      final item = manifestById[idRef];
      if (item == null || item.properties.contains('nav')) continue;
      if (!_isHtmlManifestItem(item)) continue;
      final norm = _normalizeEpubPath(item.href);
      if (norm.isEmpty || seenPaths.contains(norm)) continue;
      final html = htmlByNormPath[norm];
      if (html == null || html.trim().isEmpty) continue;
      if (hadTocChapters && _isUnlistedCoverWrapper(item, html)) {
        continue;
      }
      seenPaths.add(norm);
      final resolvedTitle = titleByNormPath[norm] ??
          _extractHtmlHeadingOrTitle(html) ??
          '第${chapters.length + 1}章';
      chapters.add(
        _ExtractedEpubChapter(
          fileName: rawHrefByNormPath[norm] ?? item.href,
          title: resolvedTitle,
          content: html,
        ),
      );
    }

    return (
      metadata: ParsedMetadata(title: title, author: author),
      chapters: chapters,
      coverBytes: coverBytes,
    );
  }

  static bool _isHtmlManifestItem(_OpfManifestEntry item) {
    final mime = item.mediaType.toLowerCase();
    if (mime == 'application/xhtml+xml' || mime == 'text/html') return true;
    final lowerHref = item.href.toLowerCase();
    return lowerHref.endsWith('.xhtml') ||
        lowerHref.endsWith('.html') ||
        lowerHref.endsWith('.htm');
  }

  static bool _isUnlistedCoverWrapper(_OpfManifestEntry item, String html) {
    final lowerId = item.id.toLowerCase();
    final lowerHref = path.posix.basename(item.href).toLowerCase();
    if (!lowerId.contains('cover') && !lowerHref.contains('cover')) {
      return false;
    }
    final stripped = stripHtml(html).trim();
    return stripped.isEmpty || stripped == '[图片]';
  }

  static List<({String normPath, String title})> _parseNcxNavPoints(
    xml.XmlDocument ncxDoc,
    String ncxDir,
  ) {
    final results = <({String normPath, String title})>[];

    void visitPoint(xml.XmlElement point) {
      String? label;
      String? src;
      for (final child in point.children.whereType<xml.XmlElement>()) {
        final name = child.name.local.toLowerCase();
        if (name == 'navlabel') {
          final textEl = _elementsNamed(child, 'text').firstOrNull;
          label ??= (textEl?.innerText ?? child.innerText).trim();
        } else if (name == 'content') {
          src ??= child.getAttribute('src')?.trim();
        }
      }
      if (src != null && src.isNotEmpty) {
        final filePart = src.split('#').first.trim();
        if (filePart.isNotEmpty) {
          final norm = _normalizeEpubPath(
            ncxDir.isEmpty ? filePart : path.posix.join(ncxDir, filePart),
          );
          results.add((normPath: norm, title: label ?? ''));
        }
      }
      for (final child in point.children.whereType<xml.XmlElement>()) {
        if (child.name.local.toLowerCase() == 'navpoint') {
          visitPoint(child);
        }
      }
    }

    final navMap = _elementsNamed(ncxDoc.rootElement, 'navmap').firstOrNull;
    if (navMap != null) {
      for (final child in navMap.children.whereType<xml.XmlElement>()) {
        if (child.name.local.toLowerCase() == 'navpoint') {
          visitPoint(child);
        }
      }
    }
    return results;
  }

  static List<({String normPath, String title})> _parseEpub3NavToc(
    String navHtml,
    String navDir,
  ) {
    final doc = html_parser.parse(navHtml);
    final navElements = doc.querySelectorAll('nav');
    if (navElements.isEmpty) return const [];

    dom.Element? tocNav;
    for (final nav in navElements) {
      final attrs = [
        for (final entry in nav.attributes.entries)
          if (entry.key.toString().toLowerCase().endsWith('type') ||
              entry.key.toString().toLowerCase() == 'role')
            entry.value.toLowerCase(),
      ].join(' ');
      if (attrs.contains('toc')) {
        tocNav = nav;
        break;
      }
    }
    tocNav ??= navElements.first;

    final results = <({String normPath, String title})>[];
    for (final anchor in tocNav.querySelectorAll('a')) {
      final rawHref = anchor.attributes['href']?.trim();
      if (rawHref == null || rawHref.isEmpty || rawHref.startsWith('#')) {
        continue;
      }
      final filePart = rawHref.split('#').first.trim();
      if (filePart.isEmpty) continue;
      final norm = _normalizeEpubPath(
        navDir.isEmpty ? filePart : path.posix.join(navDir, filePart),
      );
      final title = anchor.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      results.add((normPath: norm, title: title));
    }
    return results;
  }

  static String? _extractHtmlHeadingOrTitle(String html) {
    final doc = html_parser.parse(html);
    for (final selector in const ['h1', 'h2', 'h3', 'title']) {
      final el = doc.querySelector(selector);
      final text = el?.text.replaceAll(RegExp(r'\s+'), ' ').trim();
      if (text != null && text.isNotEmpty) return text;
    }
    return null;
  }

  static String? _findRootFilePath(Archive archive) {
    final containerEntry = _findArchiveEntry(
      archive,
      candidates: const ['META-INF/container.xml'],
    );
    final doc = _parseXmlEntry(containerEntry);
    if (doc == null) return null;
    for (final rootFile in _elementsNamed(doc.rootElement, 'rootfile')) {
      final fullPath = rootFile.getAttribute('full-path')?.trim();
      if (fullPath != null && fullPath.isNotEmpty) {
        return _normalizeEpubPath(fullPath);
      }
    }
    return null;
  }

  static List<int>? _findCoverFromArchive(
    Archive archive,
    String opfDir,
    xml.XmlDocument? opfDoc,
  ) {
    if (opfDoc == null) return null;
    final items = _elementsNamed(opfDoc.rootElement, 'item').toList();
    String? coverHref;
    for (final item in items) {
      final props = (item.getAttribute('properties') ?? '')
          .toLowerCase()
          .split(RegExp(r'\s+'));
      if (props.contains('cover-image')) {
        coverHref = item.getAttribute('href')?.trim();
        break;
      }
    }
    if (coverHref == null) {
      for (final meta in _elementsNamed(opfDoc.rootElement, 'meta')) {
        if (meta.getAttribute('name')?.toLowerCase() != 'cover') continue;
        final coverId = meta.getAttribute('content')?.trim();
        if (coverId == null || coverId.isEmpty) continue;
        for (final item in items) {
          if (item.getAttribute('id')?.trim() == coverId) {
            coverHref = item.getAttribute('href')?.trim();
            break;
          }
        }
        if (coverHref != null) break;
      }
    }
    if (coverHref == null) {
      for (final item in items) {
        final mime = (item.getAttribute('media-type') ?? '').toLowerCase();
        final href = item.getAttribute('href')?.trim() ?? '';
        if (mime.startsWith('image/') && href.toLowerCase().contains('cover')) {
          coverHref = href;
          break;
        }
      }
    }
    if (coverHref == null || coverHref.isEmpty) return null;
    final norm = _normalizeEpubPath(coverHref);
    final archivePath = _normalizeEpubPath(
      opfDir.isEmpty ? norm : path.posix.join(opfDir, norm),
    );
    final entry = _findArchiveEntry(
      archive,
      candidates: [archivePath, norm],
    );
    if (entry == null) return null;
    final bytes = entry.content as List<int>;
    return bytes.isEmpty ? null : bytes;
  }

  static String? _extractOpfTitle(xml.XmlDocument? opfDoc) {
    if (opfDoc == null) return null;
    for (final el in _elementsNamed(opfDoc.rootElement, 'title')) {
      final text = el.innerText.trim();
      if (text.isNotEmpty) return text;
    }
    return null;
  }

  static String? _extractOpfAuthor(xml.XmlDocument? opfDoc) {
    if (opfDoc == null) return null;
    final creators = [
      for (final el in _elementsNamed(opfDoc.rootElement, 'creator'))
        if (el.innerText.trim().isNotEmpty) el.innerText.trim(),
    ];
    return creators.isEmpty ? null : creators.join(', ');
  }

  static ArchiveFile? _findArchiveEntry(
    Archive archive, {
    required List<String> candidates,
  }) {
    final normalizedCandidates = [
      for (final c in candidates)
        if (c.trim().isNotEmpty) _normalizeEpubPath(c),
    ];
    if (normalizedCandidates.isEmpty) return null;

    for (final target in normalizedCandidates) {
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        if (_normalizeEpubPath(entry.name) == target) return entry;
      }
    }
    for (final target in normalizedCandidates) {
      final lower = target.toLowerCase();
      for (final entry in archive.files) {
        if (!entry.isFile) continue;
        if (_normalizeEpubPath(entry.name).toLowerCase() == lower) {
          return entry;
        }
      }
    }
    final basename =
        path.posix.basename(normalizedCandidates.first).toLowerCase();
    final basenameMatches = <ArchiveFile>[];
    for (final entry in archive.files) {
      if (!entry.isFile) continue;
      if (path.posix.basename(_normalizeEpubPath(entry.name)).toLowerCase() ==
          basename) {
        basenameMatches.add(entry);
      }
    }
    return basenameMatches.length == 1 ? basenameMatches.single : null;
  }

  static xml.XmlDocument? _parseXmlEntry(ArchiveFile? entry) {
    final text = _readUtf8Entry(entry);
    if (text == null || text.trim().isEmpty) return null;
    try {
      return xml.XmlDocument.parse(text);
    } catch (_) {
      return null;
    }
  }

  static String? _readUtf8Entry(ArchiveFile? entry) {
    if (entry == null) return null;
    final bytes = entry.content as List<int>;
    if (bytes.isEmpty) return '';
    return utf8.decode(bytes, allowMalformed: true);
  }

  static Iterable<xml.XmlElement> _elementsNamed(
    xml.XmlElement root,
    String localNameLower,
  ) {
    return root.descendants.whereType<xml.XmlElement>().where(
          (e) => e.name.local.toLowerCase() == localNameLower,
        );
  }

  static String? _nonEmpty(String? value) {
    final trimmed = value?.trim();
    return (trimmed == null || trimmed.isEmpty) ? null : trimmed;
  }

  static String _posixDir(String normalizedPath) {
    final dir = path.posix.dirname(normalizedPath);
    return dir == '.' ? '' : dir;
  }

  static String _normalizeEpubPath(String value) {
    return path.posix
        .normalize(_decodeUriComponent(value).replaceAll('\\', '/'))
        .replaceFirst(RegExp(r'^/+'), '');
  }

  static String _decodeUriComponent(String value) {
    try {
      return Uri.decodeComponent(value);
    } on FormatException {
      return value;
    }
  }
}
