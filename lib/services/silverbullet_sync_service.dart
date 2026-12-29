import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import '../database/app_database.dart';
import '../database/daos/book_dao.dart';
import '../parsers/txt_parser.dart';
import 'book_service.dart';
import 'silverbullet_service.dart';

/// 本地已同步单章的元信息快照，用于增量比对。
class SilverBulletSyncedChapter {
  final String path;
  final int lastModified;
  final int size;
  final String title;

  const SilverBulletSyncedChapter({
    required this.path,
    required this.lastModified,
    required this.size,
    required this.title,
  });

  bool matchesEntry(SilverBulletFileEntry entry) =>
      path == entry.name &&
      lastModified == entry.lastModified &&
      size == entry.size;

  Map<String, dynamic> toJson() => {
        'path': path,
        'lastModified': lastModified,
        'size': size,
        'title': title,
      };

  factory SilverBulletSyncedChapter.fromJson(Map<String, dynamic> json) {
    return SilverBulletSyncedChapter(
      path: (json['path'] ?? '').toString(),
      lastModified: (json['lastModified'] as num?)?.toInt() ?? 0,
      size: (json['size'] as num?)?.toInt() ?? 0,
      title: (json['title'] ?? '').toString(),
    );
  }
}

/// 一本远端书在本地的同步映射记录。
class SilverBulletBookSyncState {
  final String sourceKey;
  final String folderName;
  final int bookId;
  final DateTime lastSyncedAt;
  final List<SilverBulletSyncedChapter> chapters;

  const SilverBulletBookSyncState({
    required this.sourceKey,
    required this.folderName,
    required this.bookId,
    required this.lastSyncedAt,
    required this.chapters,
  });

  Map<String, dynamic> toJson() => {
        'sourceKey': sourceKey,
        'folderName': folderName,
        'bookId': bookId,
        'lastSyncedAt': lastSyncedAt.toUtc().toIso8601String(),
        'chapters': [for (final c in chapters) c.toJson()],
      };

  factory SilverBulletBookSyncState.fromJson(Map<String, dynamic> json) {
    final rawChapters = json['chapters'];
    final chapters = <SilverBulletSyncedChapter>[];
    if (rawChapters is List) {
      for (final item in rawChapters) {
        if (item is Map<String, dynamic>) {
          chapters.add(SilverBulletSyncedChapter.fromJson(item));
        } else if (item is Map) {
          chapters.add(
            SilverBulletSyncedChapter.fromJson(
              item.map((k, v) => MapEntry(k.toString(), v)),
            ),
          );
        }
      }
    }
    return SilverBulletBookSyncState(
      sourceKey: (json['sourceKey'] ?? '').toString(),
      folderName: (json['folderName'] ?? '').toString(),
      bookId: (json['bookId'] as num?)?.toInt() ?? 0,
      lastSyncedAt: DateTime.tryParse((json['lastSyncedAt'] ?? '').toString())
              ?.toLocal() ??
          DateTime.fromMillisecondsSinceEpoch(0),
      chapters: chapters,
    );
  }
}

/// 持久化 SilverBullet 书源的自动同步偏好与各书章节清单。
///
/// 所有键名均以 [SilverBulletConfig.keyPrefix] 开头，与站点地址、令牌一起在导出备份时整组排除。
class SilverBulletSyncStateStore {
  static const bookStatesKey = '${SilverBulletConfig.keyPrefix}BookStates';
  static const autoSyncKey = '${SilverBulletConfig.keyPrefix}AutoSync';
  static const autoImportNewKey =
      '${SilverBulletConfig.keyPrefix}AutoImportNew';
  static const lastSyncAtKey = '${SilverBulletConfig.keyPrefix}LastSyncAt';
  static const lastSyncSummaryKey =
      '${SilverBulletConfig.keyPrefix}LastSyncSummary';

  final SharedPreferences _preferences;

  SilverBulletSyncStateStore(this._preferences);

  bool get autoSyncEnabled => _preferences.getBool(autoSyncKey) ?? true;

