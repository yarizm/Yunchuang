import 'dart:convert';

import 'package:dio/dio.dart';

import '../parsers/txt_parser.dart';

/// SilverBullet 远端书源配置。
///
/// 令牌存在 SharedPreferences 里且键名统一以 [keyPrefix] 开头，导出备份时由
/// `BackupService._credentialKeyPrefixes` 整组排除，避免随备份包外泄。
class SilverBulletConfig {
  static const keyPrefix = 'silverBullet';

  final String baseUrl;
  final String token;

  const SilverBulletConfig({
    required this.baseUrl,
    required this.token,
  });

  bool get isComplete =>
      normalizedBaseUrl.isNotEmpty && token.trim().isNotEmpty;

  /// 规范化后的站点根地址：
  /// - 自动补全 `https://`；
  /// - 统一小写 scheme 与 host，去掉默认端口（80/443）；
  /// - 剥离查询参数、锚点、尾斜杠以及误贴的 `/.fs`；
  /// - 非法地址返回空串。
  String get normalizedBaseUrl {
    var raw = baseUrl.trim();
    if (raw.isEmpty) return '';
    if (!RegExp(r'^https?://', caseSensitive: false).hasMatch(raw)) {
      raw = 'https://$raw';
    }
    final uri = Uri.tryParse(raw);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) return '';
    final scheme = uri.scheme.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return '';
    final host = uri.host.toLowerCase();
    final isDefaultPort = (scheme == 'http' && uri.port == 80) ||
        (scheme == 'https' && uri.port == 443);
    final portPart =
        uri.hasPort && !isDefaultPort ? ':${uri.port}' : '';

    var path = uri.path.replaceAll(RegExp(r'/+$'), '');
    if (path.toLowerCase().endsWith('/.fs')) {
      path = path.substring(0, path.length - 4);
    }
    path = path.replaceAll(RegExp(r'/+$'), '');

    return '$scheme://$host$portPart$path';
  }

  /// 文件列表接口地址：`{baseUrl}/.fs`。
  String get fsIndexUrl => '$normalizedBaseUrl/.fs';

  /// 单个远端文件的完整读取 URL，逐段做 URL 编码，保留路径分隔符 `/`。
  String fileUrl(String remotePath) {
    final clean = remotePath.replaceAll(RegExp(r'^/+'), '');
    final encoded = clean
        .split('/')
        .where((segment) => segment.isNotEmpty)
        .map(Uri.encodeComponent)
        .join('/');
    return '$normalizedBaseUrl/.fs/$encoded';
  }

  SilverBulletConfig copyWith({
    String? baseUrl,
    String? token,
  }) {
    return SilverBulletConfig(
      baseUrl: baseUrl ?? this.baseUrl,
      token: token ?? this.token,
    );
  }
}

/// SilverBullet `GET /.fs` 返回的单条文件元数据。
class SilverBulletFileEntry {
  final String name;
  final int lastModified;
  final int size;
  final String contentType;

  const SilverBulletFileEntry({
    required this.name,
    required this.lastModified,
    required this.size,
    this.contentType = 'text/markdown',
  });

  factory SilverBulletFileEntry.fromJson(Map<String, dynamic> json) {
    return SilverBulletFileEntry(
      name: (json['name'] ?? '').toString(),
      lastModified: _parseInt(json['lastModified']),
      size: _parseInt(json['size']),
      contentType: (json['contentType'] ?? '').toString(),
    );
  }

  static int _parseInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw?.toString() ?? '') ?? 0;
  }
}

/// 从 SilverBullet 空间目录识别出的一本远端小说。
///
/// 约定：站点根目录下每个非系统目录（排除 `Library/`、`Repositories/` 与隐藏目录）
/// 只要包含 `.md` 文件，即视为一本书，目录名作为书名，目录内 `.md` 按自然序排章。
class SilverBulletRemoteBook {
  final String title;
  final String folderName;
  final List<SilverBulletFileEntry> chapters;

  const SilverBulletRemoteBook({
    required this.title,
    required this.folderName,
    required this.chapters,
  });

