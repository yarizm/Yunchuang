import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/database/daos/note_dao.dart';
import 'package:yunchuang/database/daos/progress_dao.dart';
import 'package:yunchuang/services/reading_state_sync_service.dart';
import 'package:yunchuang/services/webdav_service.dart';

class _MemoryWebDavService implements WebDavService {
  final Map<String, String> files = {};

  @override
  Future<String?> readTextFile(WebDavConfig config, String name) async {
    return files[name];
  }

  @override
  Future<void> writeTextFile(
    WebDavConfig config,
    String name,
    String content, {
    String contentType = 'application/json; charset=utf-8',
  }) async {
    files[name] = content;
  }

  @override
  Future<void> ensureRemoteDir(WebDavConfig config) async {}

  @override
  Future<void> testConnection(WebDavConfig config) async {}

  @override
  Future<List<WebDavEntry>> listBackups(WebDavConfig config) async => const [];

  @override
  Future<WebDavEntry> uploadBackup(WebDavConfig config, String localPath) =>
      throw UnimplementedError();

  @override
  Future<String> downloadBackup(
    WebDavConfig config,
    String name,
    String targetPath,
  ) =>
      throw UnimplementedError();
}

const _config = WebDavConfig(
  baseUrl: 'https://dav.example.com/dav',
  username: 'reader',
  password: 'secret',
);

Future<({int bookId, List<int> chapterIds})> _seedBook(
  AppDatabase db, {
  required String title,
  String? fileHash,
  String filePath = '',
}) async {
  final bookId = await db.into(db.books).insert(
        BooksCompanion.insert(
          title: title,
          filePath: filePath,
          format: 'txt',
          fileSize: 100,
          fileHash: Value(fileHash),
        ),
      );
  final ch0 = await db.into(db.chapters).insert(
        ChaptersCompanion.insert(
          bookId: bookId,
          title: '第一章',
          contentIndex: 0,
          sortOrder: 0,
        ),
      );
  final ch1 = await db.into(db.chapters).insert(
        ChaptersCompanion.insert(
          bookId: bookId,
          title: '第二章',
          contentIndex: 1,
          sortOrder: 1,
        ),
      );
  return (bookId: bookId, chapterIds: [ch0, ch1]);
}

