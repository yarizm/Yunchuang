import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:shared_preferences/shared_preferences.dart';

import '../database/app_database.dart';
import '../database/daos/book_dao.dart';
import '../models/book_source.dart';
import '../parsers/txt_parser.dart';
import 'book_service.dart';
import 'book_source_adapters.dart';
import 'silverbullet_service.dart';
import 'silverbullet_sync_service.dart';

/// 多书源持久化存储（配置、已同步书目映射、新章角标、全局同步偏好）。
///
/// 所有键名均以 `bookSource`（[BookSourceConfig.keyPrefix]）开头，导出备份时整组排除。
/// 首次读取时自动兼容迁移 v1.2.0 单站点 SilverBullet 配置与书目映射。
class BookSourceStore {
  static const configsKey = BookSourceConfig.configsKey;
  static const bookStatesKey = '${BookSourceConfig.keyPrefix}BookStates';
  static const unreadBadgesKey = '${BookSourceConfig.keyPrefix}UnreadBadges';
  static const autoSyncKey = '${BookSourceConfig.keyPrefix}AutoSync';
  static const autoImportNewKey = '${BookSourceConfig.keyPrefix}AutoImportNew';
  static const lastSyncAtKey = '${BookSourceConfig.keyPrefix}LastSyncAt';
  static const lastSyncSummaryKey =
      '${BookSourceConfig.keyPrefix}LastSyncSummary';
  static const migratedV120Key = '${BookSourceConfig.keyPrefix}MigratedV120';

  final SharedPreferences _preferences;

  BookSourceStore(this._preferences);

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

  /// 确保 v1.2.0 的单站点 SilverBullet 配置与同步记录无缝迁入多书源列表（仅迁一次）。
  void ensureLegacyMigrated() {
    if (_preferences.getBool(migratedV120Key) == true) return;

    final existingConfigs = _decodeConfigs(_preferences.getString(configsKey));
    final legacyConfig = SilverBulletConfig(
      baseUrl:
          _preferences.getString('${SilverBulletConfig.keyPrefix}BaseUrl') ??
              '',
      token:
          _preferences.getString('${SilverBulletConfig.keyPrefix}Token') ?? '',
    );
    if (existingConfigs.isEmpty && legacyConfig.isComplete) {
      final legacyStateStore = SilverBulletSyncStateStore(_preferences);
      final migrated = BookSourceConfig(
        id: BookSourceConfig.legacySilverBulletId,
        type: BookSourceType.silverbullet,
        name: _deriveSiteLabel(legacyConfig.baseUrl),
        url: legacyConfig.baseUrl,
        token: legacyConfig.token,
        autoSync: legacyStateStore.autoSyncEnabled,
        autoImportNew: legacyStateStore.autoImportNewEnabled,
      );
      unawaited(saveConfigs([migrated]));

      final legacyStates = legacyStateStore.loadAllBookStates();
      if (legacyStates.isNotEmpty) {
        final mapped = <String, BookSourceBookState>{};
        for (final entry in legacyStates.entries) {
          final s = entry.value;
          mapped[entry.key] = BookSourceBookState(
            sourceId: BookSourceConfig.legacySilverBulletId,
            sourceKey: s.sourceKey,
            title: s.folderName,
            bookId: s.bookId,
            lastSyncedAt: s.lastSyncedAt,
            chapters: [
              for (final ch in s.chapters)
                BookSourceSyncedChapter(
                  path: ch.path,
                  versionToken: '${ch.lastModified}:${ch.size}',
                  title: ch.title,
                ),
            ],
          );
        }
        unawaited(_saveAllBookStates(mapped));
      }
      unawaited(setAutoSyncEnabled(legacyStateStore.autoSyncEnabled));
      unawaited(setAutoImportNewEnabled(legacyStateStore.autoImportNewEnabled));
    }
    unawaited(_preferences.setBool(migratedV120Key, true));
  }

  List<BookSourceConfig> loadConfigs() {
    ensureLegacyMigrated();
    return _decodeConfigs(_preferences.getString(configsKey));
  }

  Future<void> saveConfigs(List<BookSourceConfig> configs) async {
    await _preferences.setString(
      configsKey,
      jsonEncode([for (final c in configs) c.toJson()]),
    );
  }

