import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:xml/xml.dart';

import '../models/book_source.dart';
import '../parsers/epub_parser.dart';
import 'silverbullet_service.dart';

/// 从 YAML Frontmatter 提取的可选书籍元数据。
class RemoteBookMetadata {
  final String? author;
  final String? description;
  final String? seriesName;
  final double? seriesIndex;

  const RemoteBookMetadata({
    this.author,
    this.description,
    this.seriesName,
    this.seriesIndex,
  });
}

/// 各类在线书源的统一适配接口。
abstract interface class BookSourceAdapter {
  BookSourceType get type;

  Future<List<RemoteBookItem>> listBooks(BookSourceConfig config);

  Future<String> fetchChapterMarkdown(
    BookSourceConfig config,
    RemoteChapterRef chapter,
  );

  Future<RemoteCoverPayload?> fetchCover(
    BookSourceConfig config,
    RemoteBookItem book,
  );

  Future<Uint8List> downloadBookFile(
    BookSourceConfig config,
    RemoteBookItem book,
  );

  Future<RemoteBookMetadata?> fetchExtraMetadata(
    BookSourceConfig config,
    RemoteBookItem book,
  );
}

/// 共享工具：解析 Markdown YAML Frontmatter 里的书籍元数据与识别封面文件。
class BookSourceFormatHelpers {
  const BookSourceFormatHelpers._();

  static const _coverNames = {
    'cover.jpg',
    'cover.jpeg',
    'cover.png',
    'cover.webp',
  };

  static bool isCoverFileName(String name) =>
      _coverNames.contains(name.toLowerCase());

  static String extensionOf(String path) {
    final clean = path.split('?').first.split('#').first;
    final dot = clean.lastIndexOf('.');
    if (dot < 0 || dot == clean.length - 1) return 'jpg';
    return clean.substring(dot + 1).toLowerCase();
  }

  /// 从 YAML Frontmatter 中提取 `author` / `description` / `series` / `seriesIndex`。
  static RemoteBookMetadata? parseYamlBookMetadata(String markdown) {
    final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (!normalized.startsWith('---\n')) return null;
    final end = normalized.indexOf('\n---', 4);
    if (end < 0) return null;
    final header = normalized.substring(4, end);
    final map = <String, String>{};
    for (final rawLine in header.split('\n')) {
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
        map[key] = value;
      }
    }
    if (map.isEmpty) return null;
    final author = map['author'];
    final description = map['description'] ?? map['summary'];
    final seriesName = map['series'] ?? map['seriesname'] ?? map['series_name'];
    final rawIndex = map['seriesindex'] ?? map['series_index'] ?? map['volume'];
    final seriesIndex = rawIndex == null ? null : double.tryParse(rawIndex);
    if (author == null &&
        description == null &&
        seriesName == null &&
        seriesIndex == null) {
      return null;
    }
    return RemoteBookMetadata(
      author: author,
      description: description,
      seriesName: seriesName,
      seriesIndex: seriesIndex,
    );
  }

  static Map<String, String> buildAuthHeaders(BookSourceConfig config) {
    final token = config.token.trim();
    final username = config.username.trim();
    if (username.isNotEmpty && token.isNotEmpty) {
      final encoded = base64Encode(utf8.encode('$username:$token'));
      return {'Authorization': 'Basic $encoded'};
    }
    if (token.isNotEmpty) {
      return {'Authorization': 'Bearer $token'};
    }
    return const {};
  }
}

/// 1. SilverBullet 书源适配器（复用 [SilverBulletService]，并补齐封面与元数据文件支持）。
class SilverBulletBookSourceAdapter implements BookSourceAdapter {
  final SilverBulletService _service;
  final Dio _dio;