  int get latestModifiedMs {
    var latest = 0;
    for (final chapter in chapters) {
      if (chapter.lastModified > latest) latest = chapter.lastModified;
    }
    return latest;
  }

  DateTime? get latestModifiedAt => latestModifiedMs > 0
      ? DateTime.fromMillisecondsSinceEpoch(latestModifiedMs)
      : null;

  int get totalBytes {
    var sum = 0;
    for (final chapter in chapters) {
      sum += chapter.size;
    }
    return sum;
  }
}

class SilverBulletException implements Exception {
  final String message;
  final int? statusCode;

  /// 是否属于认证或网络连通性错误（整站同步时应立即中止而非继续尝试后续书籍）。
  final bool isFatalForBatch;

  const SilverBulletException(
    this.message, {
    this.statusCode,
    this.isFatalForBatch = false,
  });

  @override
  String toString() => message;
}

/// SilverBullet 空间文件系统的轻量 HTTP 客户端。
///
/// 使用 SilverBullet 标准同步端点：`GET /.fs` 列文件、`GET /.fs/<path>` 读正文，
/// 认证头为 `Authorization: Bearer <token>` 与 `X-Sync-Mode: true`。
class SilverBulletService {
  static const _ignoredTopFolders = {
    'library',
    'repositories',
    'readingnotes',
    'reading_notes',
    '_notes',
    '_plug',
    '_meta',
    '_templates',
  };

  final Dio _dio;

  SilverBulletService(this._dio);

  /// 校验站点地址与令牌，返回站点上识别出的书籍列表。
  Future<List<SilverBulletRemoteBook>> testConnection(
    SilverBulletConfig config,
  ) async {
    return listRemoteBooks(config);
  }

  /// 获取空间全部文件列表。
  Future<List<SilverBulletFileEntry>> listFiles(
    SilverBulletConfig config,
  ) async {
    _ensureConfigured(config);
    try {
      final response = await _dio.getUri<dynamic>(
        Uri.parse(config.fsIndexUrl),
        options: _requestOptions(config, responseType: ResponseType.plain),
      );
      _ensureNotAuthHtml(response);

      final dynamic decoded;
      try {
        decoded = response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
      } on FormatException {
        throw const SilverBulletException(
          '站点返回的不是有效的 SilverBullet 文件列表，请检查地址与令牌',
          isFatalForBatch: true,
        );
      }

      if (decoded is! List) {
        throw const SilverBulletException(
          '站点返回格式异常，请确认目标为 SilverBullet 站点',
          isFatalForBatch: true,
        );
      }

      final entries = <SilverBulletFileEntry>[];
      for (final item in decoded) {
        if (item is Map<String, dynamic>) {
          final entry = SilverBulletFileEntry.fromJson(item);
          if (entry.name.isNotEmpty) entries.add(entry);
        } else if (item is Map) {
          final entry = SilverBulletFileEntry.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (entry.name.isNotEmpty) entries.add(entry);
        }
      }
      return entries;
    } on SilverBulletException {
      rethrow;
    } on DioException catch (error) {
      throw _translateError(error, '连接站点失败');
    }
  }

  /// 拉取文件列表并按顶级文件夹分组为书籍清单。
  Future<List<SilverBulletRemoteBook>> listRemoteBooks(
    SilverBulletConfig config,
  ) async {
    final files = await listFiles(config);
    return groupSilverBulletBooks(files);
  }

  /// 读取单个远端 Markdown 文件的 UTF-8 文本内容。
  Future<String> readFile(
    SilverBulletConfig config,
    String remotePath,
  ) async {
    _ensureConfigured(config);
    try {
      final response = await _dio.getUri<String>(
        Uri.parse(config.fileUrl(remotePath)),
        options: _requestOptions(config, responseType: ResponseType.plain),
      );
      _ensureNotAuthHtml(response);
      return response.data ?? '';
    } on SilverBulletException {
      rethrow;
    } on DioException catch (error) {
      throw _translateError(error, '拉取章节失败（$remotePath）');
    }
  }

