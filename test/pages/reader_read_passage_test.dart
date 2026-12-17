import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/pages/reader/read_passage_sheet.dart';
import 'package:yunchuang/pages/reader/reader_controller.dart';
import 'package:yunchuang/pages/reader/reader_data_loader.dart';
import 'package:yunchuang/pages/reader/reader_page.dart';
import 'package:yunchuang/providers/database_provider.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/services/tts_service.dart';

class _MockTts extends Mock implements FlutterTts {}

class _ReaderSource implements ReaderDataSource {
  const _ReaderSource(this.data);
  final ReaderData data;

  @override
  Future<ReaderData?> loadBook(int bookId, {int? targetChapterId}) async =>
      data;

  @override
  Future<Map<int, String>> loadPdfPageTexts(
    Book book,
    List<Chapter> chapters,
    Iterable<int> chapterIndexes, {
    Set<int>? ignoreIndexes,
  }) async => const {};
}

void main() {
  testWidgets('选中人名查前文，无 AI 设置也能定位、不显示未读数据', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'keepScreenOn': false});
    final preferences = await SharedPreferences.getInstance();
    final db = AppDatabase.connect(NativeDatabase.memory());
    final id = await db
        .into(db.books)
        .insert(
          BooksCompanion.insert(
            title: '查前文测试',
            filePath: 'memory://fiction.txt',
            format: 'txt',
            fileSize: 1,
          ),
        );
    const texts = ['上章先遇到主角方源。', '本章选中方源，后文秘密身份也是方源。', '方源最终去了哪里。'];
    final ids = <int>[];
    for (var i = 0; i < texts.length; i++) {
      ids.add(
        await db
            .into(db.chapters)
            .insert(
              ChaptersCompanion.insert(
                bookId: id,
                title: ['前一章', '当前章', '后一章泄露'][i],
                contentIndex: i,
                sortOrder: i,
                content: Value(texts[i]),
              ),
            ),
      );
    }
    await db
        .into(db.notes)
        .insert(
          NotesCompanion.insert(
            bookId: id,
            chapterId: Value(ids[0]),
            content: const Value('方源：前一章的笔记'),
          ),
        );
    await db
        .into(db.notes)
        .insert(
          NotesCompanion.insert(
            bookId: id,
            chapterId: Value(ids[2]),
            content: const Value('方源：后一章的笔记'),
          ),
        );

    final flutterTts = _MockTts();
    when(() => flutterTts.getLanguages).thenAnswer((_) async => ['zh-CN']);
    when(() => flutterTts.getVoices).thenAnswer((_) async => const []);
    when(() => flutterTts.setLanguage(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setSpeechRate(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setVolume(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.setPitch(any())).thenAnswer((_) async => 1);
    when(() => flutterTts.stop()).thenAnswer((_) async => 1);
    when(() => flutterTts.pause()).thenAnswer((_) async => 1);
    final book = await db.select(db.books).getSingle();
    final chapters = await db.select(db.chapters).get();
    final container = ProviderContainer(
      overrides: [
        databaseProvider.overrideWithValue(db),
        sharedPreferencesProvider.overrideWithValue(preferences),
        readerDataLoaderProvider.overrideWithValue(
          _ReaderSource(
            ReaderData(
              book: book,
              chapters: chapters,
              chapterContents: texts,
              initialChapterIndex: 1,
            ),
          ),
        ),
        ttsServiceProvider.overrideWith(
          (ref) => TTSService(flutterTts: flutterTts),
        ),
      ],
    );
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
      await db.close();
    });
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: ReaderPage(bookId: id)),
      ),
    );

    final editableFinder = find.byWidgetPredicate(
      (widget) =>
          widget is EditableText && widget.controller.text.contains('本章选中方源'),
    );
    await _pumpUntil(tester, editableFinder);
    final editable = tester.widget<EditableText>(editableFinder);
    final editableState = tester.state<EditableTextState>(editableFinder);
    final start = editable.controller.text.indexOf('方源');
    editable.controller.selection = TextSelection(
      baseOffset: start,
      extentOffset: start + '方源'.length,
    );
    await tester.pump();
    final toolbar =
        editable.contextMenuBuilder!(editableState.context, editableState)
            as AdaptiveTextSelectionToolbar;
    toolbar.buttonItems!
        .singleWhere((item) => item.label == '查前文')
        .onPressed!();

    await _pumpUntil(tester, find.text('首次出现'));
    final sheet = find.byType(ReadPassageSheet);
    Finder inSheet(Finder finder) =>
        find.descendant(of: sheet, matching: finder);
    expect(inSheet(find.textContaining('前一章的笔记')), findsOneWidget);
    expect(inSheet(find.textContaining('后文秘密身份')), findsNothing);
    expect(inSheet(find.textContaining('后一章')), findsNothing);
    await tester.tap(inSheet(find.text('前一章')).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(container.read(readerControllerProvider(id)).currentChapterIndex, 0);
  });
}

Future<void> _pumpUntil(WidgetTester tester, Finder finder) async {
  for (var i = 0; i < 100; i++) {
    await tester.pump(const Duration(milliseconds: 50));
    if (finder.evaluate().isNotEmpty) return;
  }
  fail('Chart or reader did not become visible: $finder');
}