  Map<String, BookSourceBookState> loadAllBookStates() {
    ensureLegacyMigrated();
    final raw = _preferences.getString(bookStatesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <String, BookSourceBookState>{};
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is! Map) continue;
        final parsed = BookSourceBookState.fromJson(
          value.map((k, v) => MapEntry(k.toString(), v)),
        );
        if (parsed.sourceKey.isNotEmpty && parsed.bookId > 0) {
          result[entry.key.toString()] = parsed;
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> saveBookState(
    BookSourceBookState state, {
    String? replaceKey,
  }) async {
    final all = loadAllBookStates();
    if (replaceKey != null &&
        replaceKey.isNotEmpty &&
        replaceKey != state.sourceKey) {
      all.remove(replaceKey);
    }
    all[state.sourceKey] = state;
    await _saveAllBookStates(all);
  }

  Future<void> removeStatesForSource(String sourceId) async {
    final all = loadAllBookStates();
    all.removeWhere((_, s) => s.sourceId == sourceId);
    await _saveAllBookStates(all);
  }

  Future<void> _saveAllBookStates(Map<String, BookSourceBookState> all) async {
    await _preferences.setString(
      bookStatesKey,
      jsonEncode({
        for (final entry in all.entries) entry.key: entry.value.toJson(),
      }),
    );
  }

  /// 返回 `bookId -> 脱敏逻辑同步键`，供 WebDAV 轻量同步在连载更新后保持跨端匹配。
  Map<int, String> buildLogicalSyncKeyMap() {
    final states = loadAllBookStates();
    final map = <int, String>{};
    for (final state in states.values) {
      if (state.bookId > 0 && state.sourceKey.isNotEmpty) {
        map[state.bookId] = RemoteBookItem.logicalSyncKeyFor(state.sourceKey);
      }
    }
    return map;
  }

  /// 查找本地 [bookId] 对应的在线书源同步记录。
  BookSourceBookState? findStateForBookId(int bookId) {
    if (bookId <= 0) return null;
    final states = loadAllBookStates();
    for (final state in states.values) {
      if (state.bookId == bookId) return state;
    }
    return null;
  }

  /// 查找本地 [bookId] 所属的在线书源配置（仅当配置仍存在且完整时返回）。
  BookSourceConfig? findConfigForBookId(int bookId) {
    final state = findStateForBookId(bookId);
    if (state == null) return null;
    for (final config in loadConfigs()) {
      if (config.id == state.sourceId && config.isComplete) {
        return config;
      }
    }
    return null;
  }

  /// 返回当前所有已绑定在线书源的本地 bookId 集合。
  Set<int> boundBookIds() {
    final validSourceIds = {
      for (final c in loadConfigs())
        if (c.isComplete) c.id,
    };
    return {
      for (final s in loadAllBookStates().values)
        if (s.bookId > 0 && validSourceIds.contains(s.sourceId)) s.bookId,
    };
  }

  /// 读取各书未查看的新增章节数角标（`bookId -> +N`）。
  Map<int, int> loadUnreadBadges() {
    final raw = _preferences.getString(unreadBadgesKey);
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return {};
      final result = <int, int>{};
      for (final entry in decoded.entries) {
        final bookId = int.tryParse(entry.key.toString());
        final count = (entry.value as num?)?.toInt() ?? 0;
        if (bookId != null && bookId > 0 && count > 0) {
          result[bookId] = count;
        }
      }
      return result;
    } catch (_) {
      return {};
    }
  }

  Future<void> addUnreadChapters(int bookId, int delta) async {
    if (bookId <= 0 || delta <= 0) return;
    final map = loadUnreadBadges();
    map[bookId] = (map[bookId] ?? 0) + delta;
    await _saveUnreadBadges(map);
  }

  Future<void> clearUnreadBadge(int bookId) async {
    final map = loadUnreadBadges();
    if (!map.containsKey(bookId)) return;
    map.remove(bookId);
    await _saveUnreadBadges(map);
  }

  Future<void> _saveUnreadBadges(Map<int, int> map) async {
    if (map.isEmpty) {
      await _preferences.remove(unreadBadgesKey);
      return;
    }
    await _preferences.setString(
      unreadBadgesKey,
      jsonEncode({
        for (final entry in map.entries) '${entry.key}': entry.value,
      }),
    );
  }

  static List<BookSourceConfig> _decodeConfigs(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final result = <BookSourceConfig>[];
      for (final item in decoded) {
        if (item is Map) {
          final parsed = BookSourceConfig.fromJson(
            item.map((k, v) => MapEntry(k.toString(), v)),
          );
          if (parsed.id.isNotEmpty) {
            result.add(parsed);
          }
        }
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  static String _deriveSiteLabel(String rawUrl) {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return 'SilverBullet 书源';
  }
}

class BookSourceSyncBookOutcome {
  final String title;
  final int bookId;
  final bool created;
  final bool updated;
  final int addedChapters;
  final int modifiedChapters;
  final int removedChapters;
  final int totalChapters;

  const BookSourceSyncBookOutcome({
    required this.title,
    required this.bookId,
    required this.created,
    required this.updated,
    this.addedChapters = 0,
    this.modifiedChapters = 0,
    this.removedChapters = 0,
    this.totalChapters = 0,
  });
}

class BookSourceSyncResult {
  final int scannedSources;
  final int scannedBooks;
  final int importedBooks;
  final int updatedBooks;
  final int unchangedBooks;
  final int skippedDeletedBooks;
  final int skippedActiveBooks;
  final int addedChapters;
  final int modifiedChapters;
  final int removedChapters;
  final List<String> errors;
  final List<BookSourceSyncBookOutcome> outcomes;

  const BookSourceSyncResult({
    this.scannedSources = 0,
    this.scannedBooks = 0,
    this.importedBooks = 0,
    this.updatedBooks = 0,
    this.unchangedBooks = 0,
    this.skippedDeletedBooks = 0,
    this.skippedActiveBooks = 0,
    this.addedChapters = 0,
    this.modifiedChapters = 0,
    this.removedChapters = 0,
    this.errors = const [],
    this.outcomes = const [],
  });

  bool get hasLocalChanges => importedBooks > 0 || updatedBooks > 0;

  String get summary {
    if (scannedSources == 0) return '暂无已启用的在线书源';
    if (scannedBooks == 0 && errors.isEmpty) {
      return '同步完成：远端暂无可拉取书目';
    }
    final parts = <String>[
      if (importedBooks > 0) '新增 $importedBooks 本书',
      if (updatedBooks > 0) '更新 $updatedBooks 本书',
      if (addedChapters > 0) '+$addedChapters 新章',
      if (modifiedChapters > 0) '修订 $modifiedChapters 章',
      if (skippedActiveBooks > 0) '$skippedActiveBooks 本正在阅读已避让',
      if (errors.isNotEmpty) '${errors.length} 项失败',
    ];
    if (parts.isEmpty) {
      return '同步完成：全部 $scannedBooks 本书已是最新';
    }
    return '同步完成：${parts.join('，')}';
  }
}

/// 统一的多书源同步协调器。
///
/// - 串行互斥锁防止启动自动同步与手动点击并发产生重复书目。
/// - 按版本指纹（SilverBullet `lastModified:size` / GitHub `sha` / RSS `guid+hash`）
///   增量复用本地已存章节，只下载变更章节。
/// - 正在阅读页打开的书籍自动避让，本地删除过的书不会在自动同步时被强行拉回。
class BookSourceSyncService {
  final Map<BookSourceType, BookSourceAdapter> _adapters;
  final BookDao _bookDao;
  final BookService _bookService;
  final BookSourceStore _store;
  final DateTime Function() _now;
  final bool Function(int bookId)? _isBookActive;
  final void Function()? _onBadgesChanged;

  Future<void>? _activeSyncLock;

  BookSourceSyncService({
    Map<BookSourceType, BookSourceAdapter>? adapters,
    required BookDao bookDao,
    required BookService bookService,
    required BookSourceStore store,
    DateTime Function()? now,
    bool Function(int bookId)? isBookActive,
    void Function()? onBadgesChanged,
  })  : _adapters = adapters ??
            {
              BookSourceType.silverbullet: SilverBulletBookSourceAdapter(),
              BookSourceType.github: GitHubBookSourceAdapter(),
              BookSourceType.opds: OpdsBookSourceAdapter(),
              BookSourceType.rss: RssBookSourceAdapter(),
            },
        _bookDao = bookDao,
        _bookService = bookService,
        _store = store,
        _now = now ?? DateTime.now,
        _isBookActive = isBookActive,
        _onBadgesChanged = onBadgesChanged;

  BookSourceAdapter _adapterFor(BookSourceType type) {
    final adapter = _adapters[type];
    if (adapter == null) {
      throw BookSourceException('不支持的书源类型：${type.label}');
    }
    return adapter;
  }

  Future<T> _runSerialized<T>(Future<T> Function() action) async {
    while (_activeSyncLock != null) {
      try {
        await _activeSyncLock;
      } catch (_) {}
    }
    final completer = Completer<void>();
    _activeSyncLock = completer.future;
    try {
      return await action();
    } finally {
      _activeSyncLock = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  Future<List<RemoteBookItem>> testSource(BookSourceConfig config) {
    return _adapterFor(config.type).listBooks(config);
  }

  Future<List<BookSourceBookOverview>> loadOverviews(
    BookSourceConfig config,
  ) async {
    final remoteBooks = await _adapterFor(config.type).listBooks(config);
    final states = _store.loadAllBookStates();
    final localBooks = await _bookDao.getAllBooks();
    final localById = {for (final b in localBooks) b.id: b};

    final result = <BookSourceBookOverview>[];
    for (final remote in remoteBooks) {
      final state = states[remote.sourceKey];
      if (state == null) {
        result.add(
          BookSourceBookOverview(
            remoteBook: remote,
            status: BookSourceBookStatus.notImported,
          ),
        );
        continue;
      }
      final local = localById[state.bookId];
      if (local == null) {
        result.add(
          BookSourceBookOverview(
            remoteBook: remote,
            status: BookSourceBookStatus.locallyDeleted,
            lastSyncedAt: state.lastSyncedAt,
          ),
        );
        continue;
      }

      if (remote.kind == RemoteBookKind.downloadableFile) {
        final changed = remote.fileVersionToken != null &&
            remote.fileVersionToken != state.fileVersionToken;
        result.add(
          BookSourceBookOverview(
            remoteBook: remote,
            status: changed
                ? BookSourceBookStatus.hasUpdates
                : BookSourceBookStatus.upToDate,
            localBookId: local.id,
            localChapterCount: state.chapters.length,
            modifiedChapters: changed ? 1 : 0,
            lastSyncedAt: state.lastSyncedAt,
          ),
        );
        continue;
      }

      final diff = _diffChapters(state.chapters, remote.chapters);
      final hasChanges = diff.added > 0 ||
          diff.modified > 0 ||
          diff.removed > 0 ||
          diff.reordered;
      result.add(
        BookSourceBookOverview(
          remoteBook: remote,
          status: hasChanges
              ? BookSourceBookStatus.hasUpdates
              : BookSourceBookStatus.upToDate,
          localBookId: local.id,
          localChapterCount: state.chapters.length,
          addedChapters: diff.added,
          modifiedChapters: diff.modified,
          removedChapters: diff.removed,
          lastSyncedAt: state.lastSyncedAt,
        ),
      );
    }
    return result;
  }

  Future<BookSourceSyncBookOutcome> syncSingleBook(
    BookSourceConfig config,
    RemoteBookItem remote, {
    bool forceReimportIfDeleted = true,
  }) {
    return _runSerialized(
      () => _syncSingleBookInternal(
        config,
        remote,
        forceReimportIfDeleted: forceReimportIfDeleted,
      ),
    );
  }

  /// 按本地 [bookId] 主动同步单本已绑定在线书源的书籍（供书架菜单与阅读器末章追更使用）。
  ///
  /// 若该书未绑定任何可用书源，返回 `null`；若远端已找不到该书，抛出 [BookSourceException]。
  Future<BookSourceSyncBookOutcome?> syncLocalBookById(
    int bookId, {
    bool clearBadgeOnSync = false,
    bool allowActiveBook = false,
  }) {
    return _runSerialized(() async {
      final state = _store.findStateForBookId(bookId);
      final config = _store.findConfigForBookId(bookId);
      if (state == null || config == null) return null;
      if (!allowActiveBook && (_isBookActive?.call(bookId) ?? false)) {
        throw BookSourceException('正在阅读《${state.title}》，请在阅读页内检查新章');
      }

      final remoteBooks = await _adapterFor(config.type).listBooks(config);
      RemoteBookItem? matched;
      for (final item in remoteBooks) {
        if (item.sourceKey == state.sourceKey) {
          matched = item;
          break;
        }
      }
      if (matched == null) {
        for (final item in remoteBooks) {
          if (item.title.trim() == state.title.trim()) {
            matched = item;
            break;
          }
        }
      }
      if (matched == null) {
        throw BookSourceException(
          '在书源「${config.displayName}」中未找到《${state.title}》',
        );
      }
      if (!allowActiveBook && (_isBookActive?.call(bookId) ?? false)) {
        throw BookSourceException('正在阅读《${state.title}》，请在阅读页内检查新章');
      }
      final outcome = await _syncSingleBookInternal(
        config,
        matched,
        forceReimportIfDeleted: false,
        existingStateOverride: state,
        allowActiveBook: allowActiveBook,
      );
      if (clearBadgeOnSync) {
        await _store.clearUnreadBadge(bookId);
        _onBadgesChanged?.call();
      }
      return outcome;
    });
  }

  Future<BookSourceSyncResult> syncSource(
    BookSourceConfig config, {
    bool? importNewBooks,
  }) {
    return _runSerialized(() => _syncSourcesInternal(
          [config],
          importNewOverride: importNewBooks,
        ));
  }

  Future<BookSourceSyncResult> syncAllEnabledSources({
    bool autoMode = false,
  }) {
    return _runSerialized(() async {
      final configs = _store.loadConfigs().where((c) {
        if (!c.enabled || !c.isComplete) return false;
        if (autoMode && !c.autoSync) return false;
        return true;
      }).toList(growable: false);
      return _syncSourcesInternal(configs, autoMode: autoMode);
    });
  }

  Future<BookSourceSyncResult> _syncSourcesInternal(
    List<BookSourceConfig> sources, {
    bool? importNewOverride,
    bool autoMode = false,
  }) async {
    var scannedBooks = 0;
    var importedBooks = 0;
    var updatedBooks = 0;
    var unchangedBooks = 0;
    var skippedDeleted = 0;
    var skippedActive = 0;
    var addedChapters = 0;
    var modifiedChapters = 0;
    var removedChapters = 0;
    final errors = <String>[];
    final outcomes = <BookSourceSyncBookOutcome>[];

    for (final config in sources) {
      List<RemoteBookItem> remoteBooks;
      try {
        remoteBooks = await _adapterFor(config.type).listBooks(config);
      } catch (e) {
        errors.add('${config.displayName}：$e');
        continue;
      }

      final allowImportNew = importNewOverride ??
          (autoMode
              ? (_store.autoImportNewEnabled && config.autoImportNew)
              : config.autoImportNew);
      final states = _store.loadAllBookStates();
      final localBooks = await _bookDao.getAllBooks();
      final localById = {for (final b in localBooks) b.id: b};

      for (final remote in remoteBooks) {
        scannedBooks++;
        final existingState = states[remote.sourceKey];
        final localBook =
            existingState == null ? null : localById[existingState.bookId];

        if (existingState != null && localBook == null) {
          skippedDeleted++;
          continue;
        }
        if (existingState == null && !allowImportNew) {
          continue;
        }
        if (localBook != null &&
            _isBookActive != null &&
            _isBookActive(localBook.id)) {
          skippedActive++;
          continue;
        }

        try {
          final outcome = await _syncSingleBookInternal(
            config,
            remote,
            forceReimportIfDeleted: false,
          );
          outcomes.add(outcome);
          if (outcome.created) {
            importedBooks++;
            addedChapters += outcome.addedChapters;
          } else if (outcome.updated) {
            updatedBooks++;
            addedChapters += outcome.addedChapters;
            modifiedChapters += outcome.modifiedChapters;
            removedChapters += outcome.removedChapters;
          } else {
            unchangedBooks++;
          }
        } catch (e) {
          errors.add('《${remote.title}》：$e');
        }
      }
    }

    final result = BookSourceSyncResult(
      scannedSources: sources.length,
      scannedBooks: scannedBooks,
      importedBooks: importedBooks,
      updatedBooks: updatedBooks,
      unchangedBooks: unchangedBooks,
      skippedDeletedBooks: skippedDeleted,
      skippedActiveBooks: skippedActive,
      addedChapters: addedChapters,
      modifiedChapters: modifiedChapters,
      removedChapters: removedChapters,
      errors: errors,
      outcomes: outcomes,
    );
    await _store.recordSyncOutcome(at: _now(), summary: result.summary);
    return result;
  }

  Future<BookSourceSyncBookOutcome> _syncSingleBookInternal(
    BookSourceConfig config,
    RemoteBookItem remote, {
    required bool forceReimportIfDeleted,
    BookSourceBookState? existingStateOverride,
    bool allowActiveBook = true,
  }) async {
    final adapter = _adapterFor(config.type);
    final existingState =
        existingStateOverride ?? _store.loadAllBookStates()[remote.sourceKey];
    final replaceSourceKey = existingStateOverride != null &&
            existingStateOverride.sourceKey != remote.sourceKey
        ? existingStateOverride.sourceKey
        : null;
    Book? existingBook;
    if (existingState != null) {
      if (!allowActiveBook &&
          (_isBookActive?.call(existingState.bookId) ?? false)) {
        throw BookSourceException('正在阅读《${existingState.title}》，请在阅读页内检查新章');
      }
      existingBook = await _bookDao.getBookById(existingState.bookId);
      if (existingBook == null && !forceReimportIfDeleted) {
        return BookSourceSyncBookOutcome(
          title: remote.title,
          bookId: existingState.bookId,
          created: false,
          updated: false,
        );
      }
    }

    if (remote.kind == RemoteBookKind.downloadableFile) {
      return _syncDownloadableBook(
        adapter: adapter,
        config: config,
        remote: remote,
        existingState: existingState,
        existingBook: existingBook,
        replaceSourceKey: replaceSourceKey,
        allowActiveBook: allowActiveBook,
      );
    }

    return _syncStructuredBook(
      adapter: adapter,
      config: config,
      remote: remote,
      existingState: existingState,
      existingBook: existingBook,
      replaceSourceKey: replaceSourceKey,
      allowActiveBook: allowActiveBook,
    );
  }

  Future<BookSourceSyncBookOutcome> _syncStructuredBook({
    required BookSourceAdapter adapter,
    required BookSourceConfig config,
    required RemoteBookItem remote,
    required BookSourceBookState? existingState,
    required Book? existingBook,
    String? replaceSourceKey,
    bool allowActiveBook = true,
  }) async {
    final prevChapters = existingBook == null
        ? const <BookSourceSyncedChapter>[]
        : (existingState?.chapters ?? const []);
    final diff = _diffChapters(prevChapters, remote.chapters);
    final needsCover = remote.coverRef != null &&
        (existingBook == null ||
            existingBook.coverPath == null ||
            existingBook.coverPath!.isEmpty);
    final hasChanges = existingBook == null ||
        diff.added > 0 ||
        diff.modified > 0 ||
        diff.removed > 0 ||
        diff.reordered;

    if (!hasChanges) {
      if (replaceSourceKey != null && existingState != null) {
        await _store.saveBookState(
          BookSourceBookState(
            sourceId: config.id,
            sourceKey: remote.sourceKey,
            title: remote.title,
            bookId: existingBook.id,
            lastSyncedAt: _now(),
            coverVersionToken: remote.coverVersionToken,
            chapters: existingState.chapters,
          ),
          replaceKey: replaceSourceKey,
        );
      }
      return BookSourceSyncBookOutcome(
        title: remote.title,
        bookId: existingBook.id,
        created: false,
        updated: false,
        totalChapters: remote.chapters.length,
      );
    }

    // 复用未变章节的本地正文，只拉取新增/修改的章节。
    final existingDbChapters = existingBook == null
        ? const <Chapter>[]
        : await _bookDao.getChapterSummariesForBook(existingBook.id);
    final dbContentByPath = <String, ({String title, String content})>{};
    if (existingBook != null && existingState != null) {
      final count = math.min(
        existingState.chapters.length,
        existingDbChapters.length,
      );
      final unchangedIndexes = <int>[];
      final remoteByPath = {for (final r in remote.chapters) r.path: r};
      for (var i = 0; i < count; i++) {
        final prev = existingState.chapters[i];
        final next = remoteByPath[prev.path];
        if (next != null && prev.matches(next)) {
          unchangedIndexes.add(i);
        }
      }
      if (unchangedIndexes.isNotEmpty) {
        final ids = [
          for (final idx in unchangedIndexes) existingDbChapters[idx].id,
        ];
        final contents = await _bookDao.getChapterContentBatch(
          existingBook.id,
          ids,
        );
        for (final idx in unchangedIndexes) {
          final ch = existingDbChapters[idx];
          final content = contents[ch.id];
          if (content != null) {
            dbContentByPath[existingState.chapters[idx].path] = (
              title: existingState.chapters[idx].title,
              content: content,
            );
          }
        }
      }
    }

    final parsedChapters = <ParsedChapter>[];
    final syncedSnapshots = <BookSourceSyncedChapter>[];

    for (var i = 0; i < remote.chapters.length; i++) {
      final ref = remote.chapters[i];
      final reused = dbContentByPath[ref.path];
      if (reused != null) {
        parsedChapters.add(
          ParsedChapter(
            title: reused.title,
            content: reused.content,
            sortOrder: i,
          ),
        );
        syncedSnapshots.add(
          BookSourceSyncedChapter(
            path: ref.path,
            versionToken: ref.versionToken,
            title: reused.title,
          ),
        );
        continue;
      }

      if (ref.inlineContent != null) {
        parsedChapters.add(
          ParsedChapter(
            title: ref.fallbackTitle,
            content: ref.inlineContent!,
            sortOrder: i,
          ),
        );
        syncedSnapshots.add(
          BookSourceSyncedChapter(
            path: ref.path,
            versionToken: ref.versionToken,
            title: ref.fallbackTitle,
          ),
        );
      } else {
        final rawMd = await adapter.fetchChapterMarkdown(config, ref);
        final parsed = parseSilverBulletMarkdownChapter(
          rawMd,
          remotePath: ref.path,
          sortOrder: i,
        );
        parsedChapters.add(parsed);
        syncedSnapshots.add(
          BookSourceSyncedChapter(
            path: ref.path,
            versionToken: ref.versionToken,
            title: parsed.title,
          ),
        );
      }
    }

    RemoteCoverPayload? coverPayload;
    if (needsCover) {
      coverPayload = await adapter.fetchCover(config, remote);
    }

    RemoteBookMetadata? extraMeta;
    if (existingBook == null ||
        existingBook.author.trim().isEmpty ||
        existingBook.seriesName == null) {
      extraMeta = await adapter.fetchExtraMetadata(config, remote);
    }

    if (!allowActiveBook &&
        existingBook != null &&
        (_isBookActive?.call(existingBook.id) ?? false)) {
      throw BookSourceException('正在阅读《${existingBook.title}》，请在阅读页内检查新章');
    }

    final savedBook = await _bookService.upsertStructuredTextBook(
      existingBookId: existingBook?.id,
      title: remote.title,
      author: (extraMeta?.author?.trim().isNotEmpty == true)
          ? extraMeta!.author!
          : remote.author,
      description: extraMeta?.description ?? remote.description,
      seriesName: extraMeta?.seriesName ?? remote.seriesName,
      seriesIndex: extraMeta?.seriesIndex ?? remote.seriesIndex,
      coverBytes: coverPayload?.bytes,
      coverExtension: coverPayload?.extension,
      chapters: parsedChapters,
    );

    await _store.saveBookState(
      BookSourceBookState(
        sourceId: config.id,
        sourceKey: remote.sourceKey,
        title: remote.title,
        bookId: savedBook.id,
        lastSyncedAt: _now(),
        coverVersionToken: remote.coverVersionToken,
        chapters: syncedSnapshots,
      ),
      replaceKey: replaceSourceKey,
    );

    final isUpdate = existingBook != null;
    if (isUpdate && diff.added > 0) {
      await _store.addUnreadChapters(savedBook.id, diff.added);
      _onBadgesChanged?.call();
    }

    return BookSourceSyncBookOutcome(
      title: savedBook.title,
      bookId: savedBook.id,
      created: !isUpdate,
      updated: isUpdate,
      addedChapters: isUpdate ? diff.added : parsedChapters.length,
      modifiedChapters: isUpdate ? diff.modified : 0,
      removedChapters: isUpdate ? diff.removed : 0,
      totalChapters: parsedChapters.length,
    );
  }

  Future<BookSourceSyncBookOutcome> _syncDownloadableBook({
    required BookSourceAdapter adapter,
    required BookSourceConfig config,
    required RemoteBookItem remote,
    required BookSourceBookState? existingState,
    required Book? existingBook,
    String? replaceSourceKey,
    bool allowActiveBook = true,
  }) async {
    final unchanged = existingBook != null &&
        existingState != null &&
        remote.fileVersionToken != null &&
        remote.fileVersionToken == existingState.fileVersionToken;
    if (unchanged) {
      if (replaceSourceKey != null) {
        await _store.saveBookState(
          BookSourceBookState(
            sourceId: config.id,
            sourceKey: remote.sourceKey,
            title: remote.title,
            bookId: existingBook.id,
            lastSyncedAt: _now(),
            fileVersionToken: remote.fileVersionToken,
            coverVersionToken: remote.coverVersionToken,
          ),
          replaceKey: replaceSourceKey,
        );
      }
      return BookSourceSyncBookOutcome(
        title: remote.title,
        bookId: existingBook.id,
        created: false,
        updated: false,
      );
    }

    final fileBytes = await adapter.downloadBookFile(config, remote);
    final cover = await adapter.fetchCover(config, remote);
    if (!allowActiveBook &&
        existingBook != null &&
        (_isBookActive?.call(existingBook.id) ?? false)) {
      throw BookSourceException('正在阅读《${existingBook.title}》，请在阅读页内检查新章');
    }
    final ext = remote.fileFormat ?? 'epub';
    final saved = await _bookService.importRemoteFileBytes(
      existingBookId: existingBook?.id,
      bytes: fileBytes,
      fileName: '${remote.title}.$ext',
      titleOverride: remote.title,
      authorOverride: remote.author,
      descriptionOverride: remote.description,
      coverBytes: cover?.bytes,
      coverExtension: cover?.extension,
    );

    await _store.saveBookState(
      BookSourceBookState(
        sourceId: config.id,
        sourceKey: remote.sourceKey,
        title: remote.title,
        bookId: saved.id,
        lastSyncedAt: _now(),
        fileVersionToken: remote.fileVersionToken,
        coverVersionToken: remote.coverVersionToken,
      ),
      replaceKey: replaceSourceKey,
    );

    return BookSourceSyncBookOutcome(
      title: saved.title,
      bookId: saved.id,
      created: existingBook == null,
      updated: existingBook != null,
      modifiedChapters: existingBook == null ? 0 : 1,
    );
  }

  static ({int added, int modified, int removed, bool reordered}) _diffChapters(
    List<BookSourceSyncedChapter> previous,
    List<RemoteChapterRef> current,
  ) {
    final prevByPath = {for (final c in previous) c.path: c};
    final currentPaths = {for (final c in current) c.path};

    var added = 0;
    var modified = 0;
    for (final c in current) {
      final old = prevByPath[c.path];
      if (old == null) {
        added++;
      } else if (!old.matches(c)) {
        modified++;
      }
    }
    var removed = 0;
    for (final old in previous) {
      if (!currentPaths.contains(old.path)) {
        removed++;
      }
    }
    var reordered = false;
    if (added == 0 && removed == 0 && previous.length == current.length) {
      for (var i = 0; i < current.length; i++) {
        if (previous[i].path != current[i].path) {
          reordered = true;
          break;
        }
      }
    }
    return (
      added: added,
      modified: modified,
      removed: removed,
      reordered: reordered,
    );
  }
}

/// 启动静默自动同步器（失败静默记录，绝不打断阅读）。
class AutoBookSourceSyncService {
  final BookSourceSyncService _syncService;
  final BookSourceStore _store;

  const AutoBookSourceSyncService({
    required BookSourceSyncService syncService,
    required BookSourceStore store,
  })  : _syncService = syncService,
        _store = store;

  Future<BookSourceSyncResult?> syncIfEnabled() async {
    if (!_store.autoSyncEnabled) return null;
    final configs = _store.loadConfigs();
    final hasAutoSource = configs.any((c) => c.enabled && c.autoSync && c.isComplete);
    if (!hasAutoSource) return null;
    try {
      return await _syncService.syncAllEnabledSources(autoMode: true);
    } catch (_) {
      return null;
    }
  }
}