  /// 将 UTF-8 Markdown 文本写回 SilverBullet 空间（`PUT /.fs/<remotePath>`）。
  Future<void> writeFile(
    SilverBulletConfig config,
    String remotePath,
    String content,
  ) async {
    _ensureConfigured(config);
    final cleanPath = remotePath.trim().replaceAll(RegExp(r'^/+'), '');
    if (cleanPath.isEmpty) {
      throw const SilverBulletException('远端文件路径不能为空');
    }
    try {
      final options = _requestOptions(config, responseType: ResponseType.plain);
      final headers = Map<String, dynamic>.from(options.headers ?? const {});
      headers['Content-Type'] = 'text/markdown; charset=utf-8';
      final response = await _dio.putUri<dynamic>(
        Uri.parse(config.fileUrl(cleanPath)),
        data: content,
        options: options.copyWith(headers: headers),
      );
      _ensureNotAuthHtml(response);
      final code = response.statusCode ?? 200;
      if (code < 200 || code >= 300) {
        throw SilverBulletException(
          '写入 SilverBullet 失败（HTTP $code）',
          statusCode: code,
        );
      }
    } on SilverBulletException {
      rethrow;
    } on DioException catch (error) {
      throw _translateError(error, '写入笔记失败（$cleanPath）');
    }
  }

  /// 将 `/.fs` 文件列表分组为书籍列表（去重规范化路径）。纯函数，便于单元测试。
  static List<SilverBulletRemoteBook> groupSilverBulletBooks(
    List<SilverBulletFileEntry> entries,
  ) {
    final grouped = <String, Map<String, SilverBulletFileEntry>>{};
    for (final entry in entries) {
      final normalized = entry.name.replaceAll('\\', '/').replaceAll(
            RegExp(r'^/+'),
            '',
          );
      if (normalized.isEmpty) continue;
      final segments = normalized.split('/');
      if (segments.length < 2) continue;

      final topFolder = segments.first;
      if (topFolder.isEmpty || topFolder.startsWith('.')) continue;
      if (_ignoredTopFolders.contains(topFolder.toLowerCase())) continue;

      final fileName = segments.last;
      if (fileName.startsWith('.')) continue;
      if (!fileName.toLowerCase().endsWith('.md')) continue;

      // 忽略任何中间隐藏段（如 .trash）
      if (segments.any((s) => s.isEmpty || s.startsWith('.'))) continue;

      final bookMap =
          grouped.putIfAbsent(topFolder, () => <String, SilverBulletFileEntry>{});
      bookMap[normalized] = SilverBulletFileEntry(
        name: normalized,
        lastModified: entry.lastModified,
        size: entry.size,
        contentType: entry.contentType,
      );
    }

    final books = <SilverBulletRemoteBook>[];
    for (final entry in grouped.entries) {
      final chapters = entry.value.values.toList()
        ..sort((a, b) => compareNaturalPath(a.name, b.name));
      books.add(
        SilverBulletRemoteBook(
          title: entry.key,
          folderName: entry.key,
          chapters: List.unmodifiable(chapters),
        ),
      );
    }
    books.sort((a, b) => compareNaturalPath(a.title, b.title));
    return books;
  }

  void _ensureConfigured(SilverBulletConfig config) {
    if (config.baseUrl.trim().isEmpty) {
      throw const SilverBulletException(
        '请先填写目标站点地址',
        isFatalForBatch: true,
      );
    }
    if (config.normalizedBaseUrl.isEmpty) {
      throw const SilverBulletException(
        '站点地址格式不正确',
        isFatalForBatch: true,
      );
    }
    if (config.token.trim().isEmpty) {
      throw const SilverBulletException(
        '请先填写访问令牌',
        isFatalForBatch: true,
      );
    }
  }

  Options _requestOptions(
    SilverBulletConfig config, {
    required ResponseType responseType,
  }) {
    return Options(
      responseType: responseType,
      headers: {
        'Authorization': 'Bearer ${config.token.trim()}',
        'X-Sync-Mode': 'true',
      },
      // 302 跳转至 /.auth 通常意味着令牌无效；不自动跟随以便精确提示认证失败。
      followRedirects: false,
      validateStatus: (status) => status != null && status >= 200 && status < 400,
    );
  }