  SilverBulletBookSourceAdapter({
    SilverBulletService? service,
    Dio? dio,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 60),
                validateStatus: (code) => code != null && code < 500,
              ),
            ),
        _service = service ??
            SilverBulletService(
              dio ??
                  Dio(
                    BaseOptions(
                      connectTimeout: const Duration(seconds: 20),
                      receiveTimeout: const Duration(seconds: 60),
                    ),
                  ),
            );

  @override
  BookSourceType get type => BookSourceType.silverbullet;

  SilverBulletConfig _toLegacyConfig(BookSourceConfig config) =>
      SilverBulletConfig(baseUrl: config.url, token: config.token);

  @override
  Future<List<RemoteBookItem>> listBooks(BookSourceConfig config) async {
    final legacy = _toLegacyConfig(config);
    final entries = await _service.listFiles(legacy);
    final canonicalBase = legacy.normalizedBaseUrl;
    final legacyBooks = SilverBulletService.groupSilverBulletBooks(entries);

    // 按目录索引封面文件（如 `<书名>/cover.jpg`）。
    final coverByFolder = <String, SilverBulletFileEntry>{};
    for (final entry in entries) {
      final slash = entry.name.indexOf('/');
      if (slash <= 0) continue;
      final folder = entry.name.substring(0, slash);
      final rest = entry.name.substring(slash + 1);
      if (!rest.contains('/') &&
          BookSourceFormatHelpers.isCoverFileName(rest)) {
        coverByFolder.putIfAbsent(folder, () => entry);
      }
    }

    return [
      for (final book in legacyBooks)
        RemoteBookItem(
          sourceId: config.id,
          sourceType: BookSourceType.silverbullet,
          sourceKey: 'sb|$canonicalBase|${book.folderName}',
          title: book.title,
          kind: RemoteBookKind.structuredChapters,
          coverRef: coverByFolder[book.folderName]?.name,
          coverVersionToken: coverByFolder[book.folderName] == null
              ? null
              : '${coverByFolder[book.folderName]!.lastModified}:${coverByFolder[book.folderName]!.size}',
          chapters: [
            for (final ch in book.chapters)
              RemoteChapterRef(
                path: ch.name,
                versionToken: '${ch.lastModified}:${ch.size}',
                fallbackTitle: _fallbackTitle(ch.name),
              ),
          ],
        ),
    ];
  }

  @override
  Future<String> fetchChapterMarkdown(
    BookSourceConfig config,
    RemoteChapterRef chapter,
  ) {
    return _service.readFile(_toLegacyConfig(config), chapter.path);
  }

  @override
  Future<RemoteCoverPayload?> fetchCover(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    final coverPath = book.coverRef;
    if (coverPath == null || coverPath.isEmpty) return null;
    try {
      final url = _toLegacyConfig(config).fileUrl(coverPath);
      final response = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: BookSourceFormatHelpers.buildAuthHeaders(config),
        ),
      );
      final data = response.data;
      if (response.statusCode != null &&
          response.statusCode! >= 200 &&
          response.statusCode! < 300 &&
          data != null &&
          data.isNotEmpty) {
        return RemoteCoverPayload(
          bytes: Uint8List.fromList(data),
          extension: BookSourceFormatHelpers.extensionOf(coverPath),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<RemoteBookMetadata?> fetchExtraMetadata(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    // 若站点根目录存在 `<书名>.md`，尝试读取其中的 YAML Frontmatter 元数据。
    try {
      final md = await _service.readFile(
        _toLegacyConfig(config),
        '${book.title}.md',
      );
      return BookSourceFormatHelpers.parseYamlBookMetadata(md);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<Uint8List> downloadBookFile(
    BookSourceConfig config,
    RemoteBookItem book,
  ) {
    throw UnsupportedError('SilverBullet 书源按章节同步，不走整本文件下载');
  }

  static String _fallbackTitle(String path) {
    final name = path.split('/').last;
    return name.toLowerCase().endsWith('.md')
        ? name.substring(0, name.length - 3)
        : name;
  }
}

/// 2. GitHub 仓库 Markdown 书源适配器（公开/私有仓库 + 按 Git blob SHA 增量同步）。
class GitHubBookSourceAdapter implements BookSourceAdapter {
  static const _ignoredFolders = {
    '.git',
    '.github',
    'node_modules',
    'assets',
    'images',
    'img',
    'scripts',
    'readingnotes',
    'reading_notes',
    '_notes',
  };

  final Dio _dio;

  GitHubBookSourceAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 60),
                validateStatus: (code) => code != null && code < 500,
              ),
            );

  @override
  BookSourceType get type => BookSourceType.github;

  /// 解析 `owner/repo` 或 `https://github.com/owner/repo(/tree/branch/path)`。
  static ({String owner, String repo, String? branch, String? rootPath})
      parseRepoLocation(BookSourceConfig config) {
    var raw = config.url.trim();
    if (raw.isEmpty) {
      throw const BookSourceException('请填写 GitHub 仓库地址（例如 owner/repo）');
    }
    raw = raw.replaceAll(RegExp(r'\.git$'), '');

    String? parsedBranch;
    String? parsedRoot;
    String owner;
    String repo;

    if (raw.startsWith('http://') || raw.startsWith('https://')) {
      final uri = Uri.tryParse(raw);
      if (uri == null || uri.pathSegments.length < 2) {
        throw const BookSourceException('GitHub 仓库 URL 格式无效');
      }
      owner = uri.pathSegments[0].trim();
      repo = uri.pathSegments[1].trim();
      if (uri.pathSegments.length >= 4 && uri.pathSegments[2] == 'tree') {
        parsedBranch = uri.pathSegments[3].trim();
        if (uri.pathSegments.length > 4) {
          parsedRoot = uri.pathSegments.sublist(4).join('/');
        }
      }
    } else {
      final parts = raw.split('/').where((s) => s.trim().isNotEmpty).toList();
      if (parts.length < 2) {
        throw const BookSourceException('请按 owner/repo 格式填写 GitHub 仓库');
      }
      owner = parts[0].trim();
      repo = parts[1].trim();
      if (parts.length > 2) {
        parsedRoot = parts.sublist(2).join('/');
      }
    }

    final branch = config.branch.trim().isNotEmpty
        ? config.branch.trim()
        : parsedBranch;
    final rootPath = config.rootPath.trim().isNotEmpty
        ? config.rootPath.trim()
        : parsedRoot;
    return (
      owner: owner,
      repo: repo,
      branch: branch,
      rootPath: rootPath?.replaceAll(RegExp(r'^/+|/+$'), ''),
    );
  }

  Map<String, String> _apiHeaders(
    BookSourceConfig config, {
    String accept = 'application/vnd.github+json',
  }) {
    final headers = <String, String>{
      'Accept': accept,
      'User-Agent': 'Yunchuang-Reader',
      'X-GitHub-Api-Version': '2022-11-28',
    };
    final token = config.token.trim();
    if (token.isNotEmpty) {
      headers['Authorization'] = 'Bearer $token';
    }
    return headers;
  }

  Future<String> _resolveBranch(
    BookSourceConfig config,
    String owner,
    String repo,
    String? explicitBranch,
  ) async {
    if (explicitBranch != null && explicitBranch.isNotEmpty) {
      return explicitBranch;
    }
    final response = await _dio.get<dynamic>(
      'https://api.github.com/repos/$owner/$repo',
      options: Options(headers: _apiHeaders(config)),
    );
    _checkGitHubStatus(response, context: '读取仓库信息');
    final data = response.data;
    if (data is Map && data['default_branch'] is String) {
      final branch = (data['default_branch'] as String).trim();
      if (branch.isNotEmpty) return branch;
    }
    return 'main';
  }

  @override
  Future<List<RemoteBookItem>> listBooks(BookSourceConfig config) async {
    final loc = parseRepoLocation(config);
    final branch = await _resolveBranch(config, loc.owner, loc.repo, loc.branch);

    final treeResponse = await _dio.get<dynamic>(
      'https://api.github.com/repos/${loc.owner}/${loc.repo}/git/trees/${Uri.encodeComponent(branch)}',
      queryParameters: const {'recursive': '1'},
      options: Options(headers: _apiHeaders(config)),
    );
    _checkGitHubStatus(treeResponse, context: '读取仓库目录树');
    final data = treeResponse.data;
    if (data is! Map || data['tree'] is! List) {
      throw const BookSourceException('GitHub 目录树响应格式异常');
    }

    final prefix = (loc.rootPath == null || loc.rootPath!.isEmpty)
        ? ''
        : '${loc.rootPath!}/';
    final entries = <({String relPath, String fullPath, String sha})>[];
    for (final raw in data['tree'] as List) {
      if (raw is! Map || raw['type'] != 'blob') continue;
      final fullPath = (raw['path'] ?? '').toString();
      final sha = (raw['sha'] ?? '').toString();
      if (fullPath.isEmpty || sha.isEmpty) continue;
      if (prefix.isNotEmpty && !fullPath.startsWith(prefix)) continue;
      final rel = prefix.isEmpty ? fullPath : fullPath.substring(prefix.length);
      if (rel.isEmpty) continue;
      entries.add((relPath: rel, fullPath: fullPath, sha: sha));
    }

    return discoverBooksFromTree(
      config: config,
      owner: loc.owner,
      repo: loc.repo,
      branch: branch,
      rootPath: loc.rootPath,
      entries: entries,
    );
  }

  List<RemoteBookItem> discoverBooksFromTree({
    required BookSourceConfig config,
    required String owner,
    required String repo,
    required String branch,
    String? rootPath,
    required List<({String relPath, String fullPath, String sha})> entries,
  }) {
    final folderChapters = <String, List<RemoteChapterRef>>{};
    final folderCovers = <String, ({String path, String sha})>{};
    final rootChapters = <RemoteChapterRef>[];
    ({String path, String sha})? rootCover;

    for (final item in entries) {
      final segments = item.relPath.split('/');
      if (segments.any((s) => s.startsWith('.'))) continue;
      final fileName = segments.last;
      final lower = fileName.toLowerCase();

      if (segments.length == 1) {
        if (BookSourceFormatHelpers.isCoverFileName(lower)) {
          rootCover ??= (path: item.fullPath, sha: item.sha);
        } else if (lower.endsWith('.md') &&
            lower != 'readme.md' &&
            lower != 'index.md') {
          rootChapters.add(
            RemoteChapterRef(
              path: item.fullPath,
              versionToken: item.sha,
              fallbackTitle: fileName.substring(0, fileName.length - 3),
            ),
          );
        }
        continue;
      }

      final folder = segments.first;
      if (_ignoredFolders.contains(folder.toLowerCase())) continue;

      if (segments.length == 2 &&
          BookSourceFormatHelpers.isCoverFileName(lower)) {
        folderCovers.putIfAbsent(
          folder,
          () => (path: item.fullPath, sha: item.sha),
        );
        continue;
      }

      if (!lower.endsWith('.md') ||
          lower == 'readme.md' ||
          lower == 'index.md') {
        continue;
      }

      folderChapters.putIfAbsent(folder, () => []).add(
            RemoteChapterRef(
              path: item.fullPath,
              versionToken: item.sha,
              fallbackTitle: fileName.substring(0, fileName.length - 3),
            ),
          );
    }

    final books = <RemoteBookItem>[];
    final repoSlug = '$owner/$repo'.toLowerCase();
    final sortedFolders = folderChapters.keys.toList()
      ..sort(compareNaturalPath);

    for (final folder in sortedFolders) {
      final chapters = folderChapters[folder]!
        ..sort((a, b) => compareNaturalPath(a.path, b.path));
      if (chapters.isEmpty) continue;
      final cover = folderCovers[folder];
      books.add(
        RemoteBookItem(
          sourceId: config.id,
          sourceType: BookSourceType.github,
          sourceKey: 'gh|$repoSlug|$branch|${rootPath ?? ''}|$folder',
          title: folder,
          author: owner,
          kind: RemoteBookKind.structuredChapters,
          chapters: chapters,
          coverRef: cover?.path,
          coverVersionToken: cover?.sha,
        ),
      );
    }

    // 若仓库/指定子目录下直接平铺章节文件而无子目录书目，则将整个目录识别为一本书。
    if (books.isEmpty && rootChapters.isNotEmpty) {
      rootChapters.sort(
        (a, b) => compareNaturalPath(a.path, b.path),
      );
      final title = (rootPath != null && rootPath.isNotEmpty)
          ? rootPath.split('/').last
          : repo;
      books.add(
        RemoteBookItem(
          sourceId: config.id,
          sourceType: BookSourceType.github,
          sourceKey: 'gh|$repoSlug|$branch|${rootPath ?? ''}|.',
          title: title,
          author: owner,
          kind: RemoteBookKind.structuredChapters,
          chapters: rootChapters,
          coverRef: rootCover?.path,
          coverVersionToken: rootCover?.sha,
        ),
      );
    }

    return books;
  }

  String _encodeGitHubPath(String path) => path
      .split('/')
      .where((s) => s.isNotEmpty)
      .map(Uri.encodeComponent)
      .join('/');

  @override
  Future<String> fetchChapterMarkdown(
    BookSourceConfig config,
    RemoteChapterRef chapter,
  ) async {
    final loc = parseRepoLocation(config);
    final branch = await _resolveBranch(config, loc.owner, loc.repo, loc.branch);
    final encoded = _encodeGitHubPath(chapter.path);
    final response = await _dio.get<String>(
      'https://api.github.com/repos/${loc.owner}/${loc.repo}/contents/$encoded',
      queryParameters: {'ref': branch},
      options: Options(
        responseType: ResponseType.plain,
        headers: _apiHeaders(config, accept: 'application/vnd.github.raw+json'),
      ),
    );
    _checkGitHubStatus(response, context: '读取章节 ${chapter.path}');
    return response.data ?? '';
  }

  @override
  Future<RemoteCoverPayload?> fetchCover(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    final coverPath = book.coverRef;
    if (coverPath == null || coverPath.isEmpty) return null;
    try {
      final loc = parseRepoLocation(config);
      final branch =
          await _resolveBranch(config, loc.owner, loc.repo, loc.branch);
      final encoded = _encodeGitHubPath(coverPath);
      final response = await _dio.get<List<int>>(
        'https://api.github.com/repos/${loc.owner}/${loc.repo}/contents/$encoded',
        queryParameters: {'ref': branch},
        options: Options(
          responseType: ResponseType.bytes,
          headers:
              _apiHeaders(config, accept: 'application/vnd.github.raw+json'),
        ),
      );
      final data = response.data;
      if (response.statusCode != null &&
          response.statusCode! >= 200 &&
          response.statusCode! < 300 &&
          data != null &&
          data.isNotEmpty) {
        return RemoteCoverPayload(
          bytes: Uint8List.fromList(data),
          extension: BookSourceFormatHelpers.extensionOf(coverPath),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<RemoteBookMetadata?> fetchExtraMetadata(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    return null;
  }

  @override
  Future<Uint8List> downloadBookFile(
    BookSourceConfig config,
    RemoteBookItem book,
  ) {
    throw UnsupportedError('GitHub Markdown 书源按章节同步，不走整本文件下载');
  }

  static void _checkGitHubStatus(
    Response<dynamic> response, {
    required String context,
  }) {
    final code = response.statusCode ?? 0;
    if (code >= 200 && code < 300) return;
    if (code == 401) {
      throw const BookSourceException('GitHub 令牌无效或已过期（HTTP 401）');
    }
    if (code == 403) {
      throw const BookSourceException(
        'GitHub 访问被拒或触发频率限制（HTTP 403），建议填写 Personal Access Token',
      );
    }
    if (code == 404) {
      throw BookSourceException('$context失败：仓库、分支或路径不存在（HTTP 404）');
    }
    throw BookSourceException('$context失败（HTTP $code）');
  }
}

/// 3. OPDS 1.2 Atom 书库适配器（兼容 Calibre-Web / Komga / Kavita 等）。
class OpdsBookSourceAdapter implements BookSourceAdapter {
  final Dio _dio;

  OpdsBookSourceAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 90),
                validateStatus: (code) => code != null && code < 500,
              ),
            );

  @override
  BookSourceType get type => BookSourceType.opds;

  @override
  Future<List<RemoteBookItem>> listBooks(BookSourceConfig config) async {
    final feedUri = _parseHttpUri(config.url, label: 'OPDS 目录地址');
    final response = await _dio.get<String>(
      feedUri.toString(),
      options: Options(
        responseType: ResponseType.plain,
        headers: {
          'Accept': 'application/atom+xml, application/xml, text/xml, */*',
          ...BookSourceFormatHelpers.buildAuthHeaders(config),
        },
      ),
    );
    _checkHttpStatus(response, context: '读取 OPDS 目录');
    return parseOpdsFeed(
      config: config,
      feedUri: feedUri,
      xmlBody: response.data ?? '',
    );
  }

  List<RemoteBookItem> parseOpdsFeed({
    required BookSourceConfig config,
    required Uri feedUri,
    required String xmlBody,
  }) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlBody);
    } on XmlException catch (e) {
      throw BookSourceException('OPDS XML 解析失败：${e.message}');
    }

    final books = <RemoteBookItem>[];
    for (final entry in doc.findAllElements('entry')) {
      final title = _firstText(entry, 'title')?.trim() ?? '';
      if (title.isEmpty) continue;

      final entryId = _firstText(entry, 'id')?.trim() ?? title;
      final updated = _firstText(entry, 'updated')?.trim() ?? '';
      final author = entry
          .findElements('author')
          .map((a) => _firstText(a, 'name')?.trim() ?? '')
          .where((s) => s.isNotEmpty)
          .join('、');
      final rawDesc =
          _firstText(entry, 'summary') ?? _firstText(entry, 'content');
      final description = rawDesc == null || rawDesc.trim().isEmpty
          ? null
          : EpubParser.stripHtml(rawDesc).trim();

      String? downloadUrl;
      String? fileFormat;
      int bestPriority = 99;
      String? coverUrl;

      for (final link in entry.findElements('link')) {
        final href = link.getAttribute('href')?.trim();
        if (href == null || href.isEmpty) continue;
        final rel = (link.getAttribute('rel') ?? '').trim().toLowerCase();
        final mime = (link.getAttribute('type') ?? '').trim().toLowerCase();
        final resolved = feedUri.resolve(href).toString();

        if (rel.startsWith('http://opds-spec.org/acquisition')) {
          final picked = _pickSupportedFormat(mime, href);
          if (picked != null && picked.priority < bestPriority) {
            bestPriority = picked.priority;
            fileFormat = picked.format;
            downloadUrl = resolved;
          }
        } else if (rel == 'http://opds-spec.org/image' ||
            (coverUrl == null &&
                rel == 'http://opds-spec.org/image/thumbnail')) {
          coverUrl = resolved;
        }
      }

      if (downloadUrl == null || fileFormat == null) continue;

      books.add(
        RemoteBookItem(
          sourceId: config.id,
          sourceType: BookSourceType.opds,
          sourceKey: 'opds|${feedUri.origin}${feedUri.path}|$entryId',
          title: title,
          author: author,
          description: description,
          kind: RemoteBookKind.downloadableFile,
          downloadUrl: downloadUrl,
          fileFormat: fileFormat,
          fileVersionToken: updated.isNotEmpty ? updated : downloadUrl,
          coverRef: coverUrl,
          coverVersionToken: coverUrl,
        ),
      );
    }

    return books;
  }

  static ({String format, int priority})? _pickSupportedFormat(
    String mime,
    String href,
  ) {
    final lowerHref = href.split('?').first.toLowerCase();
    if (mime.contains('epub') || lowerHref.endsWith('.epub')) {
      return (format: 'epub', priority: 1);
    }
    if (mime.contains('text/plain') || lowerHref.endsWith('.txt')) {
      return (format: 'txt', priority: 2);
    }
    if (mime.contains('application/pdf') || lowerHref.endsWith('.pdf')) {
      return (format: 'pdf', priority: 3);
    }
    return null;
  }

  @override
  Future<Uint8List> downloadBookFile(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    final url = book.downloadUrl;
    if (url == null || url.isEmpty) {
      throw const BookSourceException('该 OPDS 书目缺少下载链接');
    }
    final response = await _dio.get<List<int>>(
      url,
      options: Options(
        responseType: ResponseType.bytes,
        headers: BookSourceFormatHelpers.buildAuthHeaders(config),
      ),
    );
    _checkHttpStatus(response, context: '下载《${book.title}》');
    final data = response.data;
    if (data == null || data.isEmpty) {
      throw BookSourceException('《${book.title}》下载内容为空');
    }
    return Uint8List.fromList(data);
  }

  @override
  Future<RemoteCoverPayload?> fetchCover(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    final url = book.coverRef;
    if (url == null || url.isEmpty) return null;
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: BookSourceFormatHelpers.buildAuthHeaders(config),
        ),
      );
      final data = response.data;
      if (response.statusCode != null &&
          response.statusCode! >= 200 &&
          response.statusCode! < 300 &&
          data != null &&
          data.isNotEmpty) {
        return RemoteCoverPayload(
          bytes: Uint8List.fromList(data),
          extension: BookSourceFormatHelpers.extensionOf(url),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String> fetchChapterMarkdown(
    BookSourceConfig config,
    RemoteChapterRef chapter,
  ) {
    throw UnsupportedError('OPDS 书源按整本文件导入');
  }

  @override
  Future<RemoteBookMetadata?> fetchExtraMetadata(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    return null;
  }
}

/// 4. RSS 2.0 / Atom 1.0 连载订阅书源适配器。
///
/// 将一条订阅源识别为一本连载书籍，每篇 `<item>` / `<entry>` 转为一章并按时间正序排列。
class RssBookSourceAdapter implements BookSourceAdapter {
  final Dio _dio;

  RssBookSourceAdapter({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 60),
                validateStatus: (code) => code != null && code < 500,
              ),
            );

  @override
  BookSourceType get type => BookSourceType.rss;

  @override
  Future<List<RemoteBookItem>> listBooks(BookSourceConfig config) async {
    final feedUri = _parseHttpUri(config.url, label: 'RSS / Atom 订阅地址');
    final response = await _dio.get<String>(
      feedUri.toString(),
      options: Options(
        responseType: ResponseType.plain,
        headers: {
          'Accept':
              'application/rss+xml, application/atom+xml, application/xml, text/xml, */*',
          ...BookSourceFormatHelpers.buildAuthHeaders(config),
        },
      ),
    );
    _checkHttpStatus(response, context: '读取 RSS 订阅');
    return parseFeed(
      config: config,
      feedUri: feedUri,
      xmlBody: response.data ?? '',
    );
  }

  List<RemoteBookItem> parseFeed({
    required BookSourceConfig config,
    required Uri feedUri,
    required String xmlBody,
  }) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlBody);
    } on XmlException catch (e) {
      throw BookSourceException('RSS / Atom XML 解析失败：${e.message}');
    }

    final root = doc.rootElement;
    final rootName = root.name.local.toLowerCase();

    if (rootName == 'feed') {
      return _parseAtomFeed(config: config, feedUri: feedUri, feed: root);
    }
    final channel = root.findElements('channel').firstOrNull;
    if (channel != null) {
      return _parseRssChannel(
        config: config,
        feedUri: feedUri,
        channel: channel,
      );
    }
    throw const BookSourceException('不支持的订阅格式（需要 RSS 2.0 或 Atom 1.0）');
  }

  List<RemoteBookItem> _parseRssChannel({
    required BookSourceConfig config,
    required Uri feedUri,
    required XmlElement channel,
  }) {
    final title = _firstText(channel, 'title')?.trim();
    final bookTitle = (title != null && title.isNotEmpty)
        ? title
        : config.displayName;
    final desc = _firstText(channel, 'description')?.trim();
    final author = _firstText(channel, 'managingEditor')?.trim() ??
        _firstText(channel, 'author')?.trim() ??
        '';
    String? coverUrl =
        _firstText(channel.findElements('image').firstOrNull, 'url')?.trim();
    if (coverUrl != null && coverUrl.isNotEmpty) {
      coverUrl = feedUri.resolve(coverUrl).toString();
    }

    final rawItems = <({
      RemoteChapterRef ref,
      DateTime? publishedAt,
      int originalOrder,
    })>[];

    var idx = 0;
    for (final item in channel.findElements('item')) {
      final itemTitle = _firstText(item, 'title')?.trim() ?? '第 ${idx + 1} 章';
      final guid = _firstText(item, 'guid')?.trim() ??
          _firstText(item, 'link')?.trim() ??
          '$idx:$itemTitle';
      final pubDateRaw = _firstText(item, 'pubDate')?.trim() ?? '';
      final htmlOrText = _findElementTextByLocalName(item, 'encoded') ??
          _firstText(item, 'description') ??
          '';
      final body = _cleanFeedContent(htmlOrText);
      if (body.isEmpty) {
        idx++;
        continue;
      }
      final bodyHash = sha256.convert(utf8.encode(body)).toString().substring(0, 12);
      rawItems.add((
        ref: RemoteChapterRef(
          path: guid,
          versionToken: '$pubDateRaw|$bodyHash',
          fallbackTitle: itemTitle,
          inlineContent: body,
        ),
        publishedAt: _tryParseFeedDate(pubDateRaw),
        originalOrder: idx,
      ));
      idx++;
    }

    if (rawItems.isEmpty) return const [];
    final chapters = _sortFeedChaptersChronologically(rawItems);

    return [
      RemoteBookItem(
        sourceId: config.id,
        sourceType: BookSourceType.rss,
        sourceKey: 'rss|${feedUri.toString()}',
        title: bookTitle,
        author: author,
        description: desc == null || desc.isEmpty ? null : EpubParser.stripHtml(desc),
        kind: RemoteBookKind.structuredChapters,
        chapters: chapters,
        coverRef: coverUrl,
        coverVersionToken: coverUrl,
      ),
    ];
  }

  List<RemoteBookItem> _parseAtomFeed({
    required BookSourceConfig config,
    required Uri feedUri,
    required XmlElement feed,
  }) {
    final title = _firstText(feed, 'title')?.trim();
    final bookTitle = (title != null && title.isNotEmpty)
        ? title
        : config.displayName;
    final subtitle = _firstText(feed, 'subtitle')?.trim();
    final author = feed
        .findElements('author')
        .map((a) => _firstText(a, 'name')?.trim() ?? '')
        .where((s) => s.isNotEmpty)
        .join('、');
    final rawCover =
        _firstText(feed, 'logo')?.trim() ?? _firstText(feed, 'icon')?.trim();
    final coverUrl = (rawCover != null && rawCover.isNotEmpty)
        ? feedUri.resolve(rawCover).toString()
        : null;

    final rawItems = <({
      RemoteChapterRef ref,
      DateTime? publishedAt,
      int originalOrder,
    })>[];

    var idx = 0;
    for (final entry in feed.findElements('entry')) {
      final itemTitle = _firstText(entry, 'title')?.trim() ?? '第 ${idx + 1} 章';
      final id = _firstText(entry, 'id')?.trim() ?? '$idx:$itemTitle';
      final dateRaw = _firstText(entry, 'published')?.trim() ??
          _firstText(entry, 'updated')?.trim() ??
          '';
      final htmlOrText =
          _firstText(entry, 'content') ?? _firstText(entry, 'summary') ?? '';
      final body = _cleanFeedContent(htmlOrText);
      if (body.isEmpty) {
        idx++;
        continue;
      }
      final bodyHash = sha256.convert(utf8.encode(body)).toString().substring(0, 12);
      rawItems.add((
        ref: RemoteChapterRef(
          path: id,
          versionToken: '$dateRaw|$bodyHash',
          fallbackTitle: itemTitle,
          inlineContent: body,
        ),
        publishedAt: _tryParseFeedDate(dateRaw),
        originalOrder: idx,
      ));
      idx++;
    }

    if (rawItems.isEmpty) return const [];
    final chapters = _sortFeedChaptersChronologically(rawItems);

    return [
      RemoteBookItem(
        sourceId: config.id,
        sourceType: BookSourceType.rss,
        sourceKey: 'rss|${feedUri.toString()}',
        title: bookTitle,
        author: author,
        description: subtitle == null || subtitle.isEmpty
            ? null
            : EpubParser.stripHtml(subtitle),
        kind: RemoteBookKind.structuredChapters,
        chapters: chapters,
        coverRef: coverUrl,
        coverVersionToken: coverUrl,
      ),
    ];
  }

  /// RSS/Atom 订阅通常最新文章在最前面；排成连载章节时按发布时间升序（旧 → 新）。
  static List<RemoteChapterRef> _sortFeedChaptersChronologically(
    List<({RemoteChapterRef ref, DateTime? publishedAt, int originalOrder})>
        items,
  ) {
    final allDated = items.every((e) => e.publishedAt != null);
    final sorted = List.of(items);
    if (allDated) {
      sorted.sort((a, b) {
        final cmp = a.publishedAt!.compareTo(b.publishedAt!);
        return cmp != 0 ? cmp : b.originalOrder.compareTo(a.originalOrder);
      });
    } else {
      // 无完整时间戳时反转列表，使最早发布的条目排在前面。
      sorted.sort((a, b) => b.originalOrder.compareTo(a.originalOrder));
    }
    return [for (final item in sorted) item.ref];
  }

  static String _cleanFeedContent(String raw) {
    final stripped = EpubParser.stripHtml(raw).trim();
    return stripped.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  }

  static DateTime? _tryParseFeedDate(String raw) {
    if (raw.isEmpty) return null;
    final iso = DateTime.tryParse(raw);
    if (iso != null) return iso.toUtc();
    // 兼容常见 RFC 822 / RFC 2822 日期，例如 "Mon, 29 Dec 2026 08:00:00 +0800"
    final match = RegExp(
      r'(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+(\d{2}):(\d{2})(?::(\d{2}))?',
    ).firstMatch(raw);
    if (match == null) return null;
    const months = {
      'jan': 1,
      'feb': 2,
      'mar': 3,
      'apr': 4,
      'may': 5,
      'jun': 6,
      'jul': 7,
      'aug': 8,
      'sep': 9,
      'oct': 10,
      'nov': 11,
      'dec': 12,
    };
    final month = months[match.group(2)!.toLowerCase()];
    if (month == null) return null;
    final day = int.parse(match.group(1)!);
    final year = int.parse(match.group(3)!);
    final hour = int.parse(match.group(4)!);
    final minute = int.parse(match.group(5)!);
    final second = int.tryParse(match.group(6) ?? '0') ?? 0;
    return DateTime.utc(year, month, day, hour, minute, second);
  }

  @override
  Future<String> fetchChapterMarkdown(
    BookSourceConfig config,
    RemoteChapterRef chapter,
  ) async {
    return chapter.inlineContent ?? '';
  }

  @override
  Future<RemoteCoverPayload?> fetchCover(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    final url = book.coverRef;
    if (url == null || url.isEmpty) return null;
    try {
      final response = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: BookSourceFormatHelpers.buildAuthHeaders(config),
        ),
      );
      final data = response.data;
      if (response.statusCode != null &&
          response.statusCode! >= 200 &&
          response.statusCode! < 300 &&
          data != null &&
          data.isNotEmpty) {
        return RemoteCoverPayload(
          bytes: Uint8List.fromList(data),
          extension: BookSourceFormatHelpers.extensionOf(url),
        );
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<RemoteBookMetadata?> fetchExtraMetadata(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async {
    return null;
  }

  @override
  Future<Uint8List> downloadBookFile(
    BookSourceConfig config,
    RemoteBookItem book,
  ) {
    throw UnsupportedError('RSS 订阅书源按章节同步');
  }
}

Uri _parseHttpUri(String raw, {required String label}) {
  final trimmed = raw.trim();
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    throw BookSourceException('$label格式无效（需要 http:// 或 https:// 开头）');
  }
  return uri;
}

void _checkHttpStatus(
  Response<dynamic> response, {
  required String context,
}) {
  final code = response.statusCode ?? 0;
  if (code >= 200 && code < 300) return;
  if (code == 401 || code == 403) {
    throw BookSourceException('$context认证失败（HTTP $code），请检查凭据');
  }
  if (code == 404) {
    throw BookSourceException('$context失败：目标地址不存在（HTTP 404）');
  }
  throw BookSourceException('$context失败（HTTP $code）');
}

String? _firstText(XmlElement? parent, String localName) {
  if (parent == null) return null;
  for (final child in parent.childElements) {
    if (child.name.local == localName) {
      return child.innerText;
    }
  }
  return null;
}

String? _findElementTextByLocalName(XmlElement parent, String localName) {
  for (final child in parent.childElements) {
    if (child.name.local.toLowerCase() == localName.toLowerCase()) {
      return child.innerText;
    }
  }
  return null;
}
