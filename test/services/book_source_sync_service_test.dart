import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/database/daos/note_dao.dart';
import 'package:yunchuang/database/daos/progress_dao.dart';
import 'package:yunchuang/models/book_source.dart';
import 'package:yunchuang/parsers/txt_parser.dart';
import 'package:yunchuang/services/backup_service.dart';
import 'package:yunchuang/services/book_service.dart';
import 'package:yunchuang/services/book_source_adapters.dart';
import 'package:yunchuang/services/book_source_sync_service.dart';
import 'package:yunchuang/services/note_service.dart';
import 'package:yunchuang/services/reading_state_sync_service.dart';
import 'package:yunchuang/services/silverbullet_sync_service.dart';
import 'package:yunchuang/services/webdav_service.dart';

class _FakeAdapter implements BookSourceAdapter {
  @override
  final BookSourceType type;
  List<RemoteBookItem> books = const [];
  final Map<String, String> chapterBodies = {};
  final List<String> fetchedPaths = [];
  RemoteBookMetadata? metadata;
  RemoteCoverPayload? cover;

  _FakeAdapter(this.type);

  @override
  Future<List<RemoteBookItem>> listBooks(BookSourceConfig config) async =>
      books;

  @override
  Future<String> fetchChapterMarkdown(
    BookSourceConfig config,
    RemoteChapterRef chapter,
  ) async {
    fetchedPaths.add(chapter.path);
    return chapterBodies[chapter.path] ?? '';
  }

  @override
  Future<RemoteCoverPayload?> fetchCover(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async =>
      cover;

  @override
  Future<RemoteBookMetadata?> fetchExtraMetadata(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async =>
      metadata;

  @override
  Future<Uint8List> downloadBookFile(
    BookSourceConfig config,
    RemoteBookItem book,
  ) async =>
      Uint8List(0);
}

class _InMemoryWebDav extends WebDavService {
  final Map<String, String> files = {};

  _InMemoryWebDav() : super(Dio());

  @override
  Future<String?> readTextFile(WebDavConfig config, String name) async =>
      files[name];

  @override
  Future<void> writeTextFile(
    WebDavConfig config,
    String name,
    String content, {
    String contentType = 'application/json; charset=utf-8',
  }) async {
    files[name] = content;
  }
}

void main() {
  late AppDatabase db;
  late BookDao bookDao;
  late ProgressDao progressDao;
  late NoteDao noteDao;
  late Directory tempDir;
  late BookService bookService;
  late SharedPreferences prefs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    db = AppDatabase.connect(NativeDatabase.memory());
    bookDao = BookDao(db);
    progressDao = ProgressDao(db);
    noteDao = NoteDao(db);
    tempDir = await Directory.systemTemp.createTemp('book_source_sync_test_');
    bookService = BookService(
      bookDao,
      appDirectoryProvider: () async => tempDir,
    );
  });

