import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/database/app_database.dart';
import 'package:yunchuang/database/daos/ai_dao.dart';
import 'package:yunchuang/database/daos/book_dao.dart';
import 'package:yunchuang/providers/ai/agent_models.dart';
import 'package:yunchuang/providers/ai/ai_agent_service.dart';
import 'package:yunchuang/providers/ai/ai_asset_service.dart';
import 'package:yunchuang/providers/ai/ai_persona_selection_store.dart';
import 'package:yunchuang/providers/ai/ai_provider.dart';
import 'package:yunchuang/providers/ai/ai_service.dart';
import 'package:yunchuang/widgets/ai_chat/ai_chat_controller.dart';
import 'package:yunchuang/widgets/ai_chat/chat_message.dart';

class _StubProvider implements AIProvider {
  @override
  String get name => 'stub';

  @override
  String get type => 'stub';

  @override
  Future<String> chat(String message, {List<ChatMessage>? history}) async => '';

  @override
  Stream<String> chatStream(String message, {List<ChatMessage>? history}) =>
      const Stream.empty();

  @override
  Future<String> complete(String prompt) async => '';

  @override
  Future<bool> testConnection() async => true;
}

class _FakeAIService extends AIService {
  bool hasProvider;
  bool failAssistantAppend = false;

  _FakeAIService(AppDatabase db, {this.hasProvider = true}) : super(AiDao(db));

  @override
  Future<AIProvider?> getDefaultProvider() async =>
      hasProvider ? _StubProvider() : null;

  @override
  Future<void> appendMessage(
    int conversationId,
    String role,
    String content, {
    String? metadataJson,
  }) async {
    if (role == 'assistant' && failAssistantAppend) {
      throw StateError('disk full');
    }
    await super.appendMessage(
      conversationId,
      role,
      content,
      metadataJson: metadataJson,
    );
  }
}

class _FakeAgentService extends AIAgentService {
  final Stream<AgentEvent> Function(
    AiPromptDraft draft,
    AgentContext context,
    List<ChatMessage> history,
  ) onSend;

  _FakeAgentService({
    required super.aiService,
    required super.database,
    required this.onSend,
  });

  @override
  Stream<AgentEvent> send(
    AiPromptDraft inputDraft, {
    required AgentContext context,
    List<ChatMessage> history = const [],
    AiPersona? persona,
    AIRequestCancellation? cancellation,
  }) =>
      onSend(inputDraft, context, history);
}

