import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/database/daos/book_tts_settings_dao.dart';
import 'package:yunchuang/pages/reader/format_reader.dart';
import 'package:yunchuang/pages/reader/reader_chapter_store.dart';
import 'package:yunchuang/pages/reader/reader_controller.dart';
import 'package:yunchuang/pages/reader/reader_data_loader.dart';
import 'package:yunchuang/pages/reader/reader_tts_coordinator.dart';
import 'package:yunchuang/services/tts_playback_checkpoint_store.dart';
import 'package:yunchuang/services/tts_service.dart';

class _MockFlutterTts extends Mock implements FlutterTts {}

class _NoopReaderDataSource implements ReaderDataSource {
  @override
  Future<ReaderData?> loadBook(int bookId, {int? targetChapterId}) async =>
      null;

  @override
  Future<Map<int, String>> loadPdfPageTexts(
    Book book,
    List<Chapter> chapters,
    Iterable<int> chapterIndexes, {
    Set<int>? ignoreIndexes,
  }) async =>
      const {};
}

Future<
    ({
      AppDatabase db,
      ReaderController controller,
      ReaderChapterStore store,
      TTSService tts,
      TtsPlaybackCheckpointStore checkpointStore,
      ReaderTtsCoordinator coordinator,
      List<String> spoken,
      List<String> messages,
      List<int> switchedTo,
      void Function() completeSpeech,
    })> _createFixture({
  Future<bool> Function(String title, int percent)? onConfirmResume,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final db = AppDatabase.connect(NativeDatabase.memory());

  final bookId = await db.into(db.books).insert(
        BooksCompanion.insert(
          title: 'TTS 协调器测试',
          filePath: 'memory://tts.txt',
          format: 'txt',
          fileSize: 50,
        ),
      );
  await db.into(db.chapters).insert(
        ChaptersCompanion.insert(
          bookId: bookId,
          title: '第一章',
          contentIndex: 0,
          sortOrder: 0,
          content: const Value('第一句内容。第二句在页面中间。第三句结尾。'),
        ),
      );
  await db.into(db.chapters).insert(
        ChaptersCompanion.insert(
          bookId: bookId,
          title: '第二章',
          contentIndex: 1,
          sortOrder: 1,
          content: const Value('第二章正文开始。'),
        ),
      );

  final book = await (db.select(db.books)
        ..where((row) => row.id.equals(bookId)))
      .getSingle();
  final chapters = await (db.select(db.chapters)
        ..where((row) => row.bookId.equals(bookId)))
      .get();

  final flutterTts = _MockFlutterTts();
  void Function()? completionHandler;
  final spoken = <String>[];
  when(() => flutterTts.setCompletionHandler(any())).thenAnswer((invocation) {
    completionHandler =
        invocation.positionalArguments.single as void Function();
  });
  when(() => flutterTts.getLanguages).thenAnswer((_) async => ['zh-CN']);
  when(() => flutterTts.getVoices).thenAnswer((_) async => const []);
  when(() => flutterTts.setLanguage(any())).thenAnswer((_) async => 1);
  when(() => flutterTts.setSpeechRate(any())).thenAnswer((_) async => 1);
  when(() => flutterTts.setVolume(any())).thenAnswer((_) async => 1);
  when(() => flutterTts.setPitch(any())).thenAnswer((_) async => 1);
  when(() => flutterTts.stop()).thenAnswer((_) async => 1);
  when(() => flutterTts.pause()).thenAnswer((_) async => 1);
  when(() => flutterTts.speak(any())).thenAnswer((invocation) async {
    spoken.add(invocation.positionalArguments.single as String);
    return 1;
  });

  final tts = TTSService(flutterTts: flutterTts);
  final controller = ReaderController(bookId: bookId)..chapterCount = 2;
  final store = ReaderChapterStore(
    bookId: bookId,
    bookDao: BookDao(db),
    dataLoader: _NoopReaderDataSource(),
  )..initialize(
      ReaderData(
        book: book,
        chapters: chapters,
        chapterContents: ['第一句内容。第二句在页面中间。第三句结尾。', ''],
        initialChapterIndex: 0,
      ),
    );
  final checkpointStore = TtsPlaybackCheckpointStore(prefs);
  final messages = <String>[];
  final switchedTo = <int>[];

  final coordinator = ReaderTtsCoordinator(
    bookId: bookId,
    controller: controller,
    chapterStore: store,
    ttsService: tts,
    mediaSession: null,
    checkpointStore: checkpointStore,
    bookTtsSettingsDao: BookTtsSettingsDao(db),
    sharedPreferences: prefs,
    isMounted: () => true,
    onSaveProgress: () async {},
    onSwitchToChapter: (index) {
      switchedTo.add(index);
      controller.setCurrentChapterIndex(index);
      controller.setCurrentChapterId(store.chapters[index].id);
    },
    onPdfJumpToPage: (_) {},
    onRestoreChapterPosition: (_, __) {},
    onContentUpdated: () {},
    onRevealScrollHighlight: (_, __, ___) {},
    getScrollMetrics: (_) => null,
    waitEndOfFrame: () async {},
    onMessage: (message, {duration}) => messages.add(message),
    onConfirmResumeCheckpoint:
        onConfirmResume ?? (title, percent) async => true,
    onShowTtsPanel: (_) {},
  )..attach();

  return (
    db: db,
    controller: controller,
    store: store,
    tts: tts,
    checkpointStore: checkpointStore,
    coordinator: coordinator,
    spoken: spoken,
    messages: messages,
    switchedTo: switchedTo,
    completeSpeech: () => completionHandler?.call(),
  );
}

void main() {
  test('ttsStartOffset starts at 0 on page 0 and mid-page sentence on page 1',
      () async {
    final fixture = await _createFixture();
    addTearDown(() async {
      fixture.coordinator.dispose();
      fixture.controller.dispose();
      await fixture.db.close();
    });

    const content = '第一句内容。第二句在页面中间。第三句结尾。';
    fixture.controller.setReadingMode(ReadingMode.page);
    fixture.coordinator.onPagesLaidOut(0, content, const [0, 6]);

    fixture.controller.setScrollPosition(0.0);
    expect(fixture.coordinator.ttsStartOffset(content), 0);

    fixture.controller.setScrollPosition(6 / content.length);
    // Page 1 spans [6, 21), midpoint 13 lands inside "第二句在页面中间。", sentence start is 6.
    expect(fixture.coordinator.ttsStartOffset(content), 6);
  });

  test('auto-advances to next chapter on completion and loads missing text',
      () async {
    final fixture = await _createFixture();
    addTearDown(() async {
      fixture.coordinator.dispose();
      fixture.controller.dispose();
      await fixture.db.close();
    });

    await fixture.coordinator.startFromReadingPosition();
    expect(fixture.spoken, ['第一句内容。第二句在页面中间。第三句结尾。']);

    fixture.completeSpeech();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(fixture.switchedTo, [1]);
    expect(fixture.controller.currentChapterIndex, 1);
    expect(fixture.spoken.last, '第二章正文开始。');
  });

  test('offerResumeCheckpoint resumes at saved offset when confirmed',
      () async {
    String? promptedTitle;
    int? promptedPercent;
    final fixture = await _createFixture(
      onConfirmResume: (title, percent) async {
        promptedTitle = title;
        promptedPercent = percent;
        return true;
      },
    );
    addTearDown(() async {
      fixture.coordinator.dispose();
      fixture.controller.dispose();
      await fixture.db.close();
    });

    await fixture.checkpointStore.save(
      TtsPlaybackCheckpoint(
        bookId: fixture.controller.bookId,
        chapterId: fixture.store.chapters[0].id,
        characterOffset: 6,
        updatedAt: DateTime.now().toUtc(),
      ),
    );

    await fixture.coordinator.offerResumeCheckpoint();
    expect(promptedTitle, '第一章');
    expect(promptedPercent, greaterThan(0));
    expect(fixture.spoken.single, '第二句在页面中间。第三句结尾。');
  });

  test('offerResumeCheckpoint clears stored checkpoint when declined',
      () async {
    final declined = await _createFixture(
      onConfirmResume: (_, __) async => false,
    );
    addTearDown(() async {
      declined.coordinator.dispose();
      declined.controller.dispose();
      await declined.db.close();
    });
    await declined.checkpointStore.save(
      TtsPlaybackCheckpoint(
        bookId: declined.controller.bookId,
        chapterId: declined.store.chapters[0].id,
        characterOffset: 6,
        updatedAt: DateTime.now().toUtc(),
      ),
    );
    await declined.coordinator.offerResumeCheckpoint();
    expect(declined.spoken, isEmpty);
    expect(await declined.checkpointStore.load(), isNull);
  });
}