  tearDown(() async {
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('v1.2.0 单站点 SilverBullet 配置与书目映射自动无缝迁入多书源列表', () async {
    await prefs.setString('silverBulletBaseUrl', 'https://notes.example.com');
    await prefs.setString('silverBulletToken', 'secret-tok');
    final legacyStore = SilverBulletSyncStateStore(prefs);
    await legacyStore.saveBookState(
      SilverBulletBookSyncState(
        sourceKey: 'sb|https://notes.example.com|藏书塔',
        folderName: '藏书塔',
        bookId: 42,
        lastSyncedAt: DateTime(2026, 12, 29),
        chapters: const [
          SilverBulletSyncedChapter(
            path: '藏书塔/01.md',
            lastModified: 100,
            size: 50,
            title: '第一章',
          ),
        ],
      ),
    );

    final store = BookSourceStore(prefs);
    final configs = store.loadConfigs();
    expect(configs, hasLength(1));
    expect(configs.first.type, BookSourceType.silverbullet);
    expect(configs.first.url, 'https://notes.example.com');
    expect(configs.first.token, 'secret-tok');

    final states = store.loadAllBookStates();
    expect(states['sb|https://notes.example.com|藏书塔']?.bookId, 42);
    expect(
      states['sb|https://notes.example.com|藏书塔']?.chapters.first.versionToken,
      '100:50',
    );
  });

  test('增量拉取新章复用未变章节、保存封面/元数据并累积 +N 新章角标', () async {
    final store = BookSourceStore(prefs);
    final adapter = _FakeAdapter(BookSourceType.github);
    final sync = BookSourceSyncService(
      adapters: {BookSourceType.github: adapter},
      bookDao: bookDao,
      bookService: bookService,
      store: store,
    );

    const cfg = BookSourceConfig(
      id: 'gh-1',
      type: BookSourceType.github,
      name: 'GitHub 源',
      url: 'yarizm/novels',
    );
    await store.saveConfigs([cfg]);

    adapter.cover = RemoteCoverPayload(
      bytes: Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]),
      extension: 'jpg',
    );
    adapter.metadata = const RemoteBookMetadata(
      author: '扬陌尘',
      seriesName: '藏书塔系列',
      seriesIndex: 1,
    );
    adapter.chapterBodies['藏书塔/01.md'] = '# 第一章\n\n第一段正文。';
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-1',
        sourceType: BookSourceType.github,
        sourceKey: 'gh|yarizm/novels|main||藏书塔',
        title: '藏书塔',
        kind: RemoteBookKind.structuredChapters,
        coverRef: '藏书塔/cover.jpg',
        coverVersionToken: 'cov1',
        chapters: [
          RemoteChapterRef(
            path: '藏书塔/01.md',
            versionToken: 'sha1',
            fallbackTitle: '01',
          ),
        ],
      ),
    ];

    final first = await sync.syncAllEnabledSources();
    expect(first.importedBooks, 1);
    expect(adapter.fetchedPaths, ['藏书塔/01.md']);

    final books = await bookDao.getAllBooks();
    expect(books, hasLength(1));
    expect(books.first.author, '扬陌尘');
    expect(books.first.seriesName, '藏书塔系列');
    expect(books.first.coverPath, isNotNull);
    expect(store.loadUnreadBadges(), isEmpty);

