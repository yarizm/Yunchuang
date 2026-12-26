import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:syncfusion_flutter_pdf/pdf.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/ai_dao.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/database/daos/note_dao.dart';
import 'package:yunchuang/pages/reader/pdf_reader.dart';
import 'package:yunchuang/parsers/pdf_parser.dart';
import 'package:yunchuang/providers/ai/agent_models.dart';
import 'package:yunchuang/providers/ai/ai_agent_service.dart';
import 'package:yunchuang/providers/ai/ai_asset_service.dart';
import 'package:yunchuang/providers/ai/ai_persona_selection_store.dart';
import 'package:yunchuang/providers/ai/ai_provider.dart';
import 'package:yunchuang/providers/ai/ai_service.dart';
import 'package:yunchuang/providers/ai/character_persona_checkpoint_store.dart';
import 'package:yunchuang/providers/database_provider.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/widgets/ai_chat/ai_chat_controller.dart';
import 'package:yunchuang/widgets/ai_chat/ai_message_bubble.dart';
import 'package:yunchuang/widgets/ai_chat_panel.dart';

class _NoopCheckpointStore extends CharacterPersonaCheckpointStore {
  @override
  Future<int> cleanupExpired({DateTime? now}) async => 0;

  @override
  Future<CharacterPersonaGenerationCheckpoint?> loadForBook(
    int bookId, {
    DateTime? now,
  }) async =>
      null;

  @override
  Future<void> save(CharacterPersonaGenerationCheckpoint checkpoint) async {}

  @override
  Future<void> deleteForBook(int bookId) async {}
}

class _RecordingAgentService extends AIAgentService {
  final List<List<ChatMessage>> recordedHistories = [];
  int replyCounter = 0;

  _RecordingAgentService({
    required super.aiService,
    required super.database,
  });

  @override
  Stream<AgentEvent> send(
    AiPromptDraft inputDraft, {
    required AgentContext context,
    List<ChatMessage> history = const [],
    AiPersona? persona,
    AIRequestCancellation? cancellation,
  }) async* {
    recordedHistories.add(List<ChatMessage>.from(history));
    replyCounter++;
    yield AgentEvent.done('回答 #$replyCounter：${inputDraft.instruction}');
  }
}