  void _ensureNotAuthHtml(Response<dynamic> response) {
    final status = response.statusCode ?? 0;
    if (status >= 300 && status < 400) {
      final location = (response.headers.value('location') ?? '').toLowerCase();
      if (location.contains('.auth') || location.contains('login')) {
        throw SilverBulletException(
          '认证失败，请检查访问令牌是否正确',
          statusCode: status,
          isFatalForBatch: true,
        );
      }
      throw SilverBulletException(
        '站点发生了重定向（HTTP $status），请确认填写的是最终站点地址',
        statusCode: status,
        isFatalForBatch: true,
      );
    }
    final contentType =
        (response.headers.value(Headers.contentTypeHeader) ?? '').toLowerCase();
    final bodyText = response.data is String ? response.data as String : '';
    final head = bodyText.trimLeft();
    final lowerHead =
        (head.length > 32 ? head.substring(0, 32) : head).toLowerCase();
    if (contentType.contains('text/html') ||
        lowerHead.startsWith('<!doctype html') ||
        lowerHead.startsWith('<html')) {
      throw SilverBulletException(
        '站点返回了登录页而非数据接口，请检查站点地址与访问令牌',
        statusCode: status,
        isFatalForBatch: true,
      );
    }
  }

  SilverBulletException _translateError(DioException error, String prefix) {
    final status = error.response?.statusCode;
    if (status == 401 || status == 403) {
      return SilverBulletException(
        '认证失败，请检查访问令牌',
        statusCode: status,
        isFatalForBatch: true,
      );
    }
    if (status == 404) {
      return SilverBulletException('目标资源不存在（HTTP 404）', statusCode: status);
    }
    if (error.type == DioExceptionType.connectionTimeout ||
        error.type == DioExceptionType.receiveTimeout ||
        error.type == DioExceptionType.sendTimeout) {
      return SilverBulletException(
        '$prefix：连接超时',
        statusCode: status,
        isFatalForBatch: true,
      );
    }
    if (error.type == DioExceptionType.connectionError) {
      return SilverBulletException(
        '$prefix：无法连接到站点，请检查网络与地址',
        statusCode: status,
        isFatalForBatch: true,
      );
    }
    final detail = status != null ? 'HTTP $status' : (error.message ?? '$error');
    return SilverBulletException('$prefix：$detail', statusCode: status);
  }
}

/// 逐段自然排序：先按路径段（`/`）拆分，每段内把连续数字按数值大小比较（支持任意位数，
/// 不会因超过 64 位整数上限破坏传递性）。
int compareNaturalPath(String a, String b) {
  final segsA = a.split('/');
  final segsB = b.split('/');
  final minSegs = segsA.length < segsB.length ? segsA.length : segsB.length;
  for (var i = 0; i < minSegs; i++) {
    final cmp = _compareNaturalSegment(segsA[i], segsB[i]);
    if (cmp != 0) return cmp;
  }
  return segsA.length.compareTo(segsB.length);
}

int _compareNaturalSegment(String a, String b) {
  final tokensA = _tokenizeNatural(a);
  final tokensB = _tokenizeNatural(b);
  final minLen =
      tokensA.length < tokensB.length ? tokensA.length : tokensB.length;
  for (var i = 0; i < minLen; i++) {
    final ta = tokensA[i];
    final tb = tokensB[i];
    if (ta == tb) continue;
    final aIsDigits = _isAllAsciiDigits(ta);
    final bIsDigits = _isAllAsciiDigits(tb);
    if (aIsDigits && bIsDigits) {
      final cmp = _compareDecimalStrings(ta, tb);
      if (cmp != 0) return cmp;
      continue;
    }
    final cmp = ta.toLowerCase().compareTo(tb.toLowerCase());
    if (cmp != 0) return cmp;
    final exactCmp = ta.compareTo(tb);
    if (exactCmp != 0) return exactCmp;
  }
  return tokensA.length.compareTo(tokensB.length);
}