  bool get autoImportNewEnabled =>
      _preferences.getBool(autoImportNewKey) ?? true;

  DateTime? get lastSyncAt {
    final raw = _preferences.getString(lastSyncAtKey);
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toLocal();
  }

  String? get lastSyncSummary => _preferences.getString(lastSyncSummaryKey);

  Future<void> setAutoSyncEnabled(bool value) =>
      _preferences.setBool(autoSyncKey, value);

  Future<void> setAutoImportNewEnabled(bool value) =>
      _preferences.setBool(autoImportNewKey, value);

  Future<void> recordSyncOutcome({
    required DateTime at,
    required String summary,
  }) async {
    await Future.wait([
      _preferences.setString(lastSyncAtKey, at.toUtc().toIso8601String()),
      _preferences.setString(lastSyncSummaryKey, summary),
    ]);
  }

  Map<String, SilverBulletBookSyncState> loadAllBookStates() {
    final raw = _preferences.getString(bookStatesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <String, SilverBulletBookSyncState>{};
      for (final entry in decoded.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        SilverBulletBookSyncState? parsed;
        if (value is Map<String, dynamic>) {
          parsed = SilverBulletBookSyncState.fromJson(value);
        } else if (value is Map) {
          parsed = SilverBulletBookSyncState.fromJson(
            value.map((k, v) => MapEntry(k.toString(), v)),
          );
        }
        if (parsed != null &&
            parsed.sourceKey.isNotEmpty &&
            parsed.bookId > 0) {
          result[key] = parsed;
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  SilverBulletBookSyncState? stateFor(String sourceKey) =>
      loadAllBookStates()[sourceKey];

  Future<void> saveBookState(SilverBulletBookSyncState state) async {
    final all = loadAllBookStates();
    all[state.sourceKey] = state;
    await _preferences.setString(
      bookStatesKey,
      jsonEncode({
        for (final entry in all.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  Future<void> clearAll() async {
    await Future.wait([
      _preferences.remove(bookStatesKey),
      _preferences.remove(lastSyncAtKey),
      _preferences.remove(lastSyncSummaryKey),
    ]);
  }
}

enum SilverBulletBookStatus {
  notImported,
  upToDate,
  hasUpdates,
  locallyDeleted,
}

/// 远端书目在本地的同步概览，供设置页展示状态与单本拉取。
class SilverBulletBookOverview {
  final SilverBulletRemoteBook remoteBook;
  final SilverBulletBookStatus status;
  final int? localBookId;
  final int localChapterCount;
  final int addedChapters;
  final int modifiedChapters;
  final int removedChapters;
  final DateTime? lastSyncedAt;

  const SilverBulletBookOverview({
    required this.remoteBook,
    required this.status,
    this.localBookId,
    this.localChapterCount = 0,
    this.addedChapters = 0,
    this.modifiedChapters = 0,
    this.removedChapters = 0,
    this.lastSyncedAt,
  });

  String get statusLabel {
    switch (status) {
      case SilverBulletBookStatus.notImported:
        return '未导入';
      case SilverBulletBookStatus.upToDate:
        return '已同步 · 最新';
      case SilverBulletBookStatus.locallyDeleted:
        return '本地已移除（可重新拉取）';
      case SilverBulletBookStatus.hasUpdates:
        final parts = <String>[];
        if (addedChapters > 0) parts.add('新增 $addedChapters 章');
        if (modifiedChapters > 0) parts.add('更新 $modifiedChapters 章');
        if (removedChapters > 0) parts.add('移除 $removedChapters 章');
        if (parts.isEmpty) return '有更新（章节顺序变化）';
        return '有更新（${parts.join('，')}）';
    }
  }
}

class SilverBulletSyncProgress {
  final int completedBooks;
  final int totalBooks;
  final String currentBookTitle;
  final int completedChapters;
  final int totalChapters;

  const SilverBulletSyncProgress({
    required this.completedBooks,
    required this.totalBooks,
    required this.currentBookTitle,
    required this.completedChapters,
    required this.totalChapters,
  });
}

enum SilverBulletBookSyncOutcome {
  imported,
  updated,
  unchanged,
  skippedDeleted,
  skippedReading,
}

class SilverBulletBookSyncReport {
  final SilverBulletBookSyncOutcome outcome;
  final Book? book;
  final int totalChapters;
  final int downloadedChapters;

  const SilverBulletBookSyncReport({
    required this.outcome,
    this.book,
    required this.totalChapters,
    required this.downloadedChapters,
  });
}

class SilverBulletSyncResult {
  final int remoteBookCount;
  final int importedCount;
  final int updatedCount;
  final int unchangedCount;
  final int skippedDeletedCount;
  final int skippedReadingCount;
  final int downloadedChapters;
  final List<String> failedBooks;

  const SilverBulletSyncResult({
    this.remoteBookCount = 0,
    this.importedCount = 0,
    this.updatedCount = 0,
    this.unchangedCount = 0,
    this.skippedDeletedCount = 0,
    this.skippedReadingCount = 0,
    this.downloadedChapters = 0,
    this.failedBooks = const [],
  });

  bool get hasLocalChanges => importedCount > 0 || updatedCount > 0;

  String get summary {
    if (remoteBookCount == 0 &&
        importedCount == 0 &&
        updatedCount == 0 &&
        unchangedCount == 0 &&
        skippedDeletedCount == 0 &&
        failedBooks.isEmpty) {
      return '站点上暂未找到可同步的小说目录';
    }
    if (importedCount == 0 && updatedCount == 0 && failedBooks.isEmpty) {
      return skippedReadingCount > 0
          ? '正在阅读的书籍将在退出后更新'
          : '已是最新，无需更新';
    }
    final parts = <String>[];
    if (importedCount > 0) parts.add('新增 $importedCount 本');
    if (updatedCount > 0) parts.add('更新 $updatedCount 本');
    if (downloadedChapters > 0) parts.add('拉取 $downloadedChapters 章');
    if (failedBooks.isNotEmpty) parts.add('${failedBooks.length} 本失败');
    return '同步完成：${parts.join('，')}';
  }
}

/// 将 SilverBullet 小说站点同步到本地书库。
///
/// 核心原则：
/// 1. 串行互斥：通过内部异步锁避免启动自动同步与手动点击并发冲突导致重复建书或状态覆盖；
/// 2. 增量拉取：基于 `GET /.fs` 返回的 `lastModified` 与 `size`，只下载新增或改动的章；
///    未变化的章在标题一致时直接复用本地数据库已有正文；
/// 3. 保护阅读数据：复用 [BookService.upsertStructuredTextBook]，章节更新时自动迁移
///    阅读进度、书签、划线、笔记与生词；后台自动同步会跳过当前正在阅读页打开的书；
/// 4. 尊重本地删除：自动同步时若发现某本书曾导入过但已在本地书架被删除，不再强行拉回；
///    手动点「拉取」或「立即同步」仍可重新导入。
class SilverBulletSyncService {
  static const _downloadConcurrency = 4;

  final SilverBulletService _service;
  final BookService _bookService;
  final BookDao _bookDao;
  final SilverBulletSyncStateStore _store;
  final int? Function()? _activeBookIdProvider;
  final DateTime Function() _now;

  Future<void> _serialTail = Future<void>.value();

  SilverBulletSyncService({
    required SilverBulletService service,
    required BookService bookService,
    required BookDao bookDao,
    required SilverBulletSyncStateStore store,
    int? Function()? activeBookIdProvider,
    DateTime Function()? now,
  })  : _service = service,
        _bookService = bookService,
        _bookDao = bookDao,
        _store = store,
        _activeBookIdProvider = activeBookIdProvider,
        _now = now ?? DateTime.now;

  static String buildSourceKey(SilverBulletConfig config, String folderName) =>
      '${config.normalizedBaseUrl}|$folderName';

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final prev = _serialTail;
    final completer = Completer<void>();
    _serialTail = completer.future;
    return prev.then((_) => action()).whenComplete(() {
      if (!completer.isCompleted) completer.complete();
    });
  }

  /// 查看远端书目清单及其与本地的差异状态，不下载章节正文。
  Future<List<SilverBulletBookOverview>> inspectRemoteBooks(
    SilverBulletConfig config,
  ) async {
    final remoteBooks = await _service.listRemoteBooks(config);
    return _buildOverviews(config, remoteBooks);
  }

  Future<List<SilverBulletBookOverview>> _buildOverviews(
    SilverBulletConfig config,
    List<SilverBulletRemoteBook> remoteBooks,
  ) async {
    final allStates = _store.loadAllBookStates();
    final overviews = <SilverBulletBookOverview>[];

    for (final remoteBook in remoteBooks) {
      final key = buildSourceKey(config, remoteBook.folderName);
      final state = allStates[key];
      if (state == null) {
        overviews.add(
          SilverBulletBookOverview(
            remoteBook: remoteBook,
            status: SilverBulletBookStatus.notImported,
          ),
        );
        continue;
      }

      final localBook = await _bookDao.getBookById(state.bookId);
      if (localBook == null) {
        overviews.add(
          SilverBulletBookOverview(
            remoteBook: remoteBook,
            status: SilverBulletBookStatus.locallyDeleted,
            lastSyncedAt: state.lastSyncedAt,
          ),
        );
        continue;
      }

      final localSummaries =
          await _bookDao.getChapterSummariesForBook(localBook.id);
      final diff = _diffChapters(state.chapters, remoteBook.chapters);
      final isExactMatch = !diff.hasChanges &&
          _summariesMatchMetadata(localSummaries, state.chapters);

      overviews.add(
        SilverBulletBookOverview(
          remoteBook: remoteBook,
          status: isExactMatch
              ? SilverBulletBookStatus.upToDate
              : SilverBulletBookStatus.hasUpdates,
          localBookId: localBook.id,
          localChapterCount: localSummaries.length,
          addedChapters: diff.added,
          modifiedChapters: diff.modified,
          removedChapters: diff.removed,
          lastSyncedAt: state.lastSyncedAt,
        ),
      );
    }
    return overviews;
  }

  /// 重新获取最新目录清单后同步指定文件夹对应的单本书，避免使用页面上的过期快照。
  Future<SilverBulletBookSyncReport> syncBookByFolder(
    SilverBulletConfig config,
    String folderName, {
    bool allowReimportDeleted = true,
    void Function(int completedChapters, int totalChapters)? onChapterProgress,
  }) {
    return _runSerialized(() async {
      final remoteBooks = await _service.listRemoteBooks(config);
      SilverBulletRemoteBook? target;
      for (final book in remoteBooks) {
        if (book.folderName == folderName) {
          target = book;
          break;
        }
      }
      if (target == null) {
        throw SilverBulletException('站点上已找不到《$folderName》目录');
      }
      return _syncBookLocked(
        config,
        target,
        allowReimportDeleted: allowReimportDeleted,
        skipIfActivelyReading: false,
        onChapterProgress: onChapterProgress,
      );
    });
  }

  /// 同步单本书籍（新增或增量更新）。
  Future<SilverBulletBookSyncReport> syncBook(
    SilverBulletConfig config,
    SilverBulletRemoteBook remoteBook, {
    bool allowReimportDeleted = true,
    void Function(int completedChapters, int totalChapters)? onChapterProgress,
  }) {
    return _runSerialized(
      () => _syncBookLocked(
        config,
        remoteBook,
        allowReimportDeleted: allowReimportDeleted,
        skipIfActivelyReading: false,
        onChapterProgress: onChapterProgress,
      ),
    );
  }

  Future<SilverBulletBookSyncReport> _syncBookLocked(
    SilverBulletConfig config,
    SilverBulletRemoteBook remoteBook, {
    required bool allowReimportDeleted,
    required bool skipIfActivelyReading,
    void Function(int completedChapters, int totalChapters)? onChapterProgress,
  }) async {
    if (remoteBook.chapters.isEmpty) {
      return const SilverBulletBookSyncReport(
        outcome: SilverBulletBookSyncOutcome.unchanged,
        totalChapters: 0,
        downloadedChapters: 0,
      );
    }

    final key = buildSourceKey(config, remoteBook.folderName);
    final previousState = _store.stateFor(key);
    final existingBook = previousState == null
        ? null
        : await _bookDao.getBookById(previousState.bookId);

    if (previousState != null && existingBook == null && !allowReimportDeleted) {
      return SilverBulletBookSyncReport(
        outcome: SilverBulletBookSyncOutcome.skippedDeleted,
        totalChapters: remoteBook.chapters.length,
        downloadedChapters: 0,
      );
    }

    if (skipIfActivelyReading &&
        existingBook != null &&
        _activeBookIdProvider?.call() == existingBook.id) {
      return SilverBulletBookSyncReport(
        outcome: SilverBulletBookSyncOutcome.skippedReading,
        book: existingBook,
        totalChapters: remoteBook.chapters.length,
        downloadedChapters: 0,
      );
    }

    final existingSummaries = existingBook == null
        ? const <Chapter>[]
        : await _bookDao.getChapterSummariesForBook(existingBook.id);

    final localMatchesState = existingBook != null &&
        previousState != null &&
        _summariesMatchMetadata(existingSummaries, previousState.chapters);

    if (localMatchesState &&
        !_diffChapters(previousState.chapters, remoteBook.chapters).hasChanges) {
      return SilverBulletBookSyncReport(
        outcome: SilverBulletBookSyncOutcome.unchanged,
        book: existingBook,
        totalChapters: remoteBook.chapters.length,
        downloadedChapters: 0,
      );
    }

    // 若旧章节清单与数据库章节数及标题一一对应，建立 path -> (旧元数据, 旧 chapterId)
    // 索引，未变动的章节直接从本地库读取正文，跳过网络下载。
    final reusableByPath =
        <String, ({SilverBulletSyncedChapter meta, int id})>{};
    if (localMatchesState) {
      for (var i = 0; i < previousState.chapters.length; i++) {
        final meta = previousState.chapters[i];
        reusableByPath[meta.path] = (meta: meta, id: existingSummaries[i].id);
      }
    }

    final total = remoteBook.chapters.length;
    final parsedChapters = List<ParsedChapter?>.filled(total, null);
    final toDownload = <int>[];

    for (var i = 0; i < total; i++) {
      final entry = remoteBook.chapters[i];
      final cached = reusableByPath[entry.name];
      if (cached != null && cached.meta.matchesEntry(entry)) {
        final content = await _bookDao.getChapterContent(cached.id);
        if (content != null) {
          parsedChapters[i] = ParsedChapter(
            title: cached.meta.title,
            content: content,
            sortOrder: i,
          );
          continue;
        }
      }
      toDownload.add(i);
    }

    var completed = total - toDownload.length;
    onChapterProgress?.call(completed, total);

    // 限制并发数批量拉取有变化/新增的章节。
    for (var offset = 0;
        offset < toDownload.length;
        offset += _downloadConcurrency) {
      final batchEnd =
          math.min(offset + _downloadConcurrency, toDownload.length);
      final batchIndexes = toDownload.sublist(offset, batchEnd);
      final downloaded = await Future.wait(
        batchIndexes.map((chapterIndex) async {
          final entry = remoteBook.chapters[chapterIndex];
          final raw = await _service.readFile(config, entry.name);
          return (
            index: chapterIndex,
            chapter: parseSilverBulletMarkdownChapter(
              raw,
              remotePath: entry.name,
              sortOrder: chapterIndex,
            ),
          );
        }),
      );
      for (final item in downloaded) {
        parsedChapters[item.index] = item.chapter;
        completed++;
      }
      onChapterProgress?.call(completed, total);
    }

    // 写库前再次确认在下载期间用户没有打开这本书（后台自动同步场景）。
    if (skipIfActivelyReading &&
        existingBook != null &&
        _activeBookIdProvider?.call() == existingBook.id) {
      return SilverBulletBookSyncReport(
        outcome: SilverBulletBookSyncOutcome.skippedReading,
        book: existingBook,
        totalChapters: total,
        downloadedChapters: toDownload.length,
      );
    }

    final finalChapters = [
      for (var i = 0; i < total; i++) parsedChapters[i]!,
    ];

    final Book savedBook;
    try {
      savedBook = await _bookService.upsertStructuredTextBook(
        existingBookId: existingBook?.id,
        title: remoteBook.title,
        chapters: finalChapters,
      );
    } on BookDeletedDuringUpdateException {
      return SilverBulletBookSyncReport(
        outcome: SilverBulletBookSyncOutcome.skippedDeleted,
        totalChapters: total,
        downloadedChapters: toDownload.length,
      );
    }

    final syncedAt = _now();
    await _store.saveBookState(
      SilverBulletBookSyncState(
        sourceKey: key,
        folderName: remoteBook.folderName,
        bookId: savedBook.id,
        lastSyncedAt: syncedAt,
        chapters: [
          for (var i = 0; i < total; i++)
            SilverBulletSyncedChapter(
              path: remoteBook.chapters[i].name,
              lastModified: remoteBook.chapters[i].lastModified,
              size: remoteBook.chapters[i].size,
              title: finalChapters[i].title,
            ),
        ],
      ),
    );

    return SilverBulletBookSyncReport(
      outcome: existingBook == null
          ? SilverBulletBookSyncOutcome.imported
          : SilverBulletBookSyncOutcome.updated,
      book: savedBook,
      totalChapters: total,
      downloadedChapters: toDownload.length,
    );
  }

  /// 同步站点上的全部书籍。
  ///
  /// [autoMode] 为 true 时：
  /// - 已关联的本地书自动检查并增量更新（跳过当前正在阅读页打开的书）；
  /// - 从未导入过的新书仅在 [SilverBulletSyncStateStore.autoImportNewEnabled] 开启时导入；
  /// - 曾导入过但被用户在书架删除的书自动跳过，避免「删了又回来」。
  Future<SilverBulletSyncResult> syncAll(
    SilverBulletConfig config, {
    bool autoMode = false,
    void Function(SilverBulletSyncProgress progress)? onProgress,
  }) {
    return _runSerialized(() async {
      final remoteBooks = await _service.listRemoteBooks(config);
      final allStates = _store.loadAllBookStates();
      final autoImportNew = _store.autoImportNewEnabled;

      var imported = 0;
      var updated = 0;
      var unchanged = 0;
      var skippedDeleted = 0;
      var skippedReading = 0;
      var downloadedChapters = 0;
      final failedBooks = <String>[];

      for (var index = 0; index < remoteBooks.length; index++) {
        final remoteBook = remoteBooks[index];
        final key = buildSourceKey(config, remoteBook.folderName);
        final previousState = allStates[key];

        if (autoMode && previousState == null && !autoImportNew) {
          continue;
        }

        onProgress?.call(
          SilverBulletSyncProgress(
            completedBooks: index,
            totalBooks: remoteBooks.length,
            currentBookTitle: remoteBook.title,
            completedChapters: 0,
            totalChapters: remoteBook.chapters.length,
          ),
        );

        try {
          final report = await _syncBookLocked(
            config,
            remoteBook,
            allowReimportDeleted: !autoMode,
            skipIfActivelyReading: autoMode,
            onChapterProgress: (done, total) {
              onProgress?.call(
                SilverBulletSyncProgress(
                  completedBooks: index,
                  totalBooks: remoteBooks.length,
                  currentBookTitle: remoteBook.title,
                  completedChapters: done,
                  totalChapters: total,
                ),
              );
            },
          );

          downloadedChapters += report.downloadedChapters;
          switch (report.outcome) {
            case SilverBulletBookSyncOutcome.imported:
              imported++;
              break;
            case SilverBulletBookSyncOutcome.updated:
              updated++;
              break;
            case SilverBulletBookSyncOutcome.unchanged:
              unchanged++;
              break;
            case SilverBulletBookSyncOutcome.skippedDeleted:
              skippedDeleted++;
              break;
            case SilverBulletBookSyncOutcome.skippedReading:
              skippedReading++;
              break;
          }
        } on SilverBulletException catch (error) {
          if (error.isFatalForBatch) rethrow;
          failedBooks.add(remoteBook.title);
        } catch (_) {
          failedBooks.add(remoteBook.title);
        }
      }

      final result = SilverBulletSyncResult(
        remoteBookCount: remoteBooks.length,
        importedCount: imported,
        updatedCount: updated,
        unchangedCount: unchanged,
        skippedDeletedCount: skippedDeleted,
        skippedReadingCount: skippedReading,
        downloadedChapters: downloadedChapters,
        failedBooks: List.unmodifiable(failedBooks),
      );
      await _store.recordSyncOutcome(at: _now(), summary: result.summary);
      return result;
    });
  }

  bool _summariesMatchMetadata(
    List<Chapter> summaries,
    List<SilverBulletSyncedChapter> metadata,
  ) {
    if (summaries.length != metadata.length) return false;
    for (var i = 0; i < summaries.length; i++) {
      if (summaries[i].title != metadata[i].title) return false;
    }
    return true;
  }

  _ChapterDiff _diffChapters(
    List<SilverBulletSyncedChapter> previous,
    List<SilverBulletFileEntry> remote,
  ) {
    final prevByPath = {for (final c in previous) c.path: c};
    final remotePaths = <String>{};
    var added = 0;
    var modified = 0;

    for (final entry in remote) {
      remotePaths.add(entry.name);
      final old = prevByPath[entry.name];
      if (old == null) {
        added++;
      } else if (!old.matchesEntry(entry)) {
        modified++;
      }
    }

    var removed = 0;
    for (final old in previous) {
      if (!remotePaths.contains(old.path)) removed++;
    }

    var orderChanged = false;
    if (added == 0 && modified == 0 && removed == 0) {
      if (previous.length != remote.length) {
        orderChanged = true;
      } else {
        for (var i = 0; i < remote.length; i++) {
          if (previous[i].path != remote[i].name) {
            orderChanged = true;
            break;
          }
        }
      }
    }

    return _ChapterDiff(
      added: added,
      modified: modified,
      removed: removed,
      orderChanged: orderChanged,
    );
  }
}

class _ChapterDiff {
  final int added;
  final int modified;
  final int removed;
  final bool orderChanged;

  const _ChapterDiff({
    required this.added,
    required this.modified,
    required this.removed,
    required this.orderChanged,
  });

  bool get hasChanges =>
      added > 0 || modified > 0 || removed > 0 || orderChanged;
}

/// 启动时静默检查并拉取 SilverBullet 站点更新。
///
/// 与 [AutoReadingStateSyncService] 同口径：失败不抛异常，不阻断阅读。
class AutoSilverBulletSyncService {
  final SilverBulletSyncStateStore _store;
  final SilverBulletSyncService _syncService;
  Future<SilverBulletSyncResult?>? _inFlight;

  AutoSilverBulletSyncService({
    required SilverBulletSyncStateStore store,
    required SilverBulletSyncService syncService,
  })  : _store = store,
        _syncService = syncService;

  bool get enabled => _store.autoSyncEnabled;
  bool get autoImportNewEnabled => _store.autoImportNewEnabled;
  DateTime? get lastSyncAt => _store.lastSyncAt;
  String? get lastSyncSummary => _store.lastSyncSummary;

  Future<void> setEnabled(bool value) => _store.setAutoSyncEnabled(value);

  Future<void> setAutoImportNewEnabled(bool value) =>
      _store.setAutoImportNewEnabled(value);

  Future<SilverBulletSyncResult?> syncIfEnabled(
    SilverBulletConfig config,
  ) {
    if (!enabled || !config.isComplete) return Future.value(null);
    final running = _inFlight;
    if (running != null) return running;
    final future = _run(config);
    _inFlight = future;
    future.whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    return future;
  }

  Future<SilverBulletSyncResult?> _run(SilverBulletConfig config) async {
    try {
      return await _syncService.syncAll(config, autoMode: true);
    } catch (_) {
      return null;
    }
  }
}
