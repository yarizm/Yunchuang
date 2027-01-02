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

  static final _yamlKeyLine = RegExp(r'^[A-Za-z0-9_.\-$]+\s*:');
  static final _yamlContinuationLine = RegExp(r'^(?:\s+.*|-\s+.*|#.*)?$');
  static final _fenceLine = RegExp(r'^\s*(?:`{3,}|~{3,})');
  static final _h1Line = RegExp(r'^#\s+(.+?)(?:\s+#+)?\s*$');
  static final _h2Line = RegExp(r'^##\s+(.+?)(?:\s+#+)?\s*$');
  static final _anyHeadingPrefix = RegExp(r'^#{1,6}\s+');
  static final _thematicBreak = RegExp(
    r'^\s*(?:(?:\*\s*){3,}|(?:-\s*){3,}|(?:_\s*){3,})\s*$',
  );
  static final _blockquotePrefix = RegExp(r'^\s*>\s?');
  static final _wikiEmbed = RegExp(r'!\[\[([^\]|]+)(?:\|([^\]]+))?\]\]');
  static final _wikiLink = RegExp(r'\[\[([^\]|]+)(?:\|([^\]]+))?\]\]');
  static final _mdImage = RegExp(r'!\[([^\]]*)\]\([^)\n]*\)');
  static final _mdLink = RegExp(r'\[([^\]]+)\]\([^)\n]+\)');
  static final _boldAsterisk = RegExp(r'\*\*([^*\n]+)\*\*');
  static final _boldUnderscore =
      RegExp(r'(?<![A-Za-z0-9_])__([^_\n]+)__(?![A-Za-z0-9_])');
  static final _inlineCode = RegExp(r'`+([^`\n]+)`+');
  static final _multiBlankLines = RegExp(r'\n{3,}');

  /// 解析单个 Markdown 文件：
  /// - 安全剥离合法 YAML Frontmatter，提取书名/作者/简介/系列元数据；
  /// - 若正文包含多个 `#` / `##` 标题，按 Markdown 标题切章；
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
    var inFence = false;
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      if (_fenceLine.hasMatch(line)) {
        inFence = !inFence;
        continue;
      }
      if (inFence) continue;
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
  /// - 自动识别根目录封面图（`cover.jpg` / `png` / `webp`）与同名/索引 YAML 元数据；
  /// - 跳过隐藏目录、系统目录与空元数据占位文件。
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

    String? yamlTitle;
    String? yamlAuthor;
    String? yamlDescription;
    String? yamlSeriesName;
    double? yamlSeriesIndex;

    void mergeMetadata(Map<String, String> fields) {
      yamlTitle ??= fields['title'];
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

    final chapters = <ParsedChapter>[];
    final hasMultipleFiles = mdFiles.length > 1;
    final lowerFolderMd = '${folderName.toLowerCase()}.md';

    for (final entry in mdFiles) {
      final raw = await TextFileDecoder.readAsString(entry.file.path);
      final normalized = raw
          .replaceFirst('\uFEFF', '')
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n');
      final frontmatter = _extractFrontmatter(normalized);

      final isRootSidecar = hasMultipleFiles &&
          !entry.relativePosix.contains('/') &&
          (entry.relativePosix.toLowerCase() == lowerFolderMd ||
              entry.relativePosix.toLowerCase() == 'index.md' ||
              entry.relativePosix.toLowerCase() == 'readme.md');

      if (isRootSidecar || chapters.isEmpty) {
        mergeMetadata(frontmatter.fields);
      }

      // 仅含 YAML 元数据的根目录占位文件不生成空白章。
      if (isRootSidecar && frontmatter.body.trim().isEmpty) {
        continue;
      }

      final parsed = parseSilverBulletMarkdownChapter(
        normalized,
        remotePath: entry.relativePosix,
        sortOrder: chapters.length,
      );
      if (parsed.content.isEmpty && isRootSidecar) continue;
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

    final fields = <String, String>{};
    for (final rawLine in lines.sublist(1, closingIndex)) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      final colon = line.indexOf(':');
      if (colon <= 0) continue;
      final key = line.substring(0, colon).trim().toLowerCase();
      var value = line.substring(colon + 1).trim();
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
    var inFence = false;
    for (final rawLine in lines) {
      if (_fenceLine.hasMatch(rawLine)) {
        inFence = !inFence;
        continue;
      }
      if (inFence) {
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
    result = result.replaceAllMapped(_boldAsterisk, (m) => m.group(1)!);
    result = result.replaceAllMapped(_boldUnderscore, (m) => m.group(1)!);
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
