import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/note_dao.dart';
import 'package:yunchuang/models/tts_highlight.dart';
import 'package:yunchuang/pages/reader/epub_reader.dart';
import 'package:yunchuang/pages/reader/paged_reader.dart';
import 'package:yunchuang/pages/reader/reader_data_loader.dart';
import 'package:yunchuang/pages/reader/reader_highlights.dart';
import 'package:yunchuang/pages/reader/reader_page.dart';
import 'package:yunchuang/pages/reader/txt_reader.dart';
import 'package:yunchuang/providers/database_provider.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/services/note_service.dart';
import 'package:yunchuang/services/tts_service.dart';

class _MockFlutterTts extends Mock implements FlutterTts {}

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
  const red = Color(0xFFFF0000);
  const blue = Color(0xFF0000FF);

  List<(String, Color?)> pieces(List<InlineSpan> spans) => [
        for (final span in spans.cast<TextSpan>())
          (span.text!, span.style?.backgroundColor),
      ];

  test('later layers cover earlier ones', () {
    final spans = applyHighlightLayers(
      const [TextSpan(text: 'abcdefgh')],
      10,
      const [
        (start: 11, end: 17, color: red),
        (start: 13, end: 15, color: blue),
      ],
    );

    expect(pieces(spans), [
      ('a', null),
      ('bc', red),
      ('de', blue),
      ('fg', red),
      ('h', null),
    ]);
  });

  test('keeps span styles and recognizers across cuts', () {
    final recognizer = TapGestureRecognizer();
    addTearDown(recognizer.dispose);
    const bold = TextStyle(fontWeight: FontWeight.bold);
    final spans = applyHighlightLayers(
      [
        const TextSpan(text: 'ab'),
        TextSpan(text: 'cd', style: bold, recognizer: recognizer),
      ],
      0,
      const [(start: 1, end: 3, color: red)],
    );

    final texts = spans.cast<TextSpan>().toList();
    expect(texts.map((span) => span.text), ['a', 'b', 'c', 'd']);
    expect(texts[2].style?.fontWeight, FontWeight.bold);
    expect(texts[2].style?.backgroundColor, red);
    expect(texts[2].recognizer, recognizer);
    expect(texts[3].style, bold);
    expect(texts[3].recognizer, recognizer);
  });

  test('spans outside every layer come back untouched', () {
    const original = [TextSpan(text: 'abc')];
    final spans = applyHighlightLayers(
      original,
      100,
      const [(start: 0, end: 50, color: red)],
    );
    expect(identical(spans, original), isTrue);
  });

  test('reader layers stack paragraph, sentence and locator', () {
    final layers = readerHighlightLayers(
      const ColorScheme.light(),
      tts: const TtsHighlight(0, 20, sentenceStart: 5, sentenceEnd: 10),
      locatorStart: 30,
      locatorEnd: 35,
    );

    expect(layers.map((layer) => (layer.start, layer.end)), [
      (0, 20),
      (5, 10),
      (30, 35),
    ]);
    expect(layers[0].color.a, lessThan(layers[1].color.a));
  });

  test(
      'saved annotations render highlight tint, note underline, and preserve link recognizer priority',
      () {
    final linkRecognizer = TapGestureRecognizer();
    final noteRecognizer = TapGestureRecognizer();
    addTearDown(linkRecognizer.dispose);
    addTearDown(noteRecognizer.dispose);

    final annotationLayers = readerAnnotationLayers(
      const ColorScheme.light(),
      const [
        ReaderAnnotation(noteId: 1, start: 0, end: 4, hasNote: false),
        ReaderAnnotation(noteId: 2, start: 5, end: 11, hasNote: true),
      ],
      recognizers: {2: noteRecognizer},
    );

    final spans = applyHighlightLayers(
      [
        const TextSpan(text: 'abcd ef'),
        TextSpan(
          text: 'gh',
          style: const TextStyle(color: Colors.blue),
          recognizer: linkRecognizer,
        ),
        const TextSpan(text: 'ij'),
      ],
      0,
      const [(start: 2, end: 4, color: blue)],
      annotations: annotationLayers,
    ).cast<TextSpan>().toList();

    // [0, 2) plain highlight
    expect(spans[0].text, 'ab');
    expect(spans[0].style?.backgroundColor, isNotNull);
    expect(spans[0].style?.decoration, isNull);

    // [2, 4) TTS/locator layer overrides backgroundColor over highlight
    expect(spans[1].text, 'cd');
    expect(spans[1].style?.backgroundColor, blue);

    // [5, 7) note with underline and noteRecognizer
    final ef = spans.singleWhere((s) => s.text == 'ef');
    expect(ef.style?.decoration, TextDecoration.underline);
    expect(ef.recognizer, same(noteRecognizer));

    // [7, 9) link inside note keeps linkRecognizer without overwriting link decoration
    final gh = spans.singleWhere((s) => s.text == 'gh');
    expect(gh.recognizer, same(linkRecognizer));
    expect(gh.style?.backgroundColor, isNotNull);
  });

  test(
      'NoteService persists highlight type and upgrades to note when commentary is added',
      () async {
    final db = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(db.close);
    final bookId = await db.into(db.books).insert(
          BooksCompanion.insert(
            title: 'Book',
            filePath: '/tmp/book.txt',
            format: 'txt',
            fileSize: 10,
          ),
        );
    final chapterId = await db.into(db.chapters).insert(
          ChaptersCompanion.insert(
            bookId: bookId,
            title: 'Ch1',
            contentIndex: 0,
            sortOrder: 0,
          ),
        );
    final service = NoteService(NoteDao(db), db);

    final highlightId = await service.createNote(
      bookId: bookId,
      chapterId: chapterId,
      type: 'highlight',
      selectedText: '重要句子',
      content: '',
      positionStart: 2,
      positionEnd: 6,
    );
    final created = (await service.getNoteById(highlightId))!;
    expect(created.type, 'highlight');

    final resolvedBefore = resolveChapterAnnotations(
      await service.getNotesForBook(bookId),
      chapterId,
      '前缀重要句子后缀',
    );
    expect(resolvedBefore.single.hasNote, isFalse);
    expect(resolvedBefore.single.start, 2);
    expect(resolvedBefore.single.end, 6);

    await service.updateNote(noteId: highlightId, content: '补充批注');
    final updated = (await service.getNoteById(highlightId))!;
    expect(updated.type, 'note');
    expect(updated.content, '补充批注');

    final resolvedAfter = resolveChapterAnnotations(
      await service.getNotesForBook(bookId),
      chapterId,
      '前缀重要句子后缀',
    );
    expect(resolvedAfter.single.hasNote, isTrue);
  });

  testWidgets(
      'TxtReader, EpubReader, and PagedReader render annotations and fire onAnnotationTap',
      (tester) async {
    final tapped = <int>[];
    const annotations = [
      ReaderAnnotation(noteId: 42, start: 2, end: 6, hasNote: true),
    ];

    void fireTappedSpan(WidgetTester tester) {
      final spans = tester
          .widgetList<SelectableText>(find.byType(SelectableText))
          .map((w) => w.textSpan)
          .whereType<TextSpan>()
          .expand((s) => s.children ?? const <InlineSpan>[])
          .whereType<TextSpan>()
          .where((s) => s.text == '划线句子')
          .toList();
      expect(spans, hasLength(1));
      expect(spans.single.style?.backgroundColor, isNotNull);
      expect(spans.single.style?.decoration, TextDecoration.underline);
      final recognizer = spans.single.recognizer as TapGestureRecognizer;
      recognizer.onTap!();
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TxtReader(
            content: '开头划线句子结尾',
            paragraphIndent: 0,
            annotations: annotations,
            onAnnotationTap: tapped.add,
          ),
        ),
      ),
    );
    fireTappedSpan(tester);
    expect(tapped, [42]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EpubReader(
            content: '<p>开头划线句子结尾</p>',
            paragraphIndent: 0,
            annotations: annotations,
            onAnnotationTap: tapped.add,
          ),
        ),
      ),
    );
    fireTappedSpan(tester);
    expect(tapped, [42, 42]);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PagedReader(
            content: '开头划线句子结尾',
            paragraphIndent: 0,
            annotations: annotations,
            onAnnotationTap: tapped.add,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    fireTappedSpan(tester);
    expect(tapped, [42, 42, 42]);
  });

  testWidgets(
      'ReaderPage wires onHighlightAction, renders saved highlight, and deletes via annotation sheet',
      (tester) async {
    SharedPreferences.setMockInitialValues({'keepScreenOn': false});
    final preferences = await SharedPreferences.getInstance();
    final database = AppDatabase.connect(NativeDatabase.memory());

    const chapterText = '芸窗离线阅读器支持正文直接划线与批注回显。';
    final bookId = await database.into(database.books).insert(
          BooksCompanion.insert(
            title: '高亮闭环测试',
            filePath: 'memory://highlight.txt',
            format: 'txt',
            fileSize: 1,
          ),
        );
    final chapterId = await database.into(database.chapters).insert(
          ChaptersCompanion.insert(
            bookId: bookId,
            title: '第一章',
            content: const Value(chapterText),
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
              chapterContents: const [chapterText],
              initialChapterIndex: 0,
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
      await database.close();
    });

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: ReaderPage(bookId: bookId)),
      ),
    );
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 50));
      if (find.byType(TxtReader).evaluate().isNotEmpty) break;
    }

    final txtReader = tester.widget<TxtReader>(find.byType(TxtReader));
    expect(txtReader.onHighlightAction, isNotNull);

    final start = chapterText.indexOf('正文直接划线');
    final end = start + '正文直接划线'.length;
    txtReader.onHighlightAction!('正文直接划线', start, end);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final savedNotes = await NoteDao(database).getNotesForBook(bookId);
    expect(savedNotes, hasLength(1));
    expect(savedNotes.single.type, 'highlight');

    final highlightedSpans = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((w) => w.textSpan)
        .whereType<TextSpan>()
        .expand((s) => s.children ?? const <InlineSpan>[])
        .whereType<TextSpan>()
        .where((s) => s.text == '正文直接划线')
        .toList();
    expect(highlightedSpans, hasLength(1));
    expect(highlightedSpans.single.style?.backgroundColor, isNotNull);

    // Tap the rendered highlight span to open the annotation bottom sheet and delete it.
    (highlightedSpans.single.recognizer as TapGestureRecognizer).onTap!();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('reader-annotation-delete')), findsOneWidget);

    await tester.tap(find.byKey(const Key('reader-annotation-delete')));
    await tester.pumpAndSettle();

    expect(await NoteDao(database).getNotesForBook(bookId), isEmpty);
    final afterDeleteSpans = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((w) => w.textSpan)
        .whereType<TextSpan>()
        .expand((s) => s.children ?? const <InlineSpan>[])
        .whereType<TextSpan>()
        .where((s) => s.text == '正文直接划线' && s.style?.backgroundColor != null)
        .toList();
    expect(afterDeleteSpans, isEmpty);
  });
}
