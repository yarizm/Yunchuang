import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/database/daos/note_dao.dart';
import 'package:yunchuang/database/daos/progress_dao.dart';
import 'package:yunchuang/pages/reader/reader_highlights.dart';
import 'package:yunchuang/pages/reader/reader_overlays.dart';
import 'package:yunchuang/services/custom_font_service.dart';
import 'package:yunchuang/services/note_service.dart';
import 'package:yunchuang/services/reading_state_sync_service.dart';
import 'package:yunchuang/services/webdav_service.dart';
import 'package:yunchuang/utils/font_utils.dart';

class _InMemoryWebDav extends WebDavService {
  _InMemoryWebDav() : super(Dio());

  final Map<String, String> files = {};
  int writeCount = 0;
  bool throwOnRead = false;
  Completer<void>? writeGate;

  @override
  Future<String?> readTextFile(WebDavConfig config, String fileName) async {
    if (throwOnRead) {
      throw const WebDavException('network offline');
    }
    return files[fileName];
  }

  @override
  Future<void> writeTextFile(
    WebDavConfig config,
    String fileName,
    String content, {
    String contentType = 'application/json; charset=utf-8',
  }) async {
    if (writeGate != null) {
      await writeGate!.future;
    }
    writeCount++;
    files[fileName] = content;
  }
}

Future<({int bookId, int chapterId})> _seedBook(
  AppDatabase db, {
  required String hash,
}) async {
  final bookId = await db.into(db.books).insert(
        BooksCompanion.insert(
          title: '三体',
          filePath: '/tmp/santi.txt',
          format: 'txt',
          fileSize: 100,
          fileHash: Value(hash),
        ),
      );
  final chapterId = await db.into(db.chapters).insert(
        ChaptersCompanion.insert(
          bookId: bookId,
          title: '第一章',
          contentIndex: 0,
          sortOrder: 0,
          content: const Value('给岁月以文明，而不是给文明以岁月。'),
        ),
      );
  return (bookId: bookId, chapterId: chapterId);
}