    // 远端新增第 2 章与第 3 章，第 1 章 sha 不变 -> 只拉取 02.md 和 03.md
    adapter.fetchedPaths.clear();
    adapter.chapterBodies['藏书塔/02.md'] = '# 第二章\n\n第二段正文。';
    adapter.chapterBodies['藏书塔/03.md'] = '# 第三章\n\n第三段正文。';
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-1',
        sourceType: BookSourceType.github,
        sourceKey: 'gh|yarizm/novels|main||藏书塔',
        title: '藏书塔',
        kind: RemoteBookKind.structuredChapters,
        coverRef: '藏书塔/cover.jpg',
        coverVersionToken: 'cov1',
        chapters: [
          RemoteChapterRef(
            path: '藏书塔/01.md',
            versionToken: 'sha1',
            fallbackTitle: '01',
          ),
          RemoteChapterRef(
            path: '藏书塔/02.md',
            versionToken: 'sha2',
            fallbackTitle: '02',
          ),
          RemoteChapterRef(
            path: '藏书塔/03.md',
            versionToken: 'sha3',
            fallbackTitle: '03',
          ),
        ],
      ),
    ];

    final second = await sync.syncAllEnabledSources();
    expect(second.updatedBooks, 1);
    expect(second.addedChapters, 2);
    expect(adapter.fetchedPaths, ['藏书塔/02.md', '藏书塔/03.md']);
    expect(store.loadUnreadBadges()[books.first.id], 2);

    await store.clearUnreadBadge(books.first.id);
    expect(store.loadUnreadBadges(), isEmpty);
  });

  test('WebDAV 进度同步对连载更新导致 fileHash 变化的书仍通过逻辑键对齐', () async {
    final webdav = _InMemoryWebDav();
    const webdavCfg = WebDavConfig(
      baseUrl: 'https://dav.example.com',
      username: 'u',
      password: 'p',
    );

    final storeA = BookSourceStore(prefs);
    final adapter = _FakeAdapter(BookSourceType.github);
    final syncSourceA = BookSourceSyncService(
      adapters: {BookSourceType.github: adapter},
      bookDao: bookDao,
      bookService: bookService,
      store: storeA,
    );
    const srcCfg = BookSourceConfig(
      id: 'gh-1',
      type: BookSourceType.github,
      name: 'GitHub',
      url: 'yarizm/novels',
    );
    await storeA.saveConfigs([srcCfg]);
    adapter.chapterBodies['藏书塔/01.md'] = '# 第一章\n\n开头。';
    adapter.chapterBodies['藏书塔/02.md'] = '# 第二章\n\n继续。';
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-1',
        sourceType: BookSourceType.github,
        sourceKey: 'gh|yarizm/novels|main||藏书塔',
        title: '藏书塔',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: '藏书塔/01.md',
            versionToken: 'sha1',
            fallbackTitle: '01',
          ),
          RemoteChapterRef(
            path: '藏书塔/02.md',
            versionToken: 'sha2',
            fallbackTitle: '02',
          ),
        ],
      ),
    ];
    await syncSourceA.syncAllEnabledSources();
    final bookA = (await bookDao.getAllBooks()).first;
    final chaptersA = await bookDao.getChapterSummariesForBook(bookA.id);

    // 设备 A 读到第 2 章 0.65，并同步到 WebDAV
    await progressDao.saveProgress(
      bookId: bookA.id,
      chapterId: chaptersA[1].id,
      positionInChapter: 0.65,
      percentage: 0.82,
      totalReadingSeconds: 600,
      lastReadAt: DateTime.utc(2026, 12, 30, 8, 0, 0),
    );
    final stateSyncA = ReadingStateSyncService(
      webDav: webdav,
      bookDao: bookDao,
      progressDao: progressDao,
      noteDao: noteDao,
      logicalSyncKeyProvider: storeA.buildLogicalSyncKeyMap,
      now: () => DateTime.utc(2026, 12, 30, 8, 1, 0),
    );
    await stateSyncA.sync(webdavCfg);

    // 设备 B 已经拉取了新增的第 3 章（fileHash 与设备 A 完全不同！）
    final dbB = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(dbB.close);
    final bookDaoB = BookDao(dbB);
    final progressDaoB = ProgressDao(dbB);
    final noteDaoB = NoteDao(dbB);
    final tempDirB = await Directory.systemTemp.createTemp('book_source_devB_');
    addTearDown(() async {
      if (await tempDirB.exists()) await tempDirB.delete(recursive: true);
    });
    final bookServiceB = BookService(
      bookDaoB,
      appDirectoryProvider: () async => tempDirB,
    );
    SharedPreferences.setMockInitialValues({});
    final prefsB = await SharedPreferences.getInstance();
    final storeB = BookSourceStore(prefsB);
    await storeB.saveConfigs([srcCfg]);
    adapter.chapterBodies['藏书塔/03.md'] = '# 第三章\n\n新章！';
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-1',
        sourceType: BookSourceType.github,
        sourceKey: 'gh|yarizm/novels|main||藏书塔',
        title: '藏书塔',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: '藏书塔/01.md',
            versionToken: 'sha1',
            fallbackTitle: '01',
          ),
          RemoteChapterRef(
            path: '藏书塔/02.md',
            versionToken: 'sha2',
            fallbackTitle: '02',
          ),
          RemoteChapterRef(
            path: '藏书塔/03.md',
            versionToken: 'sha3',
            fallbackTitle: '03',
          ),
        ],
      ),
    ];
    final syncSourceB = BookSourceSyncService(
      adapters: {BookSourceType.github: adapter},
      bookDao: bookDaoB,
      bookService: bookServiceB,
      store: storeB,
    );
    await syncSourceB.syncAllEnabledSources();
    final bookB = (await bookDaoB.getAllBooks()).first;
    expect(bookB.fileHash, isNot(equals(bookA.fileHash)));

    // 设备 B 执行 WebDAV 同步：尽管 fileHash 不同，仍应通过逻辑键拿到设备 A 的第 2 章进度！
    final stateSyncB = ReadingStateSyncService(
      webDav: webdav,
      bookDao: bookDaoB,
      progressDao: progressDaoB,
      noteDao: noteDaoB,
      logicalSyncKeyProvider: storeB.buildLogicalSyncKeyMap,
      now: () => DateTime.utc(2026, 12, 30, 8, 5, 0),
    );
    final resB = await stateSyncB.sync(webdavCfg);
    expect(resB.progressUpdated, 1);

    final progressB = await progressDaoB.getProgress(bookB.id);
    expect(progressB, isNotNull);
    final chaptersB = await bookDaoB.getChapterSummariesForBook(bookB.id);
    expect(progressB!.chapterId, chaptersB[1].id);
    expect(progressB.positionInChapter, closeTo(0.65, 0.001));
    expect(progressB.totalReadingSeconds, 600);
  });

  test('备份导出整组排除 bookSource* 凭据键', () async {
    await prefs.setString('bookSourceConfigs', '[{"token":"secret"}]');
    await prefs.setString('theme', 'dark');
    final backupService = BackupService(
      database: db,
      appDirectoryProvider: () async => tempDir,
      preferencesProvider: () async => prefs,
    );
    final zipPath = await backupService.exportBackup();

    SharedPreferences.setMockInitialValues({});
    final restoredPrefs = await SharedPreferences.getInstance();
    final restoreDb = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(restoreDb.close);
    final restoreService = BackupService(
      database: restoreDb,
      appDirectoryProvider: () async => tempDir,
      preferencesProvider: () async => restoredPrefs,
    );
    await restoreService.importBackup(zipPath);
    await BackupService.applyPendingRestore(
      appDirectoryProvider: () async => tempDir,
    );
    await BackupService.applyPendingPreferences(
      restoredPrefs,
      appDirectoryProvider: () async => tempDir,
    );
    expect(restoredPrefs.getString('bookSourceConfigs'), isNull);
    expect(restoredPrefs.getString('theme'), 'dark');
  });

  test('syncLocalBookById 支持按本地 bookId 单书追更并可选清除未读角标', () async {
    final store = BookSourceStore(prefs);
    final adapter = _FakeAdapter(BookSourceType.github);
    const config = BookSourceConfig(
      id: 'gh-1',
      type: BookSourceType.github,
      name: '连载仓库',
      url: 'owner/repo',
    );
    await store.saveConfigs([config]);

    const sourceKey = 'github:owner/repo::测试连载';
    adapter.books = [
      const RemoteBookItem(
        sourceId: 'gh-1',
        sourceType: BookSourceType.github,
        sourceKey: sourceKey,
        title: '测试连载',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: 'ch1.md',
            fallbackTitle: '第一章',
            versionToken: 'v1',
          ),
        ],
      ),
    ];
    adapter.chapterBodies['ch1.md'] = '# 第一章\n\n开篇内容。';

    final service = BookSourceSyncService(
      adapters: {BookSourceType.github: adapter},
      bookDao: bookDao,
      bookService: bookService,
      store: store,
    );
    final first = await service.syncSource(config);
    expect(first.importedBooks, 1);
    final bookId = first.outcomes.single.bookId;

    // 远端新增第二章
    adapter.books = [
      const RemoteBookItem(
        sourceId: 'gh-1',
        sourceType: BookSourceType.github,
        sourceKey: sourceKey,
        title: '测试连载',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: 'ch1.md',
            fallbackTitle: '第一章',
            versionToken: 'v1',
          ),
          RemoteChapterRef(
            path: 'ch2.md',
            fallbackTitle: '第二章',
            versionToken: 'v1',
          ),
        ],
      ),
    ];
    adapter.chapterBodies['ch2.md'] = '# 第二章\n\n最新连载章节。';

    expect(store.findConfigForBookId(bookId)?.id, 'gh-1');
    final outcome = await service.syncLocalBookById(
      bookId,
      clearBadgeOnSync: true,
    );
    expect(outcome, isNotNull);
    expect(outcome!.updated, isTrue);
    expect(outcome.addedChapters, 1);
    expect(store.loadUnreadBadges()[bookId], isNull);

    final chapters = await bookDao.getChapterSummariesForBook(bookId);
    expect(chapters.length, 2);
  });

  test('NoteService 删除与重建连载书笔记时优先使用 logicalSyncKey 记清墓碑', () async {
    final book = await bookService.upsertStructuredTextBook(
      title: '连载书',
      chapters: [
        ParsedChapter(title: '第一章', content: '一段用于划线的正文内容。', sortOrder: 0),
      ],
    );
    final chapters = await bookDao.getChapterSummariesForBook(book.id);
    final tombstoneStore = ReadingStateTombstoneStore(prefs);
    const logicalKey = 'src:deadbeef0123456789abcdef01234567';
    var clock = DateTime.utc(2026, 12, 31, 10, 0, 0);

    final noteService = NoteService(
      NoteDao(db),
      db,
      tombstoneStore: tombstoneStore,
      logicalSyncKeyProvider: () => {book.id: logicalKey},
      now: () => clock,
    );

    final noteId = await noteService.createNote(
      bookId: book.id,
      chapterId: chapters.single.id,
      type: 'highlight',
      selectedText: '一段用于划线的正文',
      positionStart: 0,
      positionEnd: 9,
      color: 'yellow',
    );

    clock = clock.add(const Duration(seconds: 5));
    await noteService.deleteNote(noteId);
    final tombstonesAfterDelete =
        tombstoneStore.tombstonesForBook(logicalKey, now: clock);
    expect(tombstonesAfterDelete, isNotEmpty);

    // 同一位置重建划线时应清除 logicalKey 下的墓碑
    clock = clock.add(const Duration(seconds: 5));
    await noteService.createNote(
      bookId: book.id,
      chapterId: chapters.single.id,
      type: 'highlight',
      selectedText: '一段用于划线的正文',
      positionStart: 0,
      positionEnd: 9,
      color: 'yellow',
    );
    final tombstonesAfterRecreate =
        tombstoneStore.tombstonesForBook(logicalKey, now: clock);
    expect(tombstonesAfterRecreate, isEmpty);
  });

  test('syncLocalBookById 默认跳过当前正在阅读的书籍，仅在 allowActiveBook=true 时允许同步',
      () async {
    final store = BookSourceStore(prefs);
    final adapter = _FakeAdapter(BookSourceType.github);
    const config = BookSourceConfig(
      id: 'gh-active',
      type: BookSourceType.github,
      name: '活动书仓库',
      url: 'owner/active-repo',
    );
    await store.saveConfigs([config]);

    const sourceKey = 'github:owner/active-repo::正在看的书';
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-active',
        sourceType: BookSourceType.github,
        sourceKey: sourceKey,
        title: '正在看的书',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: '01.md',
            fallbackTitle: '第一章',
            versionToken: 'v1',
          ),
        ],
      ),
    ];
    adapter.chapterBodies['01.md'] = '# 第一章\n\n初始正文。';

    int? activeBookId;
    final service = BookSourceSyncService(
      adapters: {BookSourceType.github: adapter},
      bookDao: bookDao,
      bookService: bookService,
      store: store,
      isBookActive: (id) => id == activeBookId,
    );

    final initial = await service.syncSource(config);
    final bookId = initial.outcomes.single.bookId;
    activeBookId = bookId;

    // 远端新增第二章
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-active',
        sourceType: BookSourceType.github,
        sourceKey: sourceKey,
        title: '正在看的书',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: '01.md',
            fallbackTitle: '第一章',
            versionToken: 'v1',
          ),
          RemoteChapterRef(
            path: '02.md',
            fallbackTitle: '第二章',
            versionToken: 'v2',
          ),
        ],
      ),
    ];
    adapter.chapterBodies['02.md'] = '# 第二章\n\n新增正文。';

    // 默认调用必须拦截正在阅读的书，避免后台悄悄替换章节导致阅读器崩溃
    await expectLater(
      () => service.syncLocalBookById(bookId),
      throwsA(
        isA<BookSourceException>().having(
          (e) => e.message,
          'message',
          contains('正在阅读'),
        ),
      ),
    );
    expect((await bookDao.getChapterSummariesForBook(bookId)).length, 1);

    // 阅读器内用户主动追更传入 allowActiveBook: true 后正常拉取
    final allowed = await service.syncLocalBookById(
      bookId,
      allowActiveBook: true,
    );
    expect(allowed, isNotNull);
    expect(allowed!.updated, isTrue);
    expect(allowed.addedChapters, 1);
    expect((await bookDao.getChapterSummariesForBook(bookId)).length, 2);
  });

  test('syncLocalBookById 通过书名回退匹配变更后的 sourceKey 时原地更新且不产生重复书籍',
      () async {
    final store = BookSourceStore(prefs);
    final adapter = _FakeAdapter(BookSourceType.github);
    const config = BookSourceConfig(
      id: 'gh-rename',
      type: BookSourceType.github,
      name: '分支变更仓库',
      url: 'owner/rename-repo',
    );
    await store.saveConfigs([config]);

    const oldKey = 'gh|owner/rename-repo|master||迁徙之书';
    const newKey = 'gh|owner/rename-repo|main||迁徙之书';
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-rename',
        sourceType: BookSourceType.github,
        sourceKey: oldKey,
        title: '迁徙之书',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: '01.md',
            fallbackTitle: '第一章',
            versionToken: 'v1',
          ),
        ],
      ),
    ];
    adapter.chapterBodies['01.md'] = '# 第一章\n\n旧分支内容。';

    final service = BookSourceSyncService(
      adapters: {BookSourceType.github: adapter},
      bookDao: bookDao,
      bookService: bookService,
      store: store,
    );
    final first = await service.syncSource(config);
    final bookId = first.outcomes.single.bookId;

    // 远端切换默认分支导致 sourceKey 变化，但书名一致且新增第 2 章
    adapter.books = const [
      RemoteBookItem(
        sourceId: 'gh-rename',
        sourceType: BookSourceType.github,
        sourceKey: newKey,
        title: '迁徙之书',
        kind: RemoteBookKind.structuredChapters,
        chapters: [
          RemoteChapterRef(
            path: '01.md',
            fallbackTitle: '第一章',
            versionToken: 'v1',
          ),
          RemoteChapterRef(
            path: '02.md',
            fallbackTitle: '第二章',
            versionToken: 'v2',
          ),
        ],
      ),
    ];
    adapter.chapterBodies['02.md'] = '# 第二章\n\n新分支新增章。';

    final outcome = await service.syncLocalBookById(bookId);
    expect(outcome, isNotNull);
    expect(outcome!.bookId, bookId);
    expect(outcome.updated, isTrue);

    final allBooks = await bookDao.getAllBooks();
    expect(allBooks, hasLength(1));
    expect((await bookDao.getChapterSummariesForBook(bookId)).length, 2);
    final states = store.loadAllBookStates();
    expect(states.containsKey(oldKey), isFalse);
    expect(states[newKey]?.bookId, bookId);
  });
}