void main() {
  const sharedHash =
      'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';

  late _MemoryWebDavService webDav;
  late AppDatabase dbA;
  late AppDatabase dbB;

  setUpAll(() {
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  });

  setUp(() {
    webDav = _MemoryWebDavService();
    dbA = AppDatabase.connect(NativeDatabase.memory());
    dbB = AppDatabase.connect(NativeDatabase.memory());
  });

  tearDown(() async {
    await dbA.close();
    await dbB.close();
  });

  ReadingStateSyncService syncFor(AppDatabase db) => ReadingStateSyncService(
        webDav: webDav,
        bookDao: BookDao(db),
        progressDao: ProgressDao(db),
        noteDao: NoteDao(db),
        now: () => DateTime.utc(2026, 12, 25, 2, 0),
      );

  test('两台设备通过 fileHash 双向合并进度、累计时长与划线升级为笔记，不产生重复', () async {
    final a = await _seedBook(dbA, title: '红楼梦', fileHash: sharedHash);
    final b = await _seedBook(dbB, title: '红楼梦', fileHash: sharedHash);

    final t1 = DateTime.utc(2026, 12, 25, 1, 0);
    final t2 = DateTime.utc(2026, 12, 25, 1, 30);

    // 设备 A：读到第一章 0.4，累计 600 秒，有一条纯划线 + 一条书签
    await ProgressDao(dbA).saveProgress(
      bookId: a.bookId,
      chapterId: a.chapterIds[0],
      positionInChapter: 0.4,
      percentage: 0.2,
      totalReadingSeconds: 600,
      lastReadAt: t1,
    );
    await NoteDao(dbA).insertNote(
      NotesCompanion(
        bookId: Value(a.bookId),
        chapterId: Value(a.chapterIds[0]),
        type: const Value('highlight'),
        selectedText: const Value('满纸荒唐言'),
        content: const Value(''),
        positionStart: const Value(10),
        positionEnd: const Value(15),
        createdAt: Value(t1),
        updatedAt: Value(t1),
      ),
    );
    await NoteDao(dbA).insertNote(
      NotesCompanion(
        bookId: Value(a.bookId),
        chapterId: Value(a.chapterIds[0]),
        type: const Value('bookmark'),
        positionStart: const Value(4000),
        createdAt: Value(t1),
        updatedAt: Value(t1),
      ),
    );

    // 设备 A 首次推送（远端 404 -> 初始化 reading_state.json）
    final firstPush = await syncFor(dbA).sync(_config);
    expect(firstPush.matchedBooks, 1);
    expect(firstPush.progressUpdated, 0);
    expect(webDav.files[ReadingStateSyncService.remoteFileName], isNotNull);

    // 设备 B：晚 30 分钟读到第二章 0.75，累计时长 300 秒（比 A 少），且把同一划线升级成了带批注笔记
    await ProgressDao(dbB).saveProgress(
      bookId: b.bookId,
      chapterId: b.chapterIds[1],
      positionInChapter: 0.75,
      percentage: 0.875,
      totalReadingSeconds: 300,
      lastReadAt: t2,
    );
    await NoteDao(dbB).insertNote(
      NotesCompanion(
        bookId: Value(b.bookId),
        chapterId: Value(b.chapterIds[0]),
        type: const Value('note'),
        selectedText: const Value('满纸荒唐言'),
        content: const Value('开篇定调'),
        positionStart: const Value(10),
        positionEnd: const Value(15),
        createdAt: Value(t1),
        updatedAt: Value(t2),
      ),
    );

    // 设备 B 同步：进度位置保留 B（更晚），累计秒数合并成 max(300, 600) = 600，并导入 A 的书签
    final syncB = await syncFor(dbB).sync(_config);
    expect(syncB.progressUpdated, 1);
    expect(syncB.notesImported, 1);
    expect(syncB.notesUpdated, 0);

    final progressB = (await ProgressDao(dbB).getProgress(b.bookId))!;
    expect(progressB.chapterId, b.chapterIds[1]);
    expect(progressB.positionInChapter, closeTo(0.75, 1e-6));
    expect(progressB.totalReadingSeconds, 600);

    // 设备 A 再次同步：拉取 B 更晚的第二章进度，并把本地纯划线升级为带批注的 note（不重复插入）
    final syncA = await syncFor(dbA).sync(_config);
    expect(syncA.progressUpdated, 1);
    expect(syncA.notesImported, 0);
    expect(syncA.notesUpdated, 1);

    final progressA = (await ProgressDao(dbA).getProgress(a.bookId))!;
    expect(progressA.chapterId, a.chapterIds[1]);
    expect(progressA.positionInChapter, closeTo(0.75, 1e-6));
    expect(progressA.totalReadingSeconds, 600);

    final notesA = await NoteDao(dbA).getNotesForBook(a.bookId);
    expect(notesA, hasLength(2));
    final upgraded = notesA.singleWhere((n) => n.type != 'bookmark');
    expect(upgraded.type, 'note');
    expect(upgraded.content, '开篇定调');

    // 幂等验证：再次同步无任何冗余变更
    final repeatSync = await syncFor(dbA).sync(_config);
    expect(repeatSync.progressUpdated, 0);
    expect(repeatSync.notesImported, 0);
    expect(repeatSync.notesUpdated, 0);
  });

  test('同步保留仅存在于远端其他设备的书籍，并为缺少 fileHash 的本地书补算校验和', () async {
    final tempDir = await Directory.systemTemp.createTemp('sync_hash_');
    addTearDown(() => tempDir.deleteSync(recursive: true));
    final bookFile = File('${tempDir.path}/local.txt')
      ..writeAsStringSync('本地书籍内容');

    const remoteOnlyHash =
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
    webDav.files[ReadingStateSyncService.remoteFileName] = jsonEncode({
      'version': 1,
      'updatedAt': '2026-12-25T00:00:00Z',
      'books': {
        remoteOnlyHash: {
          'title': '另一台设备的书',
          'notes': [],
        },
      },
    });

    final local = await _seedBook(
      dbA,
      title: '未算哈希的书',
      fileHash: null,
      filePath: bookFile.path,
    );

    final result = await syncFor(dbA).sync(_config);
    expect(result.matchedBooks, 1);
    expect(result.totalRemoteBooks, 2);

    final updatedBook = (await BookDao(dbA).getBookById(local.bookId))!;
    expect(updatedBook.fileHash, isNotNull);
    expect(updatedBook.fileHash, hasLength(64));

    final uploaded = jsonDecode(
      webDav.files[ReadingStateSyncService.remoteFileName]!,
    ) as Map<String, dynamic>;
    final booksMap = uploaded['books'] as Map<String, dynamic>;
    expect(booksMap.containsKey(remoteOnlyHash), isTrue);
    expect(booksMap.containsKey(updatedBook.fileHash), isTrue);
  });

  test('远端进度文件版本过高时拒绝覆盖并给出明确提示', () async {
    webDav.files[ReadingStateSyncService.remoteFileName] = jsonEncode({
      'version': 99,
      'books': {},
    });

    await expectLater(
      syncFor(dbA).sync(_config),
      throwsA(
        isA<WebDavException>().having(
          (e) => e.message,
          'message',
          contains('版本过新'),
        ),
      ),
    );
  });

  test('同章多条无选区独立笔记不发生指纹冲突且跨端完整同步', () async {
    const hash =
        'cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc';
    final a = await _seedBook(dbA, title: '随笔集', fileHash: hash);
    final b = await _seedBook(dbB, title: '随笔集', fileHash: hash);

    await NoteDao(dbA).insertNote(
      NotesCompanion(
        bookId: Value(a.bookId),
        chapterId: Value(a.chapterIds[0]),
        type: const Value('note'),
        content: const Value('第一条独立想法'),
        createdAt: Value(DateTime.utc(2026, 12, 25, 8, 0, 1)),
        updatedAt: Value(DateTime.utc(2026, 12, 25, 8, 0, 1)),
      ),
    );
    await NoteDao(dbA).insertNote(
      NotesCompanion(
        bookId: Value(a.bookId),
        chapterId: Value(a.chapterIds[0]),
        type: const Value('note'),
        content: const Value('第二条独立想法'),
        createdAt: Value(DateTime.utc(2026, 12, 25, 8, 0, 2)),
        updatedAt: Value(DateTime.utc(2026, 12, 25, 8, 0, 2)),
      ),
    );

    await syncFor(dbA).sync(_config);
    final syncB = await syncFor(dbB).sync(_config);

    expect(syncB.notesImported, 2);
    final notesB = await NoteDao(dbB).getNotesForBook(b.bookId);
    expect(
      notesB.map((n) => n.content).toSet(),
      {'第一条独立想法', '第二条独立想法'},
    );
  });

  test('远端亚秒级时间戳归一化至整秒且远端重复键不会重复入库', () async {
    const hash =
        'dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd';
    final a = await _seedBook(dbA, title: '时间精度测试', fileHash: hash);

    webDav.files[ReadingStateSyncService.remoteFileName] = jsonEncode({
      'version': 1,
      'updatedAt': '2026-12-25T10:00:00.789Z',
      'books': {
        hash: {
          'title': '时间精度测试',
          'progress': {
            'chapterSortOrder': 1,
            'chapterTitle': '第二章',
            'positionInChapter': 0.5,
            'percentage': 0.75,
            'totalReadingSeconds': 300,
            'lastReadAt': '2026-12-25T10:00:00.650Z',
          },
          'notes': [
            {
              'key': 'dup-key',
              'type': 'note',
              'chapterSortOrder': 0,
              'chapterTitle': '第一章',
              'selectedText': '引文',
              'content': '旧版本',
              'positionStart': 0,
              'positionEnd': 2,
              'createdAt': '2026-12-25T09:00:00.250Z',
              'updatedAt': '2026-12-25T09:00:00.250Z',
            },
            {
              'key': 'dup-key',
              'type': 'note',
              'chapterSortOrder': 0,
              'chapterTitle': '第一章',
              'selectedText': '引文',
              'content': '新版本',
              'positionStart': 0,
              'positionEnd': 2,
              'createdAt': '2026-12-25T09:00:00.250Z',
              'updatedAt': '2026-12-25T09:05:00.900Z',
            },
          ],
        },
      },
    });

    final first = await syncFor(dbA).sync(_config);
    expect(first.progressUpdated, 1);
    expect(first.notesImported, 1);

    final notesA = await NoteDao(dbA).getNotesForBook(a.bookId);
    expect(notesA, hasLength(1));
    expect(notesA.single.content, '新版本');

    // 再次同步必须完全幂等，不能因为 .650Z / .900Z 截断为整秒而反复判定远端更新
    final second = await syncFor(dbA).sync(_config);
    expect(second.progressUpdated, 0);
    expect(second.notesImported, 0);
    expect(second.notesUpdated, 0);
  });
}