void main() {
  group('Multi-color highlights', () {
    test('persists highlight color in DB v21 and resolves distinct layers',
        () async {
      final db = AppDatabase.connect(NativeDatabase.memory());
      addTearDown(db.close);
      final seeded = await _seedBook(db, hash: 'a' * 64);
      var clock = DateTime.utc(2026, 12, 25, 8, 0, 0);
      final service = NoteService(NoteDao(db), db, now: () => clock);

      final greenId = await service.createNote(
        bookId: seeded.bookId,
        chapterId: seeded.chapterId,
        type: 'highlight',
        selectedText: '给岁月以文明',
        positionStart: 0,
        positionEnd: 6,
        color: HighlightColor.green.storageValue,
      );
      final created = await service.getNoteById(greenId);
      expect(created?.color, 'green');

      // 只改批注内容时应保留原颜色，并使用注入时钟更新 updatedAt。
      clock = DateTime.utc(2026, 12, 25, 9, 30, 0);
      await service.updateNote(noteId: greenId, content: '名句');
      final withNote = await service.getNoteById(greenId);
      expect(withNote?.type, 'note');
      expect(withNote?.color, 'green');
      expect(withNote?.updatedAt.toUtc(), clock);

      // 切色为蓝色。
      await service.updateNote(
        noteId: greenId,
        color: HighlightColor.blue.storageValue,
      );
      final blueNote = (await service.getNoteById(greenId))!;
      expect(blueNote.color, 'blue');

      final annotations = resolveChapterAnnotations(
        [blueNote],
        seeded.chapterId,
        '给岁月以文明，而不是给文明以岁月。',
      );
      expect(annotations.single.color, HighlightColor.blue);

      final lightLayers = readerAnnotationLayers(
        ColorScheme.fromSeed(seedColor: Colors.brown),
        annotations,
      );
      expect(
        lightLayers.single.underlineColor,
        HighlightColor.blue.lightUnderline,
      );
      final darkLayers = readerAnnotationLayers(
        ColorScheme.fromSeed(
          seedColor: Colors.brown,
          brightness: Brightness.dark,
        ),
        annotations,
      );
      expect(darkLayers.single.underlineColor, HighlightColor.blue.swatch);
    });

    testWidgets('showAnnotationSheet switches highlight color via swatch tap',
        (tester) async {
      final now = DateTime.utc(2026, 12, 25, 10, 0);
      final note = Note(
        id: 1,
        bookId: 1,
        chapterId: 1,
        selectedText: '给岁月以文明',
        content: null,
        pageNumber: null,
        positionStart: 0,
        positionEnd: 6,
        createdAt: now,
        updatedAt: now,
        type: 'highlight',
        color: 'yellow',
      );
      HighlightColor? changedTo;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => ReaderOverlays.showAnnotationSheet(
                  context,
                  note: note,
                  onEdit: () async {},
                  onDelete: () async {},
                  onColorChanged: (color) async => changedTo = color,
                ),
                child: const Text('打开批注'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开批注'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('annotation-color-pink')), findsOneWidget);
      await tester.tap(find.byKey(const Key('annotation-color-pink')));
      await tester.pumpAndSettle();
      expect(changedTo, HighlightColor.pink);
    });
  });

  group('WebDAV tombstone, session, color, and auto sync', () {
    const config = WebDavConfig(
      baseUrl: 'https://dav.example.com/dav',
      username: 'reader',
      password: 'secret',
    );

    test('propagates note deletions, highlight colors, and reading sessions',
        () async {
      final dbA = AppDatabase.connect(NativeDatabase.memory());
      final dbB = AppDatabase.connect(NativeDatabase.memory());
      addTearDown(dbA.close);
      addTearDown(dbB.close);

      final seededA = await _seedBook(dbA, hash: 'b' * 64);
      final seededB = await _seedBook(dbB, hash: 'b' * 64);

      final webDav = _InMemoryWebDav();
      final tombstonesA = ReadingStateTombstoneStore.memory();
      final tombstonesB = ReadingStateTombstoneStore.memory();

      var clock = DateTime.utc(2026, 12, 25, 12, 0, 0);
      final syncA = ReadingStateSyncService(
        webDav: webDav,
        bookDao: BookDao(dbA),
        progressDao: ProgressDao(dbA),
        noteDao: NoteDao(dbA),
        tombstoneStore: tombstonesA,
        now: () => clock,
      );
      final syncB = ReadingStateSyncService(
        webDav: webDav,
        bookDao: BookDao(dbB),
        progressDao: ProgressDao(dbB),
        noteDao: NoteDao(dbB),
        tombstoneStore: tombstonesB,
        now: () => clock,
      );

      // 设备 A 写入彩色划线与阅读日历时长，并同步。
      final noteServiceA = NoteService(
        NoteDao(dbA),
        dbA,
        tombstoneStore: tombstonesA,
        now: () => clock,
      );
      final noteAId = await NoteDao(dbA).insertNote(
        NotesCompanion(
          bookId: Value(seededA.bookId),
          chapterId: Value(seededA.chapterId),
          type: const Value('highlight'),
          selectedText: const Value('给岁月以文明'),
          positionStart: const Value(0),
          positionEnd: const Value(6),
          color: const Value('green'),
          createdAt: Value(clock),
          updatedAt: Value(clock),
        ),
      );
      await ProgressDao(dbA).addSessionSeconds(
        bookId: seededA.bookId,
        date: '2026-12-25',
        seconds: 420,
      );

      await syncA.sync(config);

      // 设备 B 同步：拿到绿色划线与 420 秒当日阅读时长。
      final firstB = await syncB.sync(config);
      expect(firstB.notesImported, 1);
      expect(firstB.sessionsUpdated, 1);
      final notesOnB = await NoteDao(dbB).getNotesForBook(seededB.bookId);
      expect(notesOnB.single.color, 'green');
      final sessionsOnB =
          await ProgressDao(dbB).sessionsForBook(seededB.bookId);
      expect(sessionsOnB['2026-12-25'], 420);

      // 设备 A 在较晚时间删除该划线并同步。
      clock = clock.add(const Duration(minutes: 5));
      await noteServiceA.deleteNote(noteAId);
      // 修正墓碑时间戳到 clock（NoteService 默认用当前墙钟，已在上面之后）。
      await syncA.sync(config);

      // 设备 B 再同步：应同步删除该划线，而不是将其复活！
      final secondB = await syncB.sync(config);
      expect(secondB.notesDeleted, 1);
      expect(secondB.notesImported, 0);
      expect(await NoteDao(dbB).getNotesForBook(seededB.bookId), isEmpty);

      // 再次同步幂等。
      final thirdB = await syncB.sync(config);
      expect(thirdB.notesDeleted, 0);
      expect(thirdB.notesImported, 0);
    });

    test(
        'AutoReadingStateSyncService respects toggle, coalesces, and is silent',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase.connect(NativeDatabase.memory());
      addTearDown(db.close);
      await _seedBook(db, hash: 'c' * 64);

      final webDav = _InMemoryWebDav();
      final syncService = ReadingStateSyncService(
        webDav: webDav,
        bookDao: BookDao(db),
        progressDao: ProgressDao(db),
        noteDao: NoteDao(db),
      );
      final now = DateTime.utc(2026, 12, 25, 14, 30);
      final autoSync = AutoReadingStateSyncService(
        preferences: prefs,
        syncService: syncService,
        now: () => now,
      );

      // 默认关闭：不发请求。
      expect(autoSync.enabled, isFalse);
      expect(await autoSync.syncIfEnabled(config), isNull);
      expect(webDav.writeCount, 0);

      // 开启后并发触发两次：应合并为单次同步并记录上次时间。
      await autoSync.setEnabled(true);
      final gate = Completer<void>();
      webDav.writeGate = gate;
      final f1 = autoSync.syncIfEnabled(config);
      final f2 = autoSync.syncIfEnabled(config);
      gate.complete();
      final results = await Future.wait([f1, f2]);
      expect(results[0], isNotNull);
      expect(results[1], isNotNull);
      expect(webDav.writeCount, 1);
      expect(autoSync.lastSyncAt?.toUtc(), now);

      // 网络异常时静默吞错返回 null。
      webDav
        ..writeGate = null
        ..throwOnRead = true;
      expect(await autoSync.syncIfEnabled(config), isNull);
    });

    test('ignores malformed remote readingSessions date keys during sync',
        () async {
      final db = AppDatabase.connect(NativeDatabase.memory());
      addTearDown(db.close);
      final hash = 'd' * 64;
      final seeded = await _seedBook(db, hash: hash);

      final webDav = _InMemoryWebDav();
      webDav.files[ReadingStateSyncService.remoteFileName] = jsonEncode({
        'version': ReadingStateSyncService.formatVersion,
        'updatedAt': '2026-12-25T10:00:00.000Z',
        'books': {
          hash: {
            'title': '三体',
            'notes': const [],
            'deletedNotes': const {},
            'readingSessions': {
              '2026-12-25': 300,
              'bad-date': 120,
              '2026-1-5': 60,
              '2026-12-250': 30,
            },
          },
        },
      });

      final syncService = ReadingStateSyncService(
        webDav: webDav,
        bookDao: BookDao(db),
        progressDao: ProgressDao(db),
        noteDao: NoteDao(db),
      );

      final result = await syncService.sync(config);
      expect(result.sessionsUpdated, 1);
      final sessions = await ProgressDao(db).sessionsForBook(seeded.bookId);
      expect(sessions, {'2026-12-25': 300});
    });

    test('same-second bookmark delete and recreate survives WebDAV sync',
        () async {
      final dbA = AppDatabase.connect(NativeDatabase.memory());
      final dbB = AppDatabase.connect(NativeDatabase.memory());
      addTearDown(dbA.close);
      addTearDown(dbB.close);

      final seededA = await _seedBook(dbA, hash: 'e' * 64);
      final seededB = await _seedBook(dbB, hash: 'e' * 64);
      final webDav = _InMemoryWebDav();
      final tombstonesA = ReadingStateTombstoneStore.memory();
      final tombstonesB = ReadingStateTombstoneStore.memory();

      // 固定在同一秒内连续执行：创建 -> 删除 -> 同步上传墓碑 -> 重建 -> 再同步。
      final frozenClock = DateTime.utc(2026, 12, 25, 16, 0, 0);
      final noteServiceA = NoteService(
        NoteDao(dbA),
        dbA,
        tombstoneStore: tombstonesA,
        now: () => frozenClock,
      );
      final syncA = ReadingStateSyncService(
        webDav: webDav,
        bookDao: BookDao(dbA),
        progressDao: ProgressDao(dbA),
        noteDao: NoteDao(dbA),
        tombstoneStore: tombstonesA,
        now: () => frozenClock,
      );
      final syncB = ReadingStateSyncService(
        webDav: webDav,
        bookDao: BookDao(dbB),
        progressDao: ProgressDao(dbB),
        noteDao: NoteDao(dbB),
        tombstoneStore: tombstonesB,
        now: () => frozenClock,
      );

      final bmId = await noteServiceA.addBookmark(
        bookId: seededA.bookId,
        chapterId: seededA.chapterId,
        position: 0.25,
      );
      await syncA.sync(config);
      await syncB.sync(config);
      expect((await NoteDao(dbB).bookmarksForBook(seededB.bookId)).length, 1);

      // 同秒删除并同步，使远端也持有该秒墓碑。
      await noteServiceA.deleteNote(bmId);
      await syncA.sync(config);
      await syncB.sync(config);
      expect(await NoteDao(dbB).bookmarksForBook(seededB.bookId), isEmpty);

      // 同秒内重新添加书签：清除本地墓碑并推进 updatedAt，下次同步不得被误删。
      await noteServiceA.addBookmark(
        bookId: seededA.bookId,
        chapterId: seededA.chapterId,
        position: 0.25,
      );
      final afterRecreateA = await syncA.sync(config);
      expect(afterRecreateA.notesDeleted, 0);
      expect((await NoteDao(dbA).bookmarksForBook(seededA.bookId)).length, 1);

      final afterRecreateB = await syncB.sync(config);
      expect(afterRecreateB.notesImported, 1);
      expect((await NoteDao(dbB).bookmarksForBook(seededB.bookId)).length, 1);
    });
  });

  group('Custom local font service', () {
    test('imports, deduplicates, registers, lists, and deletes custom fonts',
        () async {
      final root = await Directory.systemTemp.createTemp('custom_font_test_');
      addTearDown(() => root.delete(recursive: true));

      final registered = <String>[];
      final loadedSet = <String>{};
      final service = CustomFontService(
        root,
        registrar: (family, bytes) async {
          registered.add('$family:${bytes.length}');
        },
        loadedFamilies: loadedSet,
      );

      // 不支持的格式应被拒绝。
      final badFile = File(p.join(root.path, 'notes.txt'))
        ..writeAsStringSync('not a font');
      await expectLater(
        () => service.importFont(badFile),
        throwsA(isA<CustomFontException>()),
      );

      // 伪装后缀的非字体文件（非 SFNT / OpenType 魔数）应被拒绝且不落盘。
      final spoofedFont = File(p.join(root.path, 'fake.ttf'))
        ..writeAsStringSync('plain text pretending to be ttf');
      await expectLater(
        () => service.importFont(spoofedFont),
        throwsA(isA<CustomFontException>()),
      );
      expect(await service.listFonts(), isEmpty);

      // 导入合法 TTF（\x00\x01\x00\x00）与同名重复导入去重。
      final src = File(p.join(root.path, 'LXGWWenKai.ttf'))
        ..writeAsBytesSync([0x00, 0x01, 0x00, 0x00, 0x00, 0x0C]);
      final first = await service.importFont(src);
      expect(first.familyName, 'custom:LXGWWenKai');
      expect(first.displayName, 'LXGWWenKai');
      expect(FontUtils.displayName(first.familyName), 'LXGWWenKai');
      expect(
        FontUtils.resolveFontFamilyFallback(first.familyName),
        isNotEmpty,
      );
      expect(registered, ['custom:LXGWWenKai:6']);

      final second = await service.importFont(src);
      expect(second.fileName, 'LXGWWenKai_2.ttf');
      expect(second.familyName, 'custom:LXGWWenKai_2');

      // 同基名不同扩展名（.otf 与已有 .ttf 同名）也必须去重，避免 familyName 冲突。
      final sameStemOtf = File(p.join(root.path, 'LXGWWenKai.otf'))
        ..writeAsBytesSync([0x4F, 0x54, 0x54, 0x4F, 0x00, 0x0C]);
      final third = await service.importFont(sameStemOtf);
      expect(third.fileName, 'LXGWWenKai_3.otf');
      expect(third.familyName, 'custom:LXGWWenKai_3');

      // 导入合法 OpenType CFF（"OTTO"）同样支持。
      final otfSrc = File(p.join(root.path, 'SourceHanSerif.otf'))
        ..writeAsBytesSync([0x4F, 0x54, 0x54, 0x4F, 0x00, 0x0C]);
      final otfEntry = await service.importFont(otfSrc);
      expect(otfEntry.familyName, 'custom:SourceHanSerif');

      final listed = await service.listFonts();
      expect(listed.length, 4);

      // 即使目录中手工出现同名 .ttf 与 .otf，listFonts() 也按 familyName 去重。
      File(p.join(service.directory.path, 'ManualDup.ttf'))
          .writeAsBytesSync([0x00, 0x01, 0x00, 0x00, 0x00, 0x0C]);
      File(p.join(service.directory.path, 'ManualDup.otf'))
          .writeAsBytesSync([0x4F, 0x54, 0x54, 0x4F, 0x00, 0x0C]);
      final dedupedList = await service.listFonts();
      expect(
        dedupedList
            .where((entry) => entry.familyName == 'custom:ManualDup')
            .length,
        1,
      );

      // 再次启动加载已注册字体不会重复调用 registrar（新增的 ManualDup 会加载一次）。
      await service.loadAllInstalledFonts();
      expect(registered.length, 5);

      // 删除字体。
      await service.deleteFont(first);
      final remaining = await service.listFonts();
      expect(
        remaining.map((e) => e.fileName).toList(),
        containsAll([
          'LXGWWenKai_2.ttf',
          'LXGWWenKai_3.otf',
          'SourceHanSerif.otf',
        ]),
      );
      expect(
        remaining.any((e) => e.fileName == 'LXGWWenKai.ttf'),
        isFalse,
      );
    });
  });
}
