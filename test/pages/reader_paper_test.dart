import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/database/daos/note_dao.dart';
import 'package:yunchuang/database/daos/progress_dao.dart';
import 'package:yunchuang/models/reading_background.dart';
import 'package:yunchuang/pages/reader/immersive_reader_shell.dart';
import 'package:yunchuang/pages/reader/pdf_reader.dart';
import 'package:yunchuang/pages/reader/reader_data_loader.dart';
import 'package:yunchuang/pages/reader/reader_page.dart';
import 'package:yunchuang/providers/database_provider.dart';
import 'package:yunchuang/providers/note_provider.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/providers/webdav_provider.dart';
import 'package:yunchuang/services/reading_state_sync_service.dart';
import 'package:yunchuang/services/tts_service.dart';
import 'package:yunchuang/services/webdav_service.dart';
import 'package:yunchuang/theme/app_theme.dart';
import 'package:yunchuang/widgets/app_background.dart';

class _MockFlutterTts extends Mock implements FlutterTts {}

class _FakeWebDav extends WebDavService {
  _FakeWebDav(this.files) : super(Dio());

  final Map<String, String> files;

  @override
  Future<String?> readTextFile(WebDavConfig config, String fileName) async =>
      files[fileName];

  @override
  Future<void> writeTextFile(
    WebDavConfig config,
    String fileName,
    String content, {
    String contentType = 'application/json; charset=utf-8',
  }) async {
    files[fileName] = content;
  }
}

class _MemoryReaderDataSource implements ReaderDataSource {
  final ReaderData data;

  const _MemoryReaderDataSource(this.data);

  @override
  Future<ReaderData?> loadBook(int bookId, {int? targetChapterId}) async =>
      data;

