import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../services/book_source_adapters.dart';
import '../services/silverbullet_service.dart';
import '../utils/text_file_decoder.dart';
import 'txt_parser.dart';

/// 本地 Markdown 单文件或章节目录的解析结果。
class MarkdownBookParseResult {
  final ParsedMetadata metadata;
  final String? seriesName;
  final double? seriesIndex;
  final List<ParsedChapter> chapters;
  final Uint8List? coverBytes;
  final String? coverExtension;

  const MarkdownBookParseResult({
    required this.metadata,
    required this.chapters,
    this.seriesName,
    this.seriesIndex,
    this.coverBytes,
    this.coverExtension,
  });
}

/// 本地 Markdown（`.md` / `.markdown`）单文件与多章目录解析器。
class MarkdownParser {
  const MarkdownParser._();

  static const _ignoredDirs = {
    'node_modules',
    '_templates',
    '_plug',
    '_meta',
    'assets',
    'images',
    'img',
  };

  static final _yamlKeyLine = RegExp(r'^([A-Za-z0-9_.\-$]+)\s*:(.*)$');
  static final _yamlContinuationLine = RegExp(r'^(?:\s+.*|-\s+.*|#.*)?$');
  static final _openFenceLine = RegExp(r'^[ \t]{0,3}(`{3,}|~{3,})(.*)$');
  static final _h1Line = RegExp(r'^#\s+(.+?)(?:\s+#+)?\s*$');
  static final _h2Line = RegExp(r'^##\s+(.+?)(?:\s+#+)?\s*$');
  static final _anyHeadingPrefix = RegExp(r'^#{1,6}\s+');
  static final _thematicBreak = RegExp(
    r'^\s*(?:(?:\*\s*){3,}|(?:-\s*){3,}|(?:_\s*){3,})\s*$',
  );
  static final _blockquotePrefix = RegExp(r'^\s*>\s?');
  static final _leadingIndexPrefix = RegExp(r'^\d{1,5}[\s._\-—、:：]+(.+)$');
  static final _wikiEmbed = RegExp(r'!\[\[([^\]|]+)(?:\|([^\]]+))?\]\]');
  static final _wikiLink = RegExp(r'\[\[([^\]|]+)(?:\|([^\]]+))?\]\]');
  static final _mdImage = RegExp(r'!\[([^\]]*)\]\([^)\n]*\)');
  static final _mdLink = RegExp(r'\[([^\]]+)\]\([^)\n]+\)');
  static final _boldItalicAsterisk = RegExp(r'\*\*\*([^*\n]+)\*\*\*');
  static final _boldAsterisk = RegExp(r'\*\*([^*\n]+)\*\*');
  static final _italicAsterisk =
      RegExp(r'(?<![*\w])\*([^\s*](?:[^*\n]*?[^\s*])?)\*(?!\*)');
  static final _boldUnderscore =
      RegExp(r'(?<![A-Za-z0-9_])__([^_\n]+)__(?![A-Za-z0-9_])');
  static final _inlineCode = RegExp(r'`+([^`\n]+)`+');
  static final _multiBlankLines = RegExp(r'\n{3,}');

  /// 解析单个 Markdown 文件：
  /// - 安全剥离合法 YAML Frontmatter，提取书名/作者/简介/系列元数据；
  /// - 若正文包含多个 `#` / `##` 标题，按 Markdown 标题切章（严格追踪围栏代码块）；
  /// - 否则在清理 Markdown 语法后委托 [TxtParser.parseChapters] 自动分章。
  static MarkdownBookParseResult parseSingleFile(
    String rawMarkdown, {
    required String fallbackTitle,
  }) {
    var text = rawMarkdown;
    if (text.startsWith('\uFEFF')) {
      text = text.substring(1);
    }
    text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    final frontmatter = _extractFrontmatter(text);
    final body = frontmatter.body;
    final yaml = frontmatter.fields;
    final lines = body.split('\n');

    final h1Indices = <int>[];
    final h2Indices = <int>[];
    String? fenceChar;
    var fenceLen = 0;

    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      final fenceUpdate = _updateFenceState(line, fenceChar, fenceLen);
      if (fenceUpdate.toggled) {
        fenceChar = fenceUpdate.fenceChar;
        fenceLen = fenceUpdate.fenceLen;
        continue;
      }
      if (fenceChar != null) continue;
      final trimmed = line.trim();
      if (_h1Line.hasMatch(trimmed)) {
        h1Indices.add(i);
      } else if (_h2Line.hasMatch(trimmed)) {
        h2Indices.add(i);
      }
    }