bool _isAllAsciiDigits(String s) {
  if (s.isEmpty) return false;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c < 0x30 || c > 0x39) return false;
  }
  return true;
}

int _compareDecimalStrings(String a, String b) {
  final strippedA = a.replaceFirst(RegExp(r'^0+'), '');
  final strippedB = b.replaceFirst(RegExp(r'^0+'), '');
  final lenCmp = strippedA.length.compareTo(strippedB.length);
  if (lenCmp != 0) return lenCmp;
  final valCmp = strippedA.compareTo(strippedB);
  if (valCmp != 0) return valCmp;
  // 数值相等时按原字符串长度区分（如 "01" vs "1"），确保严格全序
  return a.length.compareTo(b.length);
}

final _naturalTokenPattern = RegExp(r'[0-9]+|[^0-9]+');

List<String> _tokenizeNatural(String input) =>
    _naturalTokenPattern.allMatches(input).map((m) => m.group(0)!).toList();

final _yamlKeyLinePattern = RegExp(r'^[A-Za-z0-9_.\-$]+\s*:');
final _yamlContinuationLinePattern = RegExp(r'^(?:\s+.*|-\s+.*|#.*)?$');
final _h1LinePattern = RegExp(r'^#\s+(.+?)(?:\s+#+)?\s*$');
final _headingPrefixPattern = RegExp(r'^#{1,6}\s+');
final _thematicBreakPattern = RegExp(
  r'^\s*(?:(?:\*\s*){3,}|(?:-\s*){3,}|(?:_\s*){3,})\s*$',
);
final _leadingIndexPrefixPattern = RegExp(r'^\d{1,5}[\s._\-—、:：]+(.+)$');
final _wikiEmbedPattern = RegExp(r'!\[\[([^\]|]+)(?:\|([^\]]+))?\]\]');
final _wikiLinkPattern = RegExp(r'\[\[([^\]|]+)(?:\|([^\]]+))?\]\]');
final _mdImagePattern = RegExp(r'!\[([^\]]*)\]\([^)\n]*\)');
final _mdLinkPattern = RegExp(r'\[([^\]]+)\]\([^)\n]+\)');
final _boldAsteriskPattern = RegExp(r'\*\*([^*\n]+)\*\*');
final _boldUnderscorePattern =
    RegExp(r'(?<![A-Za-z0-9_])__([^_\n]+)__(?![A-Za-z0-9_])');
final _inlineCodePattern = RegExp(r'`+([^`\n]+)`+');
final _multiBlankLinesPattern = RegExp(r'\n{3,}');

/// 仅在文件开头确实是合法 YAML Frontmatter 时剥离，避免把以 `---` 分隔线起头的
/// 小说正文误判为 Frontmatter 而静默删段。
String _stripYamlFrontmatter(String text) {
  final lines = text.split('\n');
  if (lines.isEmpty || !RegExp(r'^---[ \t]*$').hasMatch(lines.first)) {
    return text;
  }
  var closingIndex = -1;
  var hasYamlKey = false;
  for (var i = 1; i < lines.length; i++) {
    final line = lines[i];
    if (RegExp(r'^(?:---|\.\.\.)[ \t]*$').hasMatch(line)) {
      closingIndex = i;
      break;
    }
    if (_yamlKeyLinePattern.hasMatch(line)) {
      hasYamlKey = true;
      continue;
    }
    if (line.trim().isEmpty) continue;
    if (_yamlContinuationLinePattern.hasMatch(line)) continue;
    // 遇到非 YAML 行（例如中文正文段落），说明开头的 `---` 只是普通分隔线。
    return text;
  }
  if (closingIndex < 0) return text;
  // 允许空 frontmatter（`---\n---`）或包含至少一个 YAML key 的 frontmatter。
  final isEmptyBlock = closingIndex == 1 ||
      lines.sublist(1, closingIndex).every((l) => l.trim().isEmpty);
  if (!hasYamlKey && !isEmptyBlock) return text;
  return lines.sublist(closingIndex + 1).join('\n');
}

