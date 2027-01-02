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
  Set<String> failingPaths;
  Duration? readDelay;
  final List<String> downloadedPaths = [];

  _FakeSilverBulletService({
    required this.files,
    required this.contents,
    this.failingPaths = const {},
    this.readDelay,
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
  Future<void> writeFile(
    SilverBulletConfig config,
    String remotePath,
    String content,
  ) async {
    if (failWith != null) throw failWith!;
    contents[remotePath] = content;
  }

  @override
  Future<String> readFile(
    SilverBulletConfig config,
    String remotePath,
  ) async {
    if (failWith != null) throw failWith!;
    if (readDelay != null) await Future<void>.delayed(readDelay!);
    if (failingPaths.contains(remotePath)) {
      throw const SilverBulletException('目标资源不存在（HTTP 404）', statusCode: 404);
    }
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

  test('首次拉取、零下载跳过、正文原地修订仍精准重定位笔记，且新增章节会重算全书进度', () async {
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

    // 1. 首次同步
    final first = await syncService.syncAll(config);
    expect(first.importedCount, 1);
    expect(first.downloadedChapters, 2);

    final book = (await bookService.getAllBooks()).single;
    final chaptersV1 = await bookDao.getChapterSummariesForBook(book.id);
    expect(chaptersV1.map((c) => c.title).toList(), ['第一章 长桌', '第二章 助手']);

    // 在第二章末尾标为已读完（percentage == 1.0），并在第一章划一条高亮笔记。
    await progressDao.saveProgress(
      bookId: book.id,
      chapterId: chaptersV1[1].id,
      positionInChapter: 1.0,
      percentage: 1.0,
    );
    const quote = '塔里的书架是木匠打的';
    await noteDao.insertNote(
      NotesCompanion(
        bookId: Value(book.id),
        chapterId: Value(chaptersV1[0].id),
        type: const Value('highlight'),
        selectedText: const Value(quote),
        positionStart: const Value(0),
        positionEnd: const Value(quote.length),
      ),
    );

    // 2. 无变化跳过
    remote.downloadedPaths.clear();
    final second = await syncService.syncAll(config);
    expect(second.hasLocalChanges, isFalse);
    expect(remote.downloadedPaths, isEmpty);

    // 3. 仅原地修改第一章开头（在原高亮前插入一段新文字，不改章数和标题）
    const insertedPrefix = '学院初建那年冬天，窗外风很冷。\n\n';
    remote.files = const [
      SilverBulletFileEntry(
        name: '藏书塔/01 第一章 长桌.md',
        lastModified: 1500,
        size: 160,
      ),
      SilverBulletFileEntry(
        name: '藏书塔/02 第二章 助手.md',
        lastModified: 1000,
        size: 120,
      ),
    ];
    remote.contents['藏书塔/01 第一章 长桌.md'] =
        '# 第一章 长桌\n\n$insertedPrefix塔里的书架是木匠打的，排得整整齐齐。';

    remote.downloadedPaths.clear();
    final editOnly = await syncService.syncAll(config);
    expect(editOnly.updatedCount, 1);
    expect(remote.downloadedPaths, ['藏书塔/01 第一章 长桌.md']);

    final chaptersV2 = await bookDao.getChapterSummariesForBook(book.id);
    final editedNotes = await noteDao.getNotesForBook(book.id);
    expect(editedNotes.single.chapterId, chaptersV2[0].id);
    expect(editedNotes.single.positionStart, insertedPrefix.length);
    expect(
      editedNotes.single.positionEnd,
      insertedPrefix.length + quote.length,
    );

    // 4. 追加第三章：原先已读完的 100% 进度应按 3 章重算回 < 1.0
    remote.files = const [
      SilverBulletFileEntry(
        name: '藏书塔/01 第一章 长桌.md',
        lastModified: 1500,
        size: 160,
      ),
      SilverBulletFileEntry(
        name: '藏书塔/02 第二章 助手.md',
        lastModified: 1000,
        size: 120,
      ),
      SilverBulletFileEntry(
        name: '藏书塔/03 第三章 看塔顶的.md',
        lastModified: 3000,
        size: 160,
      ),
    ];
    remote.contents['藏书塔/03 第三章 看塔顶的.md'] = '# 第三章 看塔顶的\n\n塔顶有一口大钟。';

    remote.downloadedPaths.clear();
    final appended = await syncService.syncAll(config);
    expect(appended.updatedCount, 1);
    expect(remote.downloadedPaths, ['藏书塔/03 第三章 看塔顶的.md']);

    final progressAfterAppend = await bookDao.getProgress(book.id);
    expect(progressAfterAppend!.percentage, lessThan(1.0));
    expect(progressAfterAppend.positionInChapter, inInclusiveRange(0.0, 1.0));
  });

  test('并发触发启动自动同步与手动同步时串行执行，不会产生重复书籍', () async {
    final remote = _FakeSilverBulletService(
      readDelay: const Duration(milliseconds: 20),
      files: const [
        SilverBulletFileEntry(
          name: '夏莉尔番外/01 第一章.md',
          lastModified: 1000,
          size: 40,
        ),
      ],
      contents: {
        '夏莉尔番外/01 第一章.md': '# 第一章\n\n旧石渠出了怪事。',
      },
    );
    final syncService = SilverBulletSyncService(
      service: remote,
      bookService: bookService,
      bookDao: bookDao,
      store: store,
    );

    final results = await Future.wait([
      syncService.syncAll(config, autoMode: true),
      syncService.syncAll(config, autoMode: false),
    ]);

    final books = await bookService.getAllBooks();
    expect(books, hasLength(1));
    expect(results[0].importedCount + results[1].importedCount, 1);
  });

  test('自动同步避让正在阅读页打开的书籍，备份恢复清空同步状态后按校验和自动重新关联不重复', () async {
    int? activeBookId;
    final remote = _FakeSilverBulletService(
      files: const [
        SilverBulletFileEntry(
          name: '连载/01 第一章.md',
          lastModified: 1000,
          size: 30,
        ),
      ],
      contents: {
        '连载/01 第一章.md': '# 第一章\n\n初始正文。',
      },
    );
    final syncService = SilverBulletSyncService(
      service: remote,
      bookService: bookService,
      bookDao: bookDao,
      store: store,
      activeBookIdProvider: () => activeBookId,
    );

    await syncService.syncAll(config);
    final book = (await bookService.getAllBooks()).single;

    // 模拟备份恢复后清空了同步映射，但数据库里保留了原书：再同步不应重复建书。
    await store.clearAll();
    final relinked = await syncService.syncAll(config);
    expect(relinked.importedCount, 1);
    expect(await bookService.getAllBooks(), hasLength(1));

    // 正在阅读这本书时，后台 autoMode 更新应安全跳过，不替换章节。
    activeBookId = book.id;
    remote.files = const [
      SilverBulletFileEntry(
        name: '连载/01 第一章.md',
        lastModified: 1000,
        size: 30,
      ),
      SilverBulletFileEntry(
        name: '连载/02 第二章.md',
        lastModified: 2000,
        size: 40,
      ),
    ];
    remote.contents['连载/02 第二章.md'] = '# 第二章\n\n新章节。';

    final skipped = await syncService.syncAll(config, autoMode: true);
    expect(skipped.skippedReadingCount, 1);
    expect(skipped.updatedCount, 0);
    expect(await bookDao.getChapterSummariesForBook(book.id), hasLength(1));

    // 退出阅读页后，再次自动同步成功拉取新章节。
    activeBookId = null;
    final updated = await syncService.syncAll(config, autoMode: true);
    expect(updated.updatedCount, 1);
    expect(await bookDao.getChapterSummariesForBook(book.id), hasLength(2));
  });

  test('本地删书后自动同步不拉回，单本 404 不阻断其余书籍同步，超长标题安全截断', () async {
    final longHeading = '# ${'很长的标题' * 150}\n\n正文。';
    final remote = _FakeSilverBulletService(
      files: const [
        SilverBulletFileEntry(
          name: '坏书/01.md',
          lastModified: 1000,
          size: 20,
        ),
        SilverBulletFileEntry(
          name: '好书/01 第一章.md',
          lastModified: 1000,
          size: 20,
        ),
      ],
      contents: {
        '好书/01 第一章.md': longHeading,
      },
      failingPaths: const {'坏书/01.md'},
    );
    final syncService = SilverBulletSyncService(
      service: remote,
      bookService: bookService,
      bookDao: bookDao,
      store: store,
    );

    final result = await syncService.syncAll(config);
    expect(result.importedCount, 1);
    expect(result.failedBooks, ['坏书']);

    final goodBook = (await bookService.getAllBooks()).single;
    expect(goodBook.title, '好书');
    await bookService.deleteBook(goodBook.id);

    remote.failingPaths = const {};
    remote.contents['坏书/01.md'] = '# 序章\n\n恢复了。';
    final autoResult = await syncService.syncAll(config, autoMode: true);
    expect(autoResult.skippedDeletedCount, 1);
    expect(autoResult.importedCount, 1);
    expect(
      (await bookService.getAllBooks()).map((b) => b.title).toList(),
      ['坏书'],
    );
  });

  test('AutoSilverBulletSyncService 在关闭或网络异常时不抛错，且关闭自动导入新书时文案准确', () async {
    final remote = _FakeSilverBulletService(
      files: const [
        SilverBulletFileEntry(name: '未导入书/01.md', lastModified: 1, size: 10),
      ],
      contents: const {'未导入书/01.md': '# 第一章\n\n内容。'},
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

    await auto.setAutoImportNewEnabled(false);
    final skippedNew = await auto.syncIfEnabled(config);
    expect(skippedNew?.hasLocalChanges, isFalse);
    expect(skippedNew?.summary, '已是最新，无需更新');

    remote.failWith = const SilverBulletException('网络不可达', isFatalForBatch: true);
    expect(await auto.syncIfEnabled(config), isNull);

    await auto.setEnabled(false);
    expect(auto.enabled, isFalse);
    expect(await auto.syncIfEnabled(config), isNull);
  });
}