    String? headingBookTitle;
    List<ParsedChapter> chapters;

    if (h1Indices.length == 1 &&
        h2Indices.length >= 2 &&
        h1Indices.first < h2Indices.first) {
      final h1Match = _h1Line.firstMatch(lines[h1Indices.first].trim());
      headingBookTitle =
          h1Match == null ? null : _cleanHeadingText(h1Match.group(1)!);
      chapters = _splitByHeadingIndices(
        lines,
        h2Indices,
        headingPattern: _h2Line,
        bodyStartLine: h1Indices.first + 1,
      );
    } else if (h1Indices.length >= 2) {
      chapters = _splitByHeadingIndices(
        lines,
        h1Indices,
        headingPattern: _h1Line,
      );
    } else if (h2Indices.length >= 2) {
      chapters = _splitByHeadingIndices(
        lines,
        h2Indices,
        headingPattern: _h2Line,
      );
    } else {
      var bodyStart = 0;
      for (var i = 0; i < lines.length; i++) {
        final trimmed = lines[i].trim();
        if (trimmed.isEmpty) continue;
        final h1Match = _h1Line.firstMatch(trimmed);
        if (h1Match != null) {
          final candidate = _cleanHeadingText(h1Match.group(1)!);
          if (candidate.isNotEmpty && candidate.length <= 200) {
            headingBookTitle = candidate;
            bodyStart = i + 1;
          }
        }
        break;
      }
      final cleaned = _cleanMarkdownBlock(lines.sublist(bodyStart));
      chapters = TxtParser.parseChapters(cleaned);
      if (chapters.isEmpty) {
        chapters = [
          ParsedChapter(
            title: headingBookTitle ?? fallbackTitle,
            content: cleaned,
            sortOrder: 0,
          ),
        ];
      }
    }

    final resolvedTitle = _firstNonEmpty([
      yaml['title'],
      headingBookTitle,
      fallbackTitle.trim(),
      '未命名文档',
    ]);
    final author = yaml['author'] ?? '';
    final description = yaml['description'] ?? yaml['summary'];
    final seriesName =
        yaml['series'] ?? yaml['seriesname'] ?? yaml['series_name'];
    final rawSeriesIndex =
        yaml['seriesindex'] ?? yaml['series_index'] ?? yaml['volume'];
    final seriesIndex =
        rawSeriesIndex == null ? null : double.tryParse(rawSeriesIndex);