void main() {
  group('PDF parser outline, metadata, and isolate extraction', () {
    test('extracts document metadata, native outline titles, and page texts',
        () async {
      final tempDir = await Directory.systemTemp.createTemp('pdf_batch2_test_');
      addTearDown(() => tempDir.delete(recursive: true));
      final pdfPath = p.join(tempDir.path, 'fallback_name.pdf');

      final document = PdfDocument();
      document.documentInformation.title = '深入理解系统';
      document.documentInformation.author = '张三';

      final page1 = document.pages.add();
      page1.graphics.drawString(
        'Preface page content',
        PdfStandardFont(PdfFontFamily.helvetica, 12),
      );
      document.pages.add().graphics.drawString(
            'Second page body',
            PdfStandardFont(PdfFontFamily.helvetica, 12),
          );
      final page3 = document.pages.add();
      page3.graphics.drawString(
        'Final chapter content',
        PdfStandardFont(PdfFontFamily.helvetica, 12),
      );

      final bm1 = document.bookmarks.add('Preface');
      bm1.destination = PdfDestination(page1, const Offset(0, 0));
      final sub = bm1.add('Sub Section');
      sub.destination = PdfDestination(page3, const Offset(0, 0));

      final bytes = await document.save();
      document.dispose();
      await File(pdfPath).writeAsBytes(bytes, flush: true);

      final parsed = await PdfParser.parseFile(pdfPath, extractText: false);
      expect(parsed.metadata.title, '深入理解系统');
      expect(parsed.metadata.author, '张三');
      expect(parsed.chapters.length, 3);
      expect(parsed.chapters[0].title, '第 1 页 · Preface');
      expect(parsed.chapters[1].title, '第 2 页');
      expect(parsed.chapters[2].title, '第 3 页 · Sub Section');

      final extracted = await PdfParser.extractPageTexts(pdfPath, [0, 2]);
      expect(extracted[0], contains('Preface page content'));
      expect(extracted[2], contains('Final chapter content'));
    });
  });

  group('PDF dark invert & selection bar', () {
    test('pdfDarkInvertMatrix maps white to dark gray and black to light gray',
        () {
      final matrix = pdfDarkInvertMatrix();
      final whiteOut = matrix[0] * 255 + matrix[4];
      final blackOut = matrix[0] * 0 + matrix[4];
      expect(whiteOut, lessThan(35));
      expect(whiteOut, greaterThan(10));
      expect(blackOut, greaterThan(215));
      expect(blackOut, lessThan(245));
      expect(matrix[18], 1);
    });

    testWidgets('PdfPageEffects applies dark invert filter without stacking',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: PdfPageEffects(
            cropAmount: 0,
            contrast: 1.4,
            invertColors: true,
            child: SizedBox(),
          ),
        ),
      );

      expect(find.byKey(const Key('pdf-invert-filter')), findsOneWidget);
      expect(find.byKey(const Key('pdf-contrast-filter')), findsNothing);
    });

    testWidgets(
        'PdfSelectionActionBar supports copy, note, vocab, translate, AI',
        (tester) async {
      var copied = 0;
      var noted = 0;
      var lookedUp = 0;
      var translated = 0;
      var askedAi = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: PdfSelectionActionBar(
                  onCopy: () => copied++,
                  onNote: () => noted++,
                  onVocabulary: () => lookedUp++,
                  onTranslate: () => translated++,
                  onAi: () => askedAi++,
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.byTooltip('复制'));
      await tester.tap(find.byKey(const Key('pdf-note-action')));
      await tester.tap(find.byKey(const Key('pdf-vocabulary-action')));
      await tester.tap(find.byKey(const Key('pdf-translation-action')));
      await tester.tap(find.byKey(const Key('pdf-ai-action')));

      expect(copied, 1);
      expect(noted, 1);
      expect(lookedUp, 1);
      expect(translated, 1);
      expect(askedAi, 1);
      expect(tester.takeException(), isNull);
    });

    test('pdfInvertInDarkMode preference persists across container reloads',
        () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();

      final c1 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      expect(c1.read(preferencesProvider).pdfInvertInDarkMode, isTrue);
      c1.read(preferencesProvider.notifier).updatePdfInvertInDarkMode(false);
      expect(c1.read(preferencesProvider).pdfInvertInDarkMode, isFalse);
      c1.dispose();

      final c2 = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      expect(c2.read(preferencesProvider).pdfInvertInDarkMode, isFalse);
      c2.dispose();
    });
  });

  group('AI chat provider switch, regenerate, copy, and save-as-note', () {
    test('controller switches provider and regenerates without stale reply',
        () async {
      final db = AppDatabase.connect(NativeDatabase.memory());
      addTearDown(db.close);
      final aiDao = AiDao(db);
      final aiService = AIService(aiDao);
      addTearDown(aiService.dispose);

      final p1Id = await aiService.saveProvider(
        AiProvidersCompanion.insert(
          name: 'Fast Provider',
          type: 'openai',
          baseUrl: 'https://example.com/v1',
          modelName: 'fast-model',
        ),
        makeDefault: true,
      );
      final p2Id = await aiService.saveProvider(
        AiProvidersCompanion.insert(
          name: 'Pro Provider',
          type: 'openai',
          baseUrl: 'https://example.com/v1',
          modelName: 'pro-model',
        ),
      );

      final agentService = _RecordingAgentService(
        aiService: aiService,
        database: db,
      );
      final feedbacks = <String>[];
      var providerMissingCount = 0;

      final controller = AiChatController(
        aiService: aiService,
        agentService: agentService,
        assetService:
            AIAssetService(aiService: aiService, bookDao: BookDao(db)),
        personaSelectionStore: MemoryAiPersonaSelectionStore(),
        readBaseAgentContext: () => null,
        readChapterContent: () => null,
        readInitialDraft: () => null,
        onConfirmUnreadAccess: ({reason}) async => false,
        onProviderMissing: () => providerMissingCount++,
        onFeedback: (msg, {hideCurrent = false}) => feedbacks.add(msg),
        onScrollToBottom: ({animated = true, force = false}) {},
      );
      addTearDown(controller.dispose);

      await controller.initConversation();
      expect(controller.activeProvider?.id, p1Id);
      expect(controller.providers.length, 2);

      // 切换模型
      final secondProvider =
          controller.providers.firstWhere((item) => item.id == p2Id);
      await controller.switchProvider(secondProvider);
      expect(controller.activeProvider?.id, p2Id);
      expect(feedbacks.last, contains('Pro Provider'));

      // 发送首条提问，随后重新生成：模型历史不应带入已废弃的首轮旧答复，
      // 数据库中也应替换旧 assistant 行而不是残留两条答复。
      await controller.sendText('解释这段话');
      expect(controller.messages.length, 2);
      expect(controller.messages.last.content, '回答 #1：解释这段话');
      expect(controller.canRegenerateMessage(controller.messages.last), isTrue);

      await controller.regenerateMessage(controller.messages.last);
      expect(controller.messages.length, 2);
      expect(controller.messages.last.content, '回答 #2：解释这段话');
      expect(agentService.recordedHistories.length, 2);
      expect(agentService.recordedHistories[1], isEmpty);
      final persistedAfterRegen =
          await aiService.getMessages(controller.conversationId!);
      expect(persistedAfterRegen.length, 2);
      expect(persistedAfterRegen.last.role, 'assistant');
      expect(persistedAfterRegen.last.content, '回答 #2：解释这段话');

      // 并发双击重新生成：防重锁应保证仅触发一次重新生成，数据库仍为 2 条。
      final targetForDoubleTap = controller.messages.last;
      await Future.wait([
        controller.regenerateMessage(targetForDoubleTap),
        controller.regenerateMessage(targetForDoubleTap),
      ]);
      expect(agentService.recordedHistories.length, 3);
      expect(controller.messages.length, 2);
      expect(controller.messages.last.content, '回答 #3：解释这段话');
      expect(
        (await aiService.getMessages(controller.conversationId!)).length,
        2,
      );

      // 第二轮对话后，只允许重新生成最新一条助手消息，不允许改写历史旧气泡。
      await controller.sendText('再举个例子');
      expect(controller.messages.length, 4);
      expect(controller.canRegenerateMessage(controller.messages[1]), isFalse);
      expect(controller.canRegenerateMessage(controller.messages[3]), isTrue);

      // 若前置校验失败（如默认模型已被删除），重新生成不应先抹掉原气泡。
      await aiService.deleteProvider(p1Id);
      await aiService.deleteProvider(p2Id);
      await controller.regenerateMessage(controller.messages.last);
      expect(providerMissingCount, 1);
      expect(controller.messages.length, 4);
      expect(controller.messages.last.content, '回答 #4：再举个例子');
    });

    testWidgets(
        'AiChatPanel switches model in sheet, copies answer, and saves as book note',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final db = AppDatabase.connect(NativeDatabase.memory());
      addTearDown(db.close);

      final bookId = await db.into(db.books).insert(
            BooksCompanion.insert(
              title: '红楼梦',
              filePath: '/tmp/hlm.txt',
              format: 'txt',
              fileSize: 10,
            ),
          );
      final chapterId = await db.into(db.chapters).insert(
            ChaptersCompanion.insert(
              bookId: bookId,
              title: '第一回',
              contentIndex: 0,
              sortOrder: 0,
              content: const Value('正文内容'),
            ),
          );

      final aiService = AIService(AiDao(db));
      addTearDown(aiService.dispose);
      await aiService.saveProvider(
        AiProvidersCompanion.insert(
          name: 'Flash',
          type: 'openai',
          baseUrl: 'https://example.com/v1',
          modelName: 'flash-1',
        ),
        makeDefault: true,
      );
      final proId = await aiService.saveProvider(
        AiProvidersCompanion.insert(
          name: 'Pro',
          type: 'openai',
          baseUrl: 'https://example.com/v1',
          modelName: 'pro-1',
        ),
      );
      final agentService = _RecordingAgentService(
        aiService: aiService,
        database: db,
      );

      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        );
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            databaseProvider.overrideWithValue(db),
            aiServiceProvider.overrideWithValue(aiService),
            aiAgentServiceProvider.overrideWithValue(agentService),
            characterPersonaCheckpointStoreProvider.overrideWithValue(
              _NoopCheckpointStore(),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: AiChatPanel(
                initialDraft: const AiPromptDraft(
                  instruction: '解释这段选文',
                  attachments: [
                    AiAttachment(
                      id: 'sel-1',
                      title: '选中原文',
                      content: '甄士隐梦幻识通灵',
                      kind: AiAttachment.selectionKind,
                    ),
                  ],
                ),
                agentContext: AgentContext(
                  bookId: bookId,
                  bookTitle: '红楼梦',
                  currentChapterId: chapterId,
                  currentChapterTitle: '第一回',
                  selectedText: '甄士隐梦幻识通灵',
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 1. 首轮带选文附件的问答：复制与存为本书笔记应附带该轮选文。
      expect(find.byType(AiMessageBubble), findsNWidgets(2));
      expect(find.byKey(const Key('ai-msg-copy')), findsOneWidget);
      expect(find.byKey(const Key('ai-msg-save-note')), findsOneWidget);
      expect(find.byKey(const Key('ai-msg-regenerate')), findsOneWidget);

      await tester.tap(find.byKey(const Key('ai-msg-copy')));
      await tester.pumpAndSettle();
      expect(copiedText, '回答 #1：解释这段选文');

      await tester.tap(find.byKey(const Key('ai-msg-save-note')));
      await tester.pumpAndSettle();

      final firstSaved = await NoteDao(db).getNotesForBook(bookId);
      expect(firstSaved.length, 1);
      expect(firstSaved.first.chapterId, chapterId);
      expect(firstSaved.first.selectedText, '甄士隐梦幻识通灵');
      expect(firstSaved.first.content, '回答 #1：解释这段选文');

      // 2. 面板内切换模型
      expect(find.byKey(const Key('ai-chat-model-switcher')), findsOneWidget);
      expect(find.text('Flash · flash-1'), findsOneWidget);
      await tester.tap(find.byKey(const Key('ai-chat-model-switcher')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('ai-provider-option-$proId')));
      await tester.pumpAndSettle();
      expect(find.text('Pro · pro-1'), findsOneWidget);
      expect(find.textContaining('已切换模型'), findsOneWidget);

      // 等切换模型提示 SnackBar 自动消失，避免遮挡底部发送按钮。
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // 3. 追问无选文附件的普通问题：仅最新气泡显示重新生成，
      //    存为笔记时不应错误沿用面板打开时旧的 initial selectedText。
      await tester.enterText(find.byType(TextField), '通灵宝玉后来去了哪');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();

      expect(find.byType(AiMessageBubble), findsNWidgets(4));
      expect(find.byKey(const Key('ai-msg-regenerate')), findsOneWidget);

      await tester.tap(find.byKey(const Key('ai-msg-save-note')).last);
      await tester.pumpAndSettle();

      final savedNotes = await NoteDao(db).getNotesForBook(bookId);
      expect(savedNotes.length, 2);
      final followUpNote = savedNotes.firstWhere(
        (note) => note.content == '回答 #2：通灵宝玉后来去了哪',
      );
      expect(followUpNote.chapterId, chapterId);
      expect(followUpNote.selectedText, isNull);
    });
  });
}
