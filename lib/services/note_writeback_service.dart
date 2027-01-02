import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../database/app_database.dart';
import '../models/book_source.dart';
import 'book_source_adapters.dart';
import 'note_service.dart';
import 'silverbullet_service.dart';

/// 单次读书笔记回写远端书源的结果。
class NoteWritebackResult {
  final BookSourceConfig source;
  final String remotePath;
  final int noteCount;
  final bool updatedExisting;

  const NoteWritebackResult({
    required this.source,
    required this.remotePath,
    required this.noteCount,
    required this.updatedExisting,
  });

  String get summary =>
      '已将 $noteCount 条笔记同步至 ${source.displayName}（$remotePath）';
}

/// 将单本书的划线、批注与书签格式化为结构化 Markdown，并回写到 SilverBullet 或 GitHub。
class NoteWritebackService {
  static const defaultDirectoryKey = 'notesWritebackDirectory';
  static const defaultDirectory = 'ReadingNotes';

  final Dio _dio;
  final SilverBulletService _silverBullet;
  final DateTime Function() _now;

  NoteWritebackService({
    Dio? dio,
    SilverBulletService? silverBullet,
    DateTime Function()? now,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 20),
                receiveTimeout: const Duration(seconds: 60),
                validateStatus: (code) => code != null && code < 500,
              ),
            ),
        _silverBullet = silverBullet ??
            SilverBulletService(
              dio ??
                  Dio(
                    BaseOptions(
                      connectTimeout: const Duration(seconds: 20),
                      receiveTimeout: const Duration(seconds: 60),
                    ),
                  ),
            ),
        _now = now ?? DateTime.now;

  /// 判断某个书源配置是否支持笔记回写。
  static bool supportsWriteback(BookSourceConfig config) {
    if (!config.isComplete) return false;
    return switch (config.type) {
      BookSourceType.silverbullet => SilverBulletConfig(
          baseUrl: config.url,
          token: config.token,
        ).isComplete,
      BookSourceType.github => config.token.trim().isNotEmpty,
      BookSourceType.opds || BookSourceType.rss => false,
    };
  }

  /// 读取用户上次使用的远端笔记目录前缀。
  static String loadPreferredDirectory(SharedPreferences? prefs) {
    final saved = prefs?.getString(defaultDirectoryKey)?.trim();
    if (saved == null || saved.isEmpty) return defaultDirectory;
    return saved.replaceAll(RegExp(r'^/+|/+$'), '');
  }

  static Future<void> savePreferredDirectory(
    SharedPreferences? prefs,
    String directory,
  ) async {
    if (prefs == null) return;
    final clean = directory.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    if (clean.isEmpty) {
      await prefs.remove(defaultDirectoryKey);
    } else {
      await prefs.setString(defaultDirectoryKey, clean);
    }
  }

  /// 生成默认的远端 Markdown 路径（如 `ReadingNotes/藏书塔与管理者的故事.md`）。
  static String defaultRemotePathForBook(
    Book book, {
    String directory = defaultDirectory,
  }) {
    final cleanDir = directory
        .trim()
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'^/+|/+$'), '');
    final safeTitle = sanitizeFileStem(book.title);
    final fileName = '$safeTitle.md';
    return cleanDir.isEmpty ? fileName : '$cleanDir/$fileName';
  }

  static String sanitizeFileStem(String raw) {
    var stem = raw
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n\t]+'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'^\.+|\.+$'), '');
    if (stem.isEmpty) stem = '未命名书籍';
    if (stem.length > 80) stem = stem.substring(0, 80).trim();
    return stem;
  }

  /// 生成带 YAML frontmatter 与按章节分组的结构化读书笔记 Markdown。
  static String buildBookNotesMarkdown({
    required Book book,
    required List<NoteExportRow> rows,
    bool includeBookmarks = false,
    DateTime? syncedAt,
  }) {
    final filtered = rows
        .where((row) => includeBookmarks || row.note.type != 'bookmark')
        .toList(growable: false);
    final timestamp = (syncedAt ?? DateTime.now()).toLocal();
    final isoTime = timestamp.toUtc().toIso8601String();
    final safeHeadingTitle = _singleLineText(book.title);
    final safeAuthor = _singleLineText(book.author);
    final buffer = StringBuffer();

    buffer
      ..writeln('---')
      ..writeln('title: "${_escapeYaml('$safeHeadingTitle - 读书笔记')}"')
      ..writeln('book: "${_escapeYaml(safeHeadingTitle)}"');
    if (safeAuthor.isNotEmpty) {
      buffer.writeln('author: "${_escapeYaml(safeAuthor)}"');
    }
    buffer
      ..writeln('syncedBy: yunchuang')
      ..writeln('syncedAt: "$isoTime"')
      ..writeln('noteCount: ${filtered.length}')
      ..writeln('---')
      ..writeln()
      ..writeln('# 《$safeHeadingTitle》读书笔记')
      ..writeln();

    final metaParts = <String>[
      if (safeAuthor.isNotEmpty) '作者：$safeAuthor',
      '共 ${filtered.length} 条记录',
      '同步于 ${_formatLocalDateTime(timestamp)}',
    ];
    buffer
      ..writeln('> ${metaParts.join(' · ')}')
      ..writeln();

    if (filtered.isEmpty) {
      buffer.writeln('_暂无可同步的笔记记录。_');
      return buffer.toString();
    }

    // 按章节分组，保持原有顺序。
    final grouped = <String, List<NoteExportRow>>{};
    for (final row in filtered) {
      final chapterKey = (row.chapterTitle?.trim().isNotEmpty ?? false)
          ? _singleLineText(row.chapterTitle!)
          : (row.note.pageNumber != null
              ? '第 ${row.note.pageNumber} 页'
              : '全书笔记');
      grouped.putIfAbsent(chapterKey, () => []).add(row);
    }

    for (final entry in grouped.entries) {
      buffer
        ..writeln('## ${entry.key}')
        ..writeln();
      for (final row in entry.value) {
        final note = row.note;
        final selected = (note.selectedText ?? '')
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n')
            .trim();
        final content = (note.content ?? '')
            .replaceAll('\r\n', '\n')
            .replaceAll('\r', '\n')
            .trim();
        final colorLabel = _colorLabel(note.color);

        if (selected.isNotEmpty) {
          for (final line in selected.split('\n')) {
            buffer.writeln('> $line');
          }
          buffer.writeln();
        }
        if (content.isNotEmpty) {
          buffer
            ..writeln(content)
            ..writeln();
        } else if (note.type == 'bookmark') {
          buffer
            ..writeln('🔖 书签位置')
            ..writeln();
        }

        final meta = <String>[
          noteTypeLabel(note.type),
          if (colorLabel != null) colorLabel,
          if (row.tags.isNotEmpty)
            row.tags.map((t) => '#${t.name}').join(' '),
          _formatLocalDateTime(note.createdAt.toLocal()),
        ];
        buffer
          ..writeln('<sub>${meta.join(' · ')}</sub>')
          ..writeln()
          ..writeln('---')
          ..writeln();
      }
    }

    return buffer.toString();
  }

  /// 将单本书的笔记回写到指定的 SilverBullet 或 GitHub 书源。
  Future<NoteWritebackResult> syncBookNotes({
    required BookSourceConfig source,
    required Book book,
    required List<NoteExportRow> rows,
    required String remotePath,
    bool includeBookmarks = false,
  }) async {
    if (!supportsWriteback(source)) {
      throw BookSourceException(
        source.type == BookSourceType.github
            ? 'GitHub 书源需要配置具备仓库写入权限的访问令牌（PAT）才能回写笔记'
            : source.type == BookSourceType.silverbullet
                ? 'SilverBullet 书源需要配置有效的站点地址与访问令牌才能回写笔记'
                : '书源「${source.displayName}」不支持回写笔记（仅支持 SilverBullet 与 GitHub）',
      );
    }
    var cleanPath = remotePath
        .trim()
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'^/+'), '');
    if (cleanPath.isEmpty) {
      cleanPath = defaultRemotePathForBook(book);
    }
    if (cleanPath.endsWith('/')) {
      throw const BookSourceException('远端路径必须包含文件名，不能以 / 结尾');
    }
    final rawSegments = cleanPath.split('/');
    if (rawSegments.any((seg) => seg.isEmpty || seg == '.' || seg == '..')) {
      throw const BookSourceException('远端路径不合法，请避免使用 .、.. 或空目录段');
    }
    if (!cleanPath.toLowerCase().endsWith('.md')) {
      cleanPath = '$cleanPath.md';
    }

    final filteredCount = rows
        .where((row) => includeBookmarks || row.note.type != 'bookmark')
        .length;
    final markdown = buildBookNotesMarkdown(
      book: book,
      rows: rows,
      includeBookmarks: includeBookmarks,
      syncedAt: _now(),
    );

    if (source.type == BookSourceType.silverbullet) {
      final sbConfig = SilverBulletConfig(
        baseUrl: source.url,
        token: source.token,
      );
      await _silverBullet.writeFile(sbConfig, cleanPath, markdown);
      return NoteWritebackResult(
        source: source,
        remotePath: cleanPath,
        noteCount: filteredCount,
        updatedExisting: false,
      );
    }

    final githubResult = await _writeToGitHub(
      source: source,
      book: book,
      remotePath: cleanPath,
      markdown: markdown,
    );
    return NoteWritebackResult(
      source: source,
      remotePath: githubResult.fullPath,
      noteCount: filteredCount,
      updatedExisting: githubResult.updatedExisting,
    );
  }

  Future<({String fullPath, bool updatedExisting})> _writeToGitHub({
    required BookSourceConfig source,
    required Book book,
    required String remotePath,
    required String markdown,
  }) async {
    final loc = GitHubBookSourceAdapter.parseRepoLocation(source);
    final token = source.token.trim();
    if (token.isEmpty) {
      throw const BookSourceException('GitHub 回写需要配置 Personal Access Token');
    }
    final headers = <String, String>{
      'Accept': 'application/vnd.github+json',
      'Authorization': 'Bearer $token',
      'User-Agent': 'Yunchuang-Reader',
      'X-GitHub-Api-Version': '2022-11-28',
    };

    try {
      var branch = loc.branch;
      if (branch == null || branch.isEmpty) {
        final repoRes = await _dio.get<dynamic>(
          'https://api.github.com/repos/${loc.owner}/${loc.repo}',
          options: Options(headers: headers),
        );
        final status = repoRes.statusCode ?? 0;
        if (status == 401 || status == 403) {
          throw const BookSourceException('GitHub 令牌无效或权限不足');
        }
        if (status != 200 || repoRes.data is! Map) {
          throw BookSourceException('无法读取 GitHub 仓库信息（HTTP $status）');
        }
        final resolvedBranch =
            ((repoRes.data as Map)['default_branch']?.toString() ?? '').trim();
        branch = resolvedBranch.isNotEmpty ? resolvedBranch : 'main';
      }

      final fullPath = (loc.rootPath != null &&
              loc.rootPath!.isNotEmpty &&
              !remotePath.startsWith('${loc.rootPath!}/'))
          ? '${loc.rootPath!}/$remotePath'
          : remotePath;
      final encodedPath =
          fullPath.split('/').map(Uri.encodeComponent).join('/');
      final contentsUrl =
          'https://api.github.com/repos/${loc.owner}/${loc.repo}/contents/$encodedPath';

      String? existingSha;
      final getRes = await _dio.get<dynamic>(
        contentsUrl,
        queryParameters: {'ref': branch},
        options: Options(headers: headers),
      );
      final getStatus = getRes.statusCode ?? 0;
      if (getStatus == 200) {
        if (getRes.data is List) {
          throw const BookSourceException('远端路径与已有目录同名，请更换文件名');
        }
        if (getRes.data is Map) {
          final sha = (getRes.data as Map)['sha']?.toString().trim();
          if (sha != null && sha.isNotEmpty) {
            existingSha = sha;
          }
        }
      } else if (getStatus != 404) {
        if (getStatus == 401 || getStatus == 403) {
          throw const BookSourceException('GitHub 令牌缺少读写仓库内容的权限');
        }
        throw BookSourceException('查询远端笔记文件失败（HTTP $getStatus）');
      }

      final payload = <String, dynamic>{
        'message': 'docs(notes): 同步《${_singleLineText(book.title)}》读书笔记（芸窗）',
        'content': base64Encode(utf8.encode(markdown)),
        'branch': branch,
        if (existingSha != null) 'sha': existingSha,
      };

      final putRes = await _dio.put<dynamic>(
        contentsUrl,
        data: payload,
        options: Options(headers: headers),
      );
      final putStatus = putRes.statusCode ?? 0;
      if (putStatus != 200 && putStatus != 201) {
        if (putStatus == 401 || putStatus == 403) {
          throw const BookSourceException(
            'GitHub 令牌无写入权限（请勾选 Contents: Read and write 或 repo 权限）',
          );
        }
        if (putStatus == 409) {
          throw const BookSourceException('远端文件同时被修改导致冲突，请稍后重试');
        }
        throw BookSourceException('写入 GitHub 失败（HTTP $putStatus）');
      }

      return (fullPath: fullPath, updatedExisting: existingSha != null);
    } on BookSourceException {
      rethrow;
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        throw const BookSourceException('连接 GitHub 超时，请稍后重试');
      }
      if (error.type == DioExceptionType.connectionError) {
        throw const BookSourceException('无法连接 GitHub，请检查网络环境');
      }
      final detail = status != null ? 'HTTP $status' : (error.message ?? '$error');
      throw BookSourceException('写入 GitHub 失败：$detail');
    }
  }

  static String _singleLineText(String value) =>
      value.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();

  static String _escapeYaml(String value) => value
      .replaceAll('\\', '\\\\')
      .replaceAll('"', '\\"')
      .replaceAll('\r', '\\r')
      .replaceAll('\n', '\\n')
      .replaceAll('\t', '\\t');

  static String? _colorLabel(String? color) => switch (color) {
        'yellow' => '黄色高亮',
        'green' => '绿色高亮',
        'blue' => '蓝色高亮',
        'pink' || 'red' => '粉色高亮',
        _ => null,
      };

  static String _formatLocalDateTime(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$y-$m-$d $hh:$mm';
  }
}