void main() {
  test('blocks send when provider is missing without accepting input',
      () async {
    final db = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(db.close);
    final aiService = _FakeAIService(db, hasProvider: false);
    final agentService = _FakeAgentService(
      aiService: aiService,
      database: db,
      onSend: (_, __, ___) => const Stream.empty(),
    );
    var providerMissingCount = 0;
    var accepted = false;

    final controller = AiChatController(
      aiService: aiService,
      agentService: agentService,
      assetService: AIAssetService(aiService: aiService, bookDao: BookDao(db)),
      personaSelectionStore: MemoryAiPersonaSelectionStore(),
      readBaseAgentContext: () => null,
      readChapterContent: () => null,
      readInitialDraft: () => null,
      onConfirmUnreadAccess: ({reason}) async => false,
      onProviderMissing: () => providerMissingCount++,
      onFeedback: (_, {hideCurrent = false}) {},
      onScrollToBottom: ({animated = true, force = false}) {},
    );
    addTearDown(controller.dispose);

    await controller.initConversation();
    expect(controller.initializing, isFalse);
    expect(controller.hasProvider, isFalse);

    await controller.sendText('测试问题', onAccepted: () => accepted = true);
    expect(providerMissingCount, 1);
    expect(accepted, isFalse);
    expect(controller.messages, isEmpty);
    expect(controller.conversationId, isNull);
  });

  test('marks unsaved assistant reply on DB failure and retries before send',
      () async {
    final db = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(db.close);
    final aiService = _FakeAIService(db)..failAssistantAppend = true;
    var callCount = 0;
    final agentService = _FakeAgentService(
      aiService: aiService,
      database: db,
      onSend: (draft, context, history) async* {
        callCount++;
        yield AgentEvent.done('回答 #$callCount');
      },
    );
    final feedbacks = <String>[];

    final controller = AiChatController(
      aiService: aiService,
      agentService: agentService,
      assetService: AIAssetService(aiService: aiService, bookDao: BookDao(db)),
      personaSelectionStore: MemoryAiPersonaSelectionStore(),
      readBaseAgentContext: () => null,
      readChapterContent: () => null,
      readInitialDraft: () => null,
      onConfirmUnreadAccess: ({reason}) async => false,
      onProviderMissing: () {},
      onFeedback: (msg, {hideCurrent = false}) => feedbacks.add(msg),
      onScrollToBottom: ({animated = true, force = false}) {},
    );
    addTearDown(controller.dispose);

    await controller.initConversation();
    await controller.sendText('第一问');
    expect(controller.messages.last.content, '回答 #1');
    expect(controller.messages.last.isUnsaved, isTrue);
    expect(controller.hasUnsavedAssistantMessages, isTrue);

    aiService.failAssistantAppend = false;
    await controller.sendText('第二问');
    expect(controller.hasUnsavedAssistantMessages, isFalse);
    expect(feedbacks, contains('未保存的回答已自动补存'));
    final stored = await aiService.getMessages(controller.conversationId!);
    expect(stored.map((m) => m.content), ['第一问', '回答 #1', '第二问', '回答 #2']);
  });

  test('unread confirmation retries once with unreadContentAuthorized',
      () async {
    final db = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(db.close);
    await db.into(db.books).insert(
          const BooksCompanion(
            id: Value(1),
            title: Value('询问测试书'),
            filePath: Value('memory://ask.txt'),
            format: Value('txt'),
            fileSize: Value(10),
          ),
        );
    final aiService = _FakeAIService(db);
    final observedContexts = <AgentContext>[];
    final agentService = _FakeAgentService(
      aiService: aiService,
      database: db,
      onSend: (draft, context, history) async* {
        observedContexts.add(context);
        if (!context.unreadContentAuthorized) {
          yield const AgentEvent.status('检测到未读内容', {
            'tool': 'search_current_book',
            'result': {
              'spoilerBlocked': true,
              'requiresConfirmation': true,
            },
          });
          return;
        }
        yield const AgentEvent.done('获准后的全书回答');
      },
    );

    final controller = AiChatController(
      aiService: aiService,
      agentService: agentService,
      assetService: AIAssetService(aiService: aiService, bookDao: BookDao(db)),
      personaSelectionStore: MemoryAiPersonaSelectionStore(),
      readBaseAgentContext: () => const AgentContext(
        bookId: 1,
        spoilerProtectionLevel: SpoilerProtectionLevel.ask,
      ),
      readChapterContent: () => '已读内容',
      readInitialDraft: () => null,
      onConfirmUnreadAccess: ({reason}) async => true,
      onProviderMissing: () {},
      onFeedback: (_, {hideCurrent = false}) {},
      onScrollToBottom: ({animated = true, force = false}) {},
    );
    addTearDown(controller.dispose);

    await controller.initConversation();
    await controller.sendText('结局是什么');

    expect(observedContexts, hasLength(2));
    expect(observedContexts[0].unreadContentAuthorized, isFalse);
    expect(observedContexts[1].unreadContentAuthorized, isTrue);
    expect(controller.messages.last.content, '获准后的全书回答');
  });

  test('buildModelHistory stops before privileged turns in strict mode',
      () async {
    final db = AppDatabase.connect(NativeDatabase.memory());
    addTearDown(db.close);
    await db.into(db.books).insert(
          const BooksCompanion(
            id: Value(7),
            title: Value('防剧透测试书'),
            filePath: Value('memory://spoiler.txt'),
            format: Value('txt'),
            fileSize: Value(10),
          ),
        );
    final aiService = _FakeAIService(db);
    final convId = await aiService.createConversation('测试', bookId: 7);
    final privilegedMeta = jsonEncode({
      AiHistoryScope.metadataKey: const AiHistoryScope(
        bookId: 7,
        chapterId: 1,
        position: 0.5,
        includesUnboundedText: true,
      ).toJson(),
    });
    final strictMeta = jsonEncode({
      AiHistoryScope.metadataKey: const AiHistoryScope(
        bookId: 7,
        chapterId: 1,
        position: 0.5,
        includesUnboundedText: false,
      ).toJson(),
    });
    await aiService.appendMessage(
      convId,
      'user',
      '全书问题',
      metadataJson: privilegedMeta,
    );
    await aiService.appendMessage(
      convId,
      'assistant',
      '包含剧透的回答',
      metadataJson: privilegedMeta,
    );
    await aiService.appendMessage(
      convId,
      'user',
      '已读问题',
      metadataJson: strictMeta,
    );
    await aiService.appendMessage(
      convId,
      'assistant',
      '安全回答',
      metadataJson: strictMeta,
    );

    final agentService = _FakeAgentService(
      aiService: aiService,
      database: db,
      onSend: (_, __, ___) => const Stream.empty(),
    );
    final controller = AiChatController(
      aiService: aiService,
      agentService: agentService,
      assetService: AIAssetService(aiService: aiService, bookDao: BookDao(db)),
      personaSelectionStore: MemoryAiPersonaSelectionStore(),
      readBaseAgentContext: () => const AgentContext(
        bookId: 7,
        currentChapterId: 1,
        currentPosition: 0.5,
        spoilerProtectionLevel: SpoilerProtectionLevel.strict,
      ),
      readChapterContent: () => '已读',
      readInitialDraft: () => null,
      onConfirmUnreadAccess: ({reason}) async => false,
      onProviderMissing: () {},
      onFeedback: (_, {hideCurrent = false}) {},
      onScrollToBottom: ({animated = true, force = false}) {},
    );
    addTearDown(controller.dispose);

    await controller.initConversation();
    const currentUser = ChatMsg(role: 'user', content: '新问题');
    final history = controller.buildModelHistory(
      currentUser,
      controller.agentContext,
    );
    expect(history.map((m) => m.content), ['已读问题', '安全回答']);
  });
}