  @override
  Future<Map<int, String>> loadPdfPageTexts(
    Book book,
    List<Chapter> chapters,
    Iterable<int> chapterIndexes, {
    Set<int>? ignoreIndexes,
  }) async =>
      const {};
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  /// 挂起阅读器，返回它的底色与正文取到的主题。
  ///
  /// 底色读的是阅读器里那层 AppBackground 的底——Scaffold 是透明的，纸张色
  /// 由它画，背景装饰（插画 / 自选图）才能叠在纸上。
  Future<(Color background, ThemeData theme)> pumpReader(
    WidgetTester tester, {
    required Map<String, Object> initialPreferences,
  }) async {
    tester.view.physicalSize = const Size(393, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    SharedPreferences.setMockInitialValues({
      'keepScreenOn': false,
      ...initialPreferences,
    });
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase.connect(NativeDatabase.memory());
    final bookId = await database.into(database.books).insert(
          BooksCompanion.insert(
            title: '纸张测试',
            filePath: 'memory://paper.txt',
            format: 'txt',
            fileSize: 1,
          ),
        );
    final chapterId = await database.into(database.chapters).insert(
          ChaptersCompanion.insert(
            bookId: bookId,
            title: '第一章',
            contentIndex: 0,
            sortOrder: 0,
          ),
        );
    final book = await (database.select(database.books)
          ..where((row) => row.id.equals(bookId)))
        .getSingle();
    final chapter = await (database.select(database.chapters)
          ..where((row) => row.id.equals(chapterId)))
        .getSingle();

    final flutterTts = _MockFlutterTts();
    when(() => flutterTts.getLanguages).thenAnswer((_) async => ['zh-CN']);
    when(() => flutterTts.getVoices).thenAnswer((_) async => const []);
    when(() => flutterTts.setLanguage(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setSpeechRate(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setVolume(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setPitch(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.stop()).thenAnswer((_) async => 1);
    when(() => flutterTts.pause()).thenAnswer((_) async => 1);

    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        sharedPreferencesProvider.overrideWithValue(preferences),
        readerDataLoaderProvider.overrideWithValue(
          _MemoryReaderDataSource(
            ReaderData(
              book: book,
              chapters: [chapter],
              chapterContents: const ['芸香草能防蠹，古人拿它护书。'],
              initialChapterIndex: 0,
            ),
          ),
        ),
        ttsServiceProvider.overrideWith((ref) => TTSService(
              flutterTts: flutterTts,
            )),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
      await database.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        // 全局主题固定为日间，好和纸张的效果区分开。
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: ReaderPage(bookId: bookId),
        ),
      ),
    );
    // 加载中那一屏没有 ImmersiveReaderShell，它出现就说明正文已经就位。
    final shell = find.byType(ImmersiveReaderShell);
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (shell.evaluate().isNotEmpty) break;
    }
    if (shell.evaluate().isEmpty) fail('阅读器没有加载出正文');

    // AppBackground 的第一个 ColoredBox 就是底色那层。
    final base = find
        .descendant(
          of: find.descendant(
            of: find.byType(ReaderPage),
            matching: find.byType(AppBackground),
          ),
          matching: find.byType(ColoredBox),
        )
        .first;
    final background = tester.widget<ColoredBox>(base).color;

    return (background, Theme.of(tester.element(shell)));
  }

  testWidgets('默认跟随主题时正文底色仍是主题的 surface', (tester) async {
    final (background, theme) =
        await pumpReader(tester, initialPreferences: const {});

    expect(background, AppTheme.lightTheme.colorScheme.surface);
    expect(theme.brightness, Brightness.light);
  });

  // 这一条是整个功能的意义所在：全局还是日间主题，正文已经是黑底。
  testWidgets('选了纯黑纸时正文变黑底，全局主题不受影响', (tester) async {
    final ink = ReaderPaper.presetById('ink')!;
    final (background, theme) = await pumpReader(
      tester,
      initialPreferences: const {'readerPaperId': 'ink'},
    );

    expect(background, ink.background);
    expect(theme.colorScheme.surface, ink.background);
    expect(theme.colorScheme.onSurface, ink.foreground);
    // 正文亮度翻成暗色，工具栏和目录面板才会跟着一起变。
    expect(theme.brightness, Brightness.dark);
  });

  testWidgets('自定义底色按存下来的色值生效', (tester) async {
    const picked = Color(0xFF3A5F4B);
    final (background, theme) = await pumpReader(
      tester,
      initialPreferences: {
        'readerPaperId': ReaderPaper.customId,
        'readerPaperColor': picked.toARGB32(),
      },
    );

    expect(background, picked);
    expect(
      ReaderPaper.contrastRatio(
        theme.colorScheme.onSurface,
        theme.colorScheme.surface,
      ),
      greaterThanOrEqualTo(4.5),
    );
  });

  // 存了 custom 却没有色值（备份只恢复了一半、prefs 被改坏），不该黑屏。
  testWidgets('自定义纸缺少色值时退回跟随主题', (tester) async {
    final (background, _) = await pumpReader(
      tester,
      initialPreferences: {'readerPaperId': ReaderPaper.customId},
    );

    expect(background, AppTheme.lightTheme.colorScheme.surface);
  });

  Future<bool> pumpPdfAndReadInvert(
    WidgetTester tester, {
    required ThemeData appTheme,
    required Map<String, Object> initialPreferences,
  }) async {
    tester.view.physicalSize = const Size(393, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final (tempDir, pdfFile, bytesLength) = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('pdf_paper_test_');
      final file = File(p.join(dir.path, 'sample.pdf'));
      final doc = PdfDocument();
      doc.pages.add();
      final bytes = await doc.save();
      doc.dispose();
      await file.writeAsBytes(bytes, flush: true);
      return (dir, file, bytes.length);
    }))!;
    addTearDown(() {
      try {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    SharedPreferences.setMockInitialValues({
      'keepScreenOn': false,
      'pdfInvertInDarkMode': true,
      ...initialPreferences,
    });
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase.connect(NativeDatabase.memory());
    final bookId = await database.into(database.books).insert(
          BooksCompanion.insert(
            title: 'PDF 纸张反色',
            filePath: pdfFile.path,
            format: 'pdf',
            fileSize: bytesLength,
          ),
        );
    final chapterId = await database.into(database.chapters).insert(
          ChaptersCompanion.insert(
            bookId: bookId,
            title: '第 1 页',
            contentIndex: 0,
            sortOrder: 0,
          ),
        );
    final book = await (database.select(database.books)
          ..where((row) => row.id.equals(bookId)))
        .getSingle();
    final chapter = await (database.select(database.chapters)
          ..where((row) => row.id.equals(chapterId)))
        .getSingle();

    final flutterTts = _MockFlutterTts();
    when(() => flutterTts.getLanguages).thenAnswer((_) async => ['zh-CN']);
    when(() => flutterTts.getVoices).thenAnswer((_) async => const []);
    when(() => flutterTts.setLanguage(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setSpeechRate(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setVolume(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setPitch(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.stop()).thenAnswer((_) async => 1);
    when(() => flutterTts.pause()).thenAnswer((_) async => 1);

    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        sharedPreferencesProvider.overrideWithValue(preferences),
        readerDataLoaderProvider.overrideWithValue(
          _MemoryReaderDataSource(
            ReaderData(
              book: book,
              chapters: [chapter],
              chapterContents: const [''],
              initialChapterIndex: 0,
            ),
          ),
        ),
        ttsServiceProvider.overrideWith((ref) => TTSService(
              flutterTts: flutterTts,
            )),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
      await database.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: appTheme,
          home: ReaderPage(bookId: bookId),
        ),
      ),
    );
    final pdfFinder = find.byType(PdfReader);
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (pdfFinder.evaluate().isNotEmpty) break;
    }
    if (pdfFinder.evaluate().isEmpty) fail('PDF 阅读器未加载');
    final invert = tester.widget<PdfReader>(pdfFinder).invertColors;
    // 卸载 SfPdfViewer 并推进时钟，耗尽其 didChangeDependencies 创建的 500ms 一次性 Timer。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    return invert;
  }

  testWidgets('全局日间主题下选择暗色纸张时 PDF 启用反色', (tester) async {
    final invert = await pumpPdfAndReadInvert(
      tester,
      appTheme: AppTheme.lightTheme,
      initialPreferences: const {'readerPaperId': 'ink'},
    );
    expect(invert, isTrue);
  });

  testWidgets('全局夜间主题下选择浅色纸张时 PDF 关闭反色', (tester) async {
    final invert = await pumpPdfAndReadInvert(
      tester,
      appTheme: AppTheme.darkTheme,
      initialPreferences: {
        'readerPaperId': ReaderPaper.customId,
        'readerPaperColor': const Color(0xFFFFFFFF).toARGB32(),
      },
    );
    expect(invert, isFalse);
  });

  testWidgets('退出阅读页触发静默同步拉回远端笔记后刷新 allNotesProvider', (tester) async {
    tester.view.physicalSize = const Size(393, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final hash = 'f' * 64;
    SharedPreferences.setMockInitialValues({
      'keepScreenOn': false,
      'webdavBaseUrl': 'https://dav.example.com/dav',
      'webdavUsername': 'reader',
      'webdavPassword': 'secret',
      AutoReadingStateSyncService.enabledKey: true,
    });
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase.connect(NativeDatabase.memory());
    final bookId = await database.into(database.books).insert(
          BooksCompanion.insert(
            title: '退出同步测试',
            filePath: 'memory://exit_sync.txt',
            format: 'txt',
            fileSize: 1,
            fileHash: Value(hash),
          ),
        );
    final chapterId = await database.into(database.chapters).insert(
          ChaptersCompanion.insert(
            bookId: bookId,
            title: '第一章',
            contentIndex: 0,
            sortOrder: 0,
          ),
        );
    final book = await (database.select(database.books)
          ..where((row) => row.id.equals(bookId)))
        .getSingle();
    final chapter = await (database.select(database.chapters)
          ..where((row) => row.id.equals(chapterId)))
        .getSingle();

    final remoteKey = ReadingStateSyncService.noteSyncKey(
      type: 'note',
      chapterSortOrder: 0,
      positionStart: 0,
      positionEnd: 4,
      selectedText: '远端划线',
    );
    final webDav = _FakeWebDav({
      ReadingStateSyncService.remoteFileName: jsonEncode({
        'version': ReadingStateSyncService.formatVersion,
        'updatedAt': '2026-12-26T00:00:00.000Z',
        'books': {
          hash: {
            'title': '退出同步测试',
            'notes': [
              {
                'key': remoteKey,
                'type': 'note',
                'chapterSortOrder': 0,
                'chapterTitle': '第一章',
                'selectedText': '远端划线',
                'content': '来自另一台设备的批注',
                'positionStart': 0,
                'positionEnd': 4,
                'createdAt': '2026-12-26T00:00:00.000Z',
                'updatedAt': '2026-12-26T00:00:00.000Z',
              },
            ],
          },
        },
      }),
    });
    final syncService = ReadingStateSyncService(
      webDav: webDav,
      bookDao: BookDao(database),
      progressDao: ProgressDao(database),
      noteDao: NoteDao(database),
    );
    final autoSync = AutoReadingStateSyncService(
      preferences: preferences,
      syncService: syncService,
    );

    final flutterTts = _MockFlutterTts();
    when(() => flutterTts.getLanguages).thenAnswer((_) async => ['zh-CN']);
    when(() => flutterTts.getVoices).thenAnswer((_) async => const []);
    when(() => flutterTts.setLanguage(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setSpeechRate(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setVolume(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setPitch(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.stop()).thenAnswer((_) async => 1);
    when(() => flutterTts.pause()).thenAnswer((_) async => 1);

    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(database),
        sharedPreferencesProvider.overrideWithValue(preferences),
        autoReadingStateSyncServiceProvider.overrideWithValue(autoSync),
        readerDataLoaderProvider.overrideWithValue(
          _MemoryReaderDataSource(
            ReaderData(
              book: book,
              chapters: [chapter],
              chapterContents: const ['远端划线测试正文'],
              initialChapterIndex: 0,
            ),
          ),
        ),
        ttsServiceProvider.overrideWith((ref) => TTSService(
              flutterTts: flutterTts,
            )),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
      container.dispose();
      await database.close();
    });

    // 预热 allNotesProvider 缓存为 0 条。
    expect(await container.read(allNotesProvider.future), isEmpty);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReaderPage(bookId: bookId),
                    ),
                  );
                },
                child: const Text('进入阅读'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入阅读'));
    final shell = find.byType(ImmersiveReaderShell);
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (shell.evaluate().isNotEmpty) break;
    }
    expect(shell, findsOneWidget);

    // 触发阅读页返回退出流程，应静默同步并刷新已缓存的 allNotesProvider。
    await tester.binding.handlePopRoute();
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('进入阅读').evaluate().isNotEmpty) break;
    }
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
    });
    await tester.pump();

    final refreshedNotes =
        (await tester.runAsync(() => container.read(allNotesProvider.future)))!;
    expect(refreshedNotes.length, 1);
    expect(refreshedNotes.single.content, '来自另一台设备的批注');
  });
}