String _cleanInlineMarkdown(String line) {
  var result = line;
  result = result.replaceAllMapped(_wikiEmbedPattern, (match) {
    final alias = match.group(2)?.trim();
    return (alias != null && alias.isNotEmpty) ? alias : '';
  });
  result = result.replaceAllMapped(_wikiLinkPattern, (match) {
    final alias = match.group(2)?.trim();
    if (alias != null && alias.isNotEmpty) return alias;
    final target = match.group(1)!.trim();
    final slash = target.lastIndexOf('/');
    return slash >= 0 ? target.substring(slash + 1) : target;
  });
  result = result.replaceAllMapped(_mdImagePattern, (m) => m.group(1)!.trim());
  result = result.replaceAllMapped(_mdLinkPattern, (m) => m.group(1)!);
  result = result.replaceAllMapped(_boldAsteriskPattern, (m) => m.group(1)!);
  result = result.replaceAllMapped(_boldUnderscorePattern, (m) => m.group(1)!);
  result = result.replaceAllMapped(_inlineCodePattern, (m) => m.group(1)!);
  return result;
}

/// 将 SilverBullet 中的单章 Markdown 文本解析为阅读器使用的 [ParsedChapter]。
///
/// - 仅在开头符合 YAML 语法时剥离 Frontmatter，不误伤普通 `---` 分隔线；
/// - 若首行非空文本为一级标题（`# 标题`，且长度合理），提取为章节标题并从正文移除；
/// - 将 Markdown 场景分隔线（如 `*  *  *`）规范为 `***`，轻度清理行内标记并保留中文排版。
ParsedChapter parseSilverBulletMarkdownChapter(
  String rawMarkdown, {
  required String remotePath,
  required int sortOrder,
}) {
  var text = rawMarkdown;
  if (text.startsWith('\uFEFF')) {
    text = text.substring(1);
  }
  text = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  text = _stripYamlFrontmatter(text);

  final lines = text.split('\n');
  String? extractedTitle;
  var bodyStartIndex = 0;

  for (var i = 0; i < lines.length; i++) {
    final trimmed = lines[i].trim();
    if (trimmed.isEmpty) continue;
    final match = _h1LinePattern.firstMatch(trimmed);
    if (match != null) {
      final candidate = _cleanInlineMarkdown(match.group(1)!)
          .trim()
          .replaceAll(RegExp(r'\s+'), ' ');
      if (candidate.isNotEmpty && candidate.length <= 200) {
        extractedTitle = candidate;
        bodyStartIndex = i + 1;
      }
    }
    break;
  }

  final title = (extractedTitle != null && extractedTitle.isNotEmpty)
      ? extractedTitle
      : _fallbackChapterTitle(remotePath);

  final cleanedLines = <String>[];
  for (var i = bodyStartIndex; i < lines.length; i++) {
    var line = lines[i];
    if (_thematicBreakPattern.hasMatch(line)) {
      cleanedLines.add('***');
      continue;
    }
    line = line.replaceFirst(_headingPrefixPattern, '');
    line = _cleanInlineMarkdown(line);
    cleanedLines.add(line);
  }

  final content = cleanedLines
      .join('\n')
      .replaceAll(_multiBlankLinesPattern, '\n\n')
      .trim();

  return ParsedChapter(
    title: title,
    content: content,
    sortOrder: sortOrder,
  );
}

String _fallbackChapterTitle(String remotePath) {
  final normalized = remotePath.replaceAll('\\', '/');
  final fileName = normalized.split('/').last;
  final withoutExt = fileName.toLowerCase().endsWith('.md')
      ? fileName.substring(0, fileName.length - 3)
      : fileName;
  final trimmed = withoutExt.trim();
  final stripped = _leadingIndexPrefixPattern.firstMatch(trimmed);
  if (stripped != null && stripped.group(1)!.trim().isNotEmpty) {
    return stripped.group(1)!.trim();
  }
  return trimmed.isEmpty ? '未命名章节' : trimmed;
}
