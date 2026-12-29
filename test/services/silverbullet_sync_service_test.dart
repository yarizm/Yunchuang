import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/database/daos/note_dao.dart';
import 'package:yunchuang/database/daos/progress_dao.dart';
import 'package:yunchuang/services/book_service.dart';
import 'package:yunchuang/services/silverbullet_service.dart';
import 'package:yunchuang/services/silverbullet_sync_service.dart';

class _FakeSilverBulletService implements SilverBulletService {
  List<SilverBulletFileEntry> files;
  Map<String, String> contents;
  Object? failWith;
  final List<String> downloadedPaths = [];

  _FakeSilverBulletService({
    required this.files,
    required this.contents,
    this.failWith,
  });

  @override
  Future<List<SilverBulletFileEntry>> listFiles(
    SilverBulletConfig config,
  ) async {
    if (failWith != null) throw failWith!;
    return files;
  }

  @override
  Future<List<SilverBulletRemoteBook>> listRemoteBooks(
    SilverBulletConfig config,
  ) async {
    final all = await listFiles(config);
    return SilverBulletService.groupSilverBulletBooks(all);
  }

  @override
  Future<List<SilverBulletRemoteBook>> testConnection(
    SilverBulletConfig config,
  ) =>
      listRemoteBooks(config);

  @override
  Future<String> readFile(
    SilverBulletConfig config,
    String remotePath,
  ) async {
    if (failWith != null) throw failWith!;
    downloadedPaths.add(remotePath);
    return contents[remotePath] ?? '';
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late AppDatabase db;
  late BookDao bookDao;
  late ProgressDao progressDao;
  late NoteDao noteDao;
  late BookService bookService;
  late SharedPreferences prefs;
  late SilverBulletSyncStateStore store;

  const config = SilverBulletConfig(
    baseUrl: 'https://notes.example.com',
    token: 'test-token',
  );

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('sb_sync_test');
    db = AppDatabase.connect(NativeDatabase.memory());
    bookDao = BookDao(db);
    progressDao = ProgressDao(db);
    noteDao = NoteDao(db);
    bookService = BookService(bookDao, appDirectoryProvider: () async => tempDir);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    store = SilverBulletSyncStateStore(prefs);
  });

  tearDown(() async {
    await db.close();
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('首次全量拉取、二次零下载跳过、增量更新仅拉取变更章并保留进度与笔记', () async {
    final remote = _FakeSilverBulletService(
      files: const [
        SilverBulletFileEntry(
          name: '藏书塔/01 第一章 长桌.md',
          lastModified: 1000,
          size: 100,
        ),
        SilverBulletFileEntry(
          name: '藏书塔/02 第二章 助手.md',
          lastModified: 1000,
          size: 120,
        ),
      ],
      contents: {
        '藏书塔/01 第一章 长桌.md': '# 第一章 长桌\n\n塔里的书架是木匠打的，排得整整齐齐。',
        '藏书塔/02 第二章 助手.md': '# 第二章 助手\n\n前厅摆着一张木椅子。',
      },
    );
    final syncService = SilverBulletSyncService(
      service: remote,
      bookService: bookService,
      bookDao: bookDao,
      store: store,
    );

    // 1. 首次同步：拉取两章并入库
    final first = await syncService.syncAll(config);
    expect(first.importedCount, 1);
    expect(first.updatedCount, 0);
    expect(first.downloadedChapters, 2);
    expect(remote.downloadedPaths, hasLength(2));

    final books = await bookService.getAllBooks();
    expect(books, hasLength(1));
    final book = books.single;
    expect(book.title, '藏书塔');
    expect(book.format, 'txt');
    expect(File(book.filePath).existsSync(), isTrue);

    final chaptersV1 = await bookDao.getChapterSummariesForBook(book.id);
    expect(chaptersV1.map((c) => c.title).toList(), ['第一章 长桌', '第二章 助手']);

    // 在第一章记下阅读进度与笔记，验证后续更新章节后仍挂在第一章正确位置。
    await progressDao.saveProgress(
      bookId: book.id,
      chapterId: chaptersV1.first.id,
      positionInChapter: 0.5,
    );
    const quote = '塔里的书架是木匠打的';
    await noteDao.insertNote(
      NotesCompanion(
        bookId: Value(book.id),
        chapterId: Value(chaptersV1.first.id),
        type: const Value('highlight'),
        selectedText: const Value(quote),
        positionStart: const Value(0),
        positionEnd: const Value(quote.length),
      ),
    );

    // 2. 再次同步（无变化）：0 网络章节下载
    remote.downloadedPaths.clear();
    final second = await syncService.syncAll(config);
    expect(second.hasLocalChanges, isFalse);
    expect(second.unchangedCount, 1);
    expect(second.downloadedChapters, 0);
    expect(remote.downloadedPaths, isEmpty);

    // 3. 远端改动第二章并新增第三章：只下载这 2 章，第一章直接复用本地正文
    remote.files = const [
      SilverBulletFileEntry(
        name: '藏书塔/01 第一章 长桌.md',
        lastModified: 1000,
        size: 100,
      ),
      SilverBulletFileEntry(
        name: '藏书塔/02 第二章 助手.md',
        lastModified: 2000,
        size: 140,
      ),
      SilverBulletFileEntry(
        name: '藏书塔/03 第三章 看塔顶的.md',
        lastModified: 3000,
        size: 160,
      ),
    ];
    remote.contents['藏书塔/02 第二章 助手.md'] = '# 第二章 助手\n\n前厅摆着一张修好的木椅子。';
    remote.contents['藏书塔/03 第三章 看塔顶的.md'] = '# 第三章 看塔顶的\n\n塔顶有一口大钟。';

    final overviewsBefore = await syncService.inspectRemoteBooks(config);
    expect(overviewsBefore.single.status, SilverBulletBookStatus.hasUpdates);
    expect(overviewsBefore.single.addedChapters, 1);
    expect(overviewsBefore.single.modifiedChapters, 1);

    remote.downloadedPaths.clear();
    final third = await syncService.syncAll(config);
    expect(third.importedCount, 0);
    expect(third.updatedCount, 1);
    expect(third.downloadedChapters, 2);
    expect(
      remote.downloadedPaths,
      unorderedEquals([
        '藏书塔/02 第二章 助手.md',
        '藏书塔/03 第三章 看塔顶的.md',
      ]),
    );

    final chaptersV2 = await bookDao.getChapterSummariesForBook(book.id);
    expect(
      chaptersV2.map((c) => c.title).toList(),
      ['第一章 长桌', '第二章 助手', '第三章 看塔顶的'],
    );
    expect(
      await bookDao.getChapterContent(chaptersV2[0].id),
      '塔里的书架是木匠打的，排得整整齐齐。',
    );
    expect(
      await bookDao.getChapterContent(chaptersV2[1].id),
      '前厅摆着一张修好的木椅子。',
    );

    // 验证阅读进度与笔记已自动挂回新第一章
    final relocatedProgress = await bookDao.getProgress(book.id);
    expect(relocatedProgress?.chapterId, chaptersV2[0].id);
    final relocatedNotes = await noteDao.getNotesForBook(book.id);
    expect(relocatedNotes.single.chapterId, chaptersV2[0].id);
    expect(relocatedNotes.single.positionStart, 0);
  });

  test('本地删书后自动同步不拉回，但仍会自动拉取远端新书；手动可重新拉取', () async {
    final remote = _FakeSilverBulletService(
      files: const [
        SilverBulletFileEntry(
          name: '旧书/01 第一章.md',
          lastModified: 1000,
          size: 20,
        ),
      ],
      contents: {
        '旧书/01 第一章.md': '# 第一章\n\n旧书正文。',
      },
    );
    final syncService = SilverBulletSyncService(
      service: remote,
      bookService: bookService,
      bookDao: bookDao,
      store: store,
    );

    await syncService.syncAll(config);
    final oldBook = (await bookService.getAllBooks()).single;
    await bookService.deleteBook(oldBook.id);

    // 站点新增一本新书
    remote.files = const [
      SilverBulletFileEntry(
        name: '旧书/01 第一章.md',
        lastModified: 1000,
        size: 20,
      ),
      SilverBulletFileEntry(
        name: '新书/01 序章.md',
        lastModified: 2000,
        size: 30,
      ),
    ];
    remote.contents['新书/01 序章.md'] = '# 序章\n\n新书正文。';

    final overviews = await syncService.inspectRemoteBooks(config);
    final byTitle = {for (final o in overviews) o.remoteBook.title: o};
    expect(byTitle['旧书']!.status, SilverBulletBookStatus.locallyDeleted);
    expect(byTitle['新书']!.status, SilverBulletBookStatus.notImported);

    final autoResult = await syncService.syncAll(config, autoMode: true);
    expect(autoResult.skippedDeletedCount, 1);
    expect(autoResult.importedCount, 1);
    final afterAuto = await bookService.getAllBooks();
    expect(afterAuto.map((b) => b.title).toList(), ['新书']);

    // 手动重新拉取被删过的旧书
    final reimport = await syncService.syncBook(
      config,
      byTitle['旧书']!.remoteBook,
      allowReimportDeleted: true,
    );
    expect(reimport.outcome, SilverBulletBookSyncOutcome.imported);
    final afterManual = await bookService.getAllBooks();
    expect(afterManual.map((b) => b.title).toSet(), {'旧书', '新书'});
  });

  test('AutoSilverBulletSyncService 在关闭或网络异常时不抛错', () async {
    final remote = _FakeSilverBulletService(
      files: const [],
      contents: const {},
      failWith: const SilverBulletException('网络不可达'),
    );
    final syncService = SilverBulletSyncService(
      service: remote,
      bookService: bookService,
      bookDao: bookDao,
      store: store,
    );
    final auto = AutoSilverBulletSyncService(
      store: store,
      syncService: syncService,
    );

    expect(await auto.syncIfEnabled(config), isNull);

    await auto.setEnabled(false);
    expect(auto.enabled, isFalse);
    expect(await auto.syncIfEnabled(config), isNull);
  });
}