    return MarkdownBookParseResult(
      metadata: ParsedMetadata(
        title: resolvedTitle,
        author: author,
        description: description,
      ),
      seriesName: seriesName,
      seriesIndex: seriesIndex,
      chapters: chapters,
    );
  }

  /// 将本地 Markdown 文件夹整合并解析为单本书：
  /// - 递归收集目录内 `.md` / `.markdown` 文件，按 [compareNaturalPath] 自然排章；
  /// - 优先读取根目录元数据伴随文件（`<文件夹名>.md/.markdown`、`index.md`、`README.md`）的 YAML 元数据，
  ///   不让第一章的 `title` 覆盖书名或伴随元数据；
  /// - 自动识别根目录封面图（`cover.jpg` / `png` / `webp`），跳过空章节、隐藏目录与系统目录。
  static Future<MarkdownBookParseResult> parseDirectory(
    String directoryPath,
  ) async {
    final directory = Directory(directoryPath);
    if (!await directory.exists()) {
      throw FileSystemException('文件夹不存在', directoryPath);
    }

    final folderName = p.basename(directoryPath).trim();
    final mdFiles = <({File file, String relativePosix})>[];
    File? rootCoverFile;

    await for (final entity in directory.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) continue;
      final rel = p.relative(entity.path, from: directoryPath);
      final posixRel = rel.replaceAll('\\', '/');
      final segments = posixRel.split('/');
      if (_shouldSkipSegments(segments)) continue;

      final fileName = segments.last;
      if (segments.length == 1 &&
          rootCoverFile == null &&
          BookSourceFormatHelpers.isCoverFileName(fileName)) {
        rootCoverFile = entity;
        continue;
      }

      final ext = p.extension(fileName).toLowerCase();
      if (ext == '.md' || ext == '.markdown') {
        mdFiles.add((file: entity, relativePosix: posixRel));
      }
    }

    if (mdFiles.isEmpty) {
      throw ArgumentError('所选文件夹中没有 Markdown（.md）文件');
    }

    mdFiles.sort((a, b) => compareNaturalPath(a.relativePosix, b.relativePosix));

    final lowerFolder = folderName.toLowerCase();
    bool isRootSidecarPath(String posixRel) {
      if (posixRel.contains('/')) return false;
      final lower = posixRel.toLowerCase();
      final stem = _stripMarkdownExtension(lower);
      return stem == lowerFolder || stem == 'index' || stem == 'readme';
    }

    // 读取所有文件内容并剥离 Frontmatter，先提取根目录伴随文件的书级元数据。
    final loadedFiles = <({
      String relativePosix,
      bool isRootSidecar,
      Map<String, String> fields,
      String body,
    })>[];
    final hasMultipleFiles = mdFiles.length > 1;
    for (final entry in mdFiles) {
      final raw = await TextFileDecoder.readAsString(entry.file.path);
      final normalized = raw
          .replaceFirst('\uFEFF', '')
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n');
      final frontmatter = _extractFrontmatter(normalized);
      loadedFiles.add((
        relativePosix: entry.relativePosix,
        isRootSidecar: hasMultipleFiles && isRootSidecarPath(entry.relativePosix),
        fields: frontmatter.fields,
        body: frontmatter.body,
      ));
    }

    String? yamlTitle;
    String? yamlAuthor;
    String? yamlDescription;
    String? yamlSeriesName;
    double? yamlSeriesIndex;

    void mergeMetadata(Map<String, String> fields, {required bool allowTitle}) {
      if (allowTitle) {
        yamlTitle ??= fields['title'];
      }
      yamlAuthor ??= fields['author'];
      yamlDescription ??= fields['description'] ?? fields['summary'];
      yamlSeriesName ??=
          fields['series'] ?? fields['seriesname'] ?? fields['series_name'];
      final rawIdx =
          fields['seriesindex'] ?? fields['series_index'] ?? fields['volume'];
      if (yamlSeriesIndex == null && rawIdx != null) {
        yamlSeriesIndex = double.tryParse(rawIdx);
      }
    }

    // 第一轮：优先从根目录伴随文件（如 `<书名>.md` / `index.md` / `README.md`）读取全书元数据。
    for (final item in loadedFiles) {
      if (item.isRootSidecar) {
        mergeMetadata(item.fields, allowTitle: true);
      }
    }
    // 第二轮：若仍缺作者/简介/系列，再从首个正文文件的 Frontmatter 补齐（但不覆盖书名）。
    for (final item in loadedFiles) {
      if (!item.isRootSidecar) {
        mergeMetadata(item.fields, allowTitle: !hasMultipleFiles);
        break;
      }
    }

    final chapters = <ParsedChapter>[];
    for (final item in loadedFiles) {
      if (item.body.trim().isEmpty) continue;
      final parsed = _parseDirectoryChapter(
        item.body,
        relativePosix: item.relativePosix,
        sortOrder: chapters.length,
      );
      if (parsed.content.trim().isEmpty) continue;
      chapters.add(parsed);
    }

    if (chapters.isEmpty) {
      throw ArgumentError('文件夹中的 Markdown 文件没有可读取的正文内容');
    }

    Uint8List? coverBytes;
    String? coverExtension;
    if (rootCoverFile != null) {
      try {
        final bytes = await rootCoverFile.readAsBytes();
        if (bytes.isNotEmpty) {
          coverBytes = Uint8List.fromList(bytes);
          coverExtension =
              BookSourceFormatHelpers.extensionOf(rootCoverFile.path);
        }
      } catch (_) {
        // 封面读取失败不影响章节导入。
      }
    }

    final resolvedTitle = _firstNonEmpty([
      yamlTitle,
      folderName,
      'Markdown 书籍',
    ]);

    return MarkdownBookParseResult(
      metadata: ParsedMetadata(
        title: resolvedTitle,
        author: yamlAuthor ?? '',
        description: yamlDescription,
      ),
      seriesName: yamlSeriesName,
      seriesIndex: yamlSeriesIndex,
      chapters: chapters,
      coverBytes: coverBytes,
      coverExtension: coverExtension,
    );
  }

  static ParsedChapter _parseDirectoryChapter(
    String bodyWithoutFrontmatter, {
    required String relativePosix,
    required int sortOrder,
  }) {
    final lines = bodyWithoutFrontmatter.split('\n');
    String? extractedTitle;
    var bodyStart = 0;

    for (var i = 0; i < lines.length; i++) {
      final trimmed = lines[i].trim();
      if (trimmed.isEmpty) continue;
      final match = _h1Line.firstMatch(trimmed);
      if (match != null) {
        final candidate = _cleanHeadingText(match.group(1)!);
        if (candidate.isNotEmpty && candidate.length <= 200) {
          extractedTitle = candidate;
          bodyStart = i + 1;
        }
      }
      break;
    }

    final title = (extractedTitle != null && extractedTitle.isNotEmpty)
        ? extractedTitle
        : _fallbackChapterTitle(relativePosix);
    final content = _cleanMarkdownBlock(lines.sublist(bodyStart));
    return ParsedChapter(
      title: title,
      content: content,
      sortOrder: sortOrder,
    );
  }

  static String _stripMarkdownExtension(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.markdown')) {
      return fileName.substring(0, fileName.length - 9);
    }
    if (lower.endsWith('.md')) {
      return fileName.substring(0, fileName.length - 3);
    }
    return fileName;
  }

  static String _fallbackChapterTitle(String relativePosix) {
    final fileName = relativePosix.replaceAll('\\', '/').split('/').last;
    final trimmed = _stripMarkdownExtension(fileName).trim();
    final stripped = _leadingIndexPrefix.firstMatch(trimmed);
    if (stripped != null && stripped.group(1)!.trim().isNotEmpty) {
      return stripped.group(1)!.trim();
    }
    return trimmed.isEmpty ? '未命名章节' : trimmed;
  }

  static bool _shouldSkipSegments(List<String> segments) {
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i];
      if (seg.isEmpty || seg.startsWith('.')) return true;
      if (i < segments.length - 1 &&
          _ignoredDirs.contains(seg.toLowerCase())) {
        return true;
      }
    }
    return false;
  }

  static ({bool toggled, String? fenceChar, int fenceLen}) _updateFenceState(
    String line,
    String? currentChar,
    int currentLen,
  ) {
    if (currentChar == null) {
      final match = _openFenceLine.firstMatch(line);
      if (match == null) {
        return (toggled: false, fenceChar: null, fenceLen: 0);
      }
      final marker = match.group(1)!;
      final rest = match.group(2) ?? '';
      // 反引号围栏的 info string 不能含反引号，否则属于行内代码（如 ```foo``` is valid）。
      if (marker[0] == '`' && rest.contains('`')) {
        return (toggled: false, fenceChar: null, fenceLen: 0);
      }
      return (toggled: true, fenceChar: marker[0], fenceLen: marker.length);
    }

    final closePattern = RegExp(
      '^[ \\t]{0,3}${RegExp.escape(currentChar)}{$currentLen,}[ \\t]*\$',
    );
    if (closePattern.hasMatch(line)) {
      return (toggled: true, fenceChar: null, fenceLen: 0);
    }
    return (toggled: false, fenceChar: currentChar, fenceLen: currentLen);
  }

  static List<ParsedChapter> _splitByHeadingIndices(
    List<String> lines,
    List<int> headingIndices, {
    required RegExp headingPattern,
    int bodyStartLine = 0,
  }) {
    final chapters = <ParsedChapter>[];

    if (headingIndices.first > bodyStartLine) {
      final preamble =
          _cleanMarkdownBlock(lines.sublist(bodyStartLine, headingIndices.first));
      if (preamble.isNotEmpty) {
        chapters.add(
          ParsedChapter(
            title: '前言',
            content: preamble,
            sortOrder: chapters.length,
          ),
        );
      }
    }

    for (var i = 0; i < headingIndices.length; i++) {
      final start = headingIndices[i];
      final end = i + 1 < headingIndices.length
          ? headingIndices[i + 1]
          : lines.length;
      final match = headingPattern.firstMatch(lines[start].trim());
      final rawTitle = match?.group(1) ?? lines[start].trim();
      final title = _cleanHeadingText(rawTitle);
      final content = _cleanMarkdownBlock(lines.sublist(start + 1, end));
      chapters.add(
        ParsedChapter(
          title: title.isEmpty ? '第 ${chapters.length + 1} 章' : title,
          content: content,
          sortOrder: chapters.length,
        ),
      );
    }
    return chapters;
  }

  static ({Map<String, String> fields, String body}) _extractFrontmatter(
    String text,
  ) {
    final lines = text.split('\n');
    if (lines.isEmpty || !RegExp(r'^---[ \t]*$').hasMatch(lines.first)) {
      return (fields: const {}, body: text);
    }
    var closingIndex = -1;
    var hasYamlKey = false;
    for (var i = 1; i < lines.length; i++) {
      final line = lines[i];
      if (RegExp(r'^(?:---|\.\.\.)[ \t]*$').hasMatch(line)) {
        closingIndex = i;
        break;
      }
      if (_yamlKeyLine.hasMatch(line)) {
        hasYamlKey = true;
        continue;
      }
      if (line.trim().isEmpty) continue;
      if (_yamlContinuationLine.hasMatch(line)) continue;
      return (fields: const {}, body: text);
    }
    if (closingIndex < 0) return (fields: const {}, body: text);
    final isEmptyBlock = closingIndex == 1 ||
        lines.sublist(1, closingIndex).every((l) => l.trim().isEmpty);
    if (!hasYamlKey && !isEmptyBlock) return (fields: const {}, body: text);

    // 仅解析顶层未缩进的 YAML 键，并正确收集多行块标量（`|` / `>`），防止嵌套键或块内容覆写顶层字段。
    final fields = <String, String>{};
    final fmLines = lines.sublist(1, closingIndex);
    var i = 0;
    while (i < fmLines.length) {
      final rawLine = fmLines[i];
      i++;
      if (rawLine.trim().isEmpty || rawLine.trimLeft().startsWith('#')) {
        continue;
      }
      // 忽略缩进的子键或列表项，避免覆盖顶层元数据。
      if (rawLine.startsWith(' ') || rawLine.startsWith('\t')) {
        continue;
      }
      final match = _yamlKeyLine.firstMatch(rawLine);
      if (match == null) continue;
      final key = match.group(1)!.trim().toLowerCase();
      var value = (match.group(2) ?? '').trim();

      if (RegExp(r'^[|>][+-]?\d*$').hasMatch(value)) {
        final folded = value.startsWith('>');
        final blockLines = <String>[];
        while (i < fmLines.length) {
          final nextLine = fmLines[i];
          if (nextLine.trim().isEmpty) {
            blockLines.add('');
            i++;
            continue;
          }
          if (nextLine.startsWith(' ') || nextLine.startsWith('\t')) {
            blockLines.add(nextLine.trim());
            i++;
            continue;
          }
          break;
        }
        final joined = (folded
                ? blockLines.where((l) => l.isNotEmpty).join(' ')
                : blockLines.join('\n'))
            .trim();
        if (joined.isNotEmpty) {
          fields[key] = joined;
        }
        continue;
      }

      if ((value.startsWith('"') && value.endsWith('"')) ||
          (value.startsWith("'") && value.endsWith("'"))) {
        if (value.length >= 2) {
          value = value.substring(1, value.length - 1).trim();
        }
      }
      if (value.isNotEmpty) {
        fields[key] = value;
      }
    }
    return (
      fields: fields,
      body: lines.sublist(closingIndex + 1).join('\n'),
    );
  }

  static String _cleanHeadingText(String raw) {
    return _cleanInlineMarkdown(raw)
        .trim()
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  static String _cleanMarkdownBlock(List<String> lines) {
    final out = <String>[];
    String? fenceChar;
    var fenceLen = 0;

    for (final rawLine in lines) {
      final fenceUpdate = _updateFenceState(rawLine, fenceChar, fenceLen);
      if (fenceUpdate.toggled) {
        fenceChar = fenceUpdate.fenceChar;
        fenceLen = fenceUpdate.fenceLen;
        continue;
      }
      if (fenceChar != null) {
        out.add(rawLine);
        continue;
      }
      var line = rawLine;
      if (_thematicBreak.hasMatch(line)) {
        out.add('***');
        continue;
      }
      line = line.replaceFirst(_blockquotePrefix, '');
      line = line.replaceFirst(_anyHeadingPrefix, '');
      line = _cleanInlineMarkdown(line);
      out.add(line);
    }
    return out.join('\n').replaceAll(_multiBlankLines, '\n\n').trim();
  }

  static String _cleanInlineMarkdown(String line) {
    var result = line;
    result = result.replaceAllMapped(_wikiEmbed, (match) {
      final alias = match.group(2)?.trim();
      return (alias != null && alias.isNotEmpty) ? alias : '';
    });
    result = result.replaceAllMapped(_wikiLink, (match) {
      final alias = match.group(2)?.trim();
      if (alias != null && alias.isNotEmpty) return alias;
      final target = match.group(1)!.trim();
      final slash = target.lastIndexOf('/');
      return slash >= 0 ? target.substring(slash + 1) : target;
    });
    result = result.replaceAllMapped(_mdImage, (m) => m.group(1)!.trim());
    result = result.replaceAllMapped(_mdLink, (m) => m.group(1)!);
    result = result.replaceAllMapped(_boldItalicAsterisk, (m) => m.group(1)!);
    result = result.replaceAllMapped(_boldAsterisk, (m) => m.group(1)!);
    result = result.replaceAllMapped(_boldUnderscore, (m) => m.group(1)!);
    result = result.replaceAllMapped(_italicAsterisk, (m) => m.group(1)!);
    result = result.replaceAllMapped(_inlineCode, (m) => m.group(1)!);
    return result;
  }

  static String _firstNonEmpty(List<String?> candidates) {
    for (final item in candidates) {
      if (item != null && item.trim().isNotEmpty) {
        return item.trim();
      }
    }
    return '未命名';
  }
}
