import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../../database/app_database.dart';
import '../../providers/ai/agent_models.dart';
import '../../providers/ai/ai_agent_service.dart';
import '../../providers/ai/ai_asset_service.dart';
import '../../providers/ai/ai_http.dart';
import '../../providers/ai/ai_persona_selection_store.dart';
import '../../providers/ai/ai_provider.dart';
import '../../providers/ai/ai_service.dart';
import 'agent_source_parsing.dart';
import 'chat_message.dart';

/// `AiChatPanel` 的状态机与业务控制器。
///
/// 承接会话初始化、Provider 可用性校验、流式发送/取消/重试、防剧透历史裁剪、
/// 未落库回答自动补存以及会话/人格 CRUD，使核心状态脱离 Widget `setState` 可独立单测。
class AiChatController extends ChangeNotifier {
  static const _streamRenderInterval = Duration(milliseconds: 50);

  final AIService aiService;
  final AIAgentService agentService;
  final AIAssetService assetService;
  final AiPersonaSelectionStore personaSelectionStore;

  final AgentContext? Function() readBaseAgentContext;
  final String? Function() readChapterContent;
  final AiPromptDraft? Function() readInitialDraft;

  final Future<bool> Function({String? reason}) onConfirmUnreadAccess;
  final VoidCallback onProviderMissing;
  final void Function(String message, {bool hideCurrent}) onFeedback;
  final void Function({bool animated, bool force}) onScrollToBottom;

  final List<ChatMsg> _messages = [];
  final Set<String> _expandedAttachments = {};
  final List<String> _toolEvents = [];
  final List<AiSourceReference> _sourceReferences = [];

  bool _initializing = true;
  String? _initializationError;
  bool _hasProvider = true;
  bool _initialDraftConsumed = false;
  bool _loading = false;
  bool _regenerating = false;
  bool _switchingConversation = false;
  bool _persistingPendingMessages = false;
  int? _conversationId;
  List<AiConversation> _conversations = const [];
  List<AiProvider> _providers = const [];
  AiProvider? _activeProvider;
  List<AiPersona> _personas = const [];
  AiPersona? _selectedPersona;
  CharacterPersonaGenerationCheckpoint? _characterPersonaCheckpoint;
  AIRequestCancellation? _activeCancellation;
  Timer? _activeStreamRenderTimer;
  int _sendRequestId = 0;
  int _conversationLoadRequestId = 0;
  int _initializationRequestId = 0;
  late SpoilerProtectionLevel _spoilerProtectionLevel;
  bool _disposed = false;

  AiChatController({
    required this.aiService,
    required this.agentService,
    required this.assetService,
    required this.personaSelectionStore,
    required this.readBaseAgentContext,
    required this.readChapterContent,
    required this.readInitialDraft,
    required this.onConfirmUnreadAccess,
    required this.onProviderMissing,
    required this.onFeedback,
    required this.onScrollToBottom,
    SpoilerProtectionLevel? initialSpoilerProtectionLevel,
  }) : _spoilerProtectionLevel = initialSpoilerProtectionLevel ??
            readBaseAgentContext()?.spoilerProtectionLevel ??
            SpoilerProtectionLevel.strict;

  bool get initializing => _initializing;
  String? get initializationError => _initializationError;
  bool get hasProvider => _hasProvider;
  bool get loading => _loading;
  bool get switchingConversation => _switchingConversation;
  bool get persistingPendingMessages => _persistingPendingMessages;
  int? get conversationId => _conversationId;
  List<AiConversation> get conversations => _conversations;
  List<AiProvider> get providers => _providers;
  AiProvider? get activeProvider => _activeProvider;
  List<AiPersona> get personas => _personas;
  AiPersona? get selectedPersona => _selectedPersona;
  CharacterPersonaGenerationCheckpoint? get characterPersonaCheckpoint =>
      _characterPersonaCheckpoint;
  SpoilerProtectionLevel get spoilerProtectionLevel => _spoilerProtectionLevel;
  List<ChatMsg> get messages => List.unmodifiable(_messages);
  bool isAttachmentExpanded(String attachmentId) =>
      _expandedAttachments.contains(attachmentId);

  bool get canStartSend =>
      !_initializing &&
      _initializationError == null &&
      !_loading &&
      !_regenerating &&
      !_switchingConversation &&
      !_persistingPendingMessages &&
      !_messages.any((message) => message.isPersisting);

  bool get hasUnsavedAssistantMessages =>
      _messages.any((message) => message.isUnsaved);

  AgentContext get agentContext =>
      (readBaseAgentContext() ?? const AgentContext()).copyWith(
        currentChapterContent: readChapterContent(),
        spoilerProtectionLevel: _spoilerProtectionLevel,
      );

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void setSpoilerProtectionLevel(SpoilerProtectionLevel level) {
    if (_spoilerProtectionLevel == level) return;
    _spoilerProtectionLevel = level;
    _notify();
  }

  void setCharacterPersonaCheckpoint(
    CharacterPersonaGenerationCheckpoint? checkpoint,
  ) {
    _characterPersonaCheckpoint = checkpoint;
    _notify();
  }

  void toggleAttachmentExpanded(String attachmentId) {
    if (!_expandedAttachments.remove(attachmentId)) {
      _expandedAttachments.add(attachmentId);
    }
    _notify();
  }

  AiPersona? findPersona(int? id) => _findPersona(_personas, id);

  AiPersona? _findPersona(List<AiPersona> personas, int? id) {
    if (id == null) return null;
    return personas.where((persona) => persona.id == id).firstOrNull;
  }

  Future<void> initConversation() async {
    final requestId = ++_initializationRequestId;
    _initializing = true;
    _initializationError = null;
    _notify();

    try {
      final bookId = agentContext.bookId;
      final preferredPersonaId = personaSelectionStore.read(bookId);
      final results = await Future.wait<Object?>([
        aiService.getConversations(bookId: bookId),
        aiService.getPersonas(bookId: bookId),
        bookId == null
            ? Future<CharacterPersonaGenerationCheckpoint?>.value()
            : assetService.loadCharacterPersonaCheckpoint(bookId),
        aiService.getDefaultProvider(),
        _loadProvidersSafe(),
        _loadDefaultProviderConfigSafe(),
      ]);
      final conversations = results[0] as List<AiConversation>;
      final personas = results[1] as List<AiPersona>;
      final checkpoint = results[2] as CharacterPersonaGenerationCheckpoint?;
      final hasProvider = results[3] != null;
      final providers = results[4] as List<AiProvider>;
      final activeProvider = results[5] as AiProvider?;
      final selectedPersona = _findPersona(personas, preferredPersonaId);
      if (preferredPersonaId != null && selectedPersona == null) {
        try {
          await personaSelectionStore.write(bookId, null);
        } catch (_) {
          // A stale preference must not prevent the chat panel from opening.
        }
      }
      final conversationId =
          conversations.isEmpty ? null : conversations.first.id;
      final messages = conversationId == null
          ? const <AiMessage>[]
          : await aiService.getMessages(conversationId);
      if (_disposed || requestId != _initializationRequestId) return;
      _conversations = conversations;
      _providers = providers;
      _activeProvider = activeProvider;
      _personas = personas;
      _selectedPersona = selectedPersona;
      _conversationId = conversationId;
      _characterPersonaCheckpoint = checkpoint;
      _hasProvider = hasProvider;
      _messages
        ..clear()
        ..addAll(messages.map(_fromDbMessage));
      _initializing = false;
      _initializationError = null;
      _notify();
      _sendInitialDraftOnce();
    } catch (error) {
      if (_disposed || requestId != _initializationRequestId) return;
      _initializing = false;
      _initializationError = describeAIError(error);
      _notify();
    }
  }

  /// 发送前确认默认 Provider 还在。每次都查一遍数据库而不信 [_hasProvider]
  /// 缓存：用户可能刚从设置页配好回来，也可能刚把它删了。
  Future<bool> ensureProviderConfigured() async {
    final bool hasProvider;
    try {
      hasProvider = await aiService.getDefaultProvider() != null;
    } catch (_) {
      // 查不到就放行，让真正的请求去报错，错误信息更具体。
      return true;
    }
    if (_disposed) return false;
    if (hasProvider != _hasProvider) {
      _hasProvider = hasProvider;
      _notify();
    }
    if (hasProvider) return true;
    onProviderMissing();
    return false;
  }

  Future<void> refreshProviderAvailability() async {
    try {
      final results = await Future.wait<Object?>([
        aiService.getDefaultProvider(),
        _loadProvidersSafe(),
        _loadDefaultProviderConfigSafe(),
      ]);
      final hasProvider = results[0] != null;
      final providers = results[1] as List<AiProvider>;
      final activeProvider = results[2] as AiProvider?;
      if (_disposed) return;
      _hasProvider = hasProvider;
      _providers = providers;
      _activeProvider = activeProvider;
      _notify();
    } catch (_) {
      // 留着当前状态，发送时还会再查一次。
    }
  }

  Future<void> switchProvider(AiProvider provider) async {
    if (_loading) return;
    try {
      await aiService.setDefaultProvider(provider.id);
      if (_disposed) return;
      await refreshProviderAvailability();
      if (_disposed) return;
      final model = provider.modelName.trim();
      final label = model.isEmpty ? provider.name : '${provider.name}（$model）';
      onFeedback('已切换模型：$label', hideCurrent: true);
    } catch (error) {
      if (_disposed) return;
      onFeedback('切换模型失败：${describeAIError(error)}', hideCurrent: true);
    }
  }

  Future<List<AiProvider>> _loadProvidersSafe() async {
    try {
      return await aiService.getProviders();
    } catch (_) {
      return const [];
    }
  }

  Future<AiProvider?> _loadDefaultProviderConfigSafe() async {
    try {
      return await aiService.getDefaultProviderConfig();
    } catch (_) {
      return null;
    }
  }

  void _sendInitialDraftOnce() {
    if (_initialDraftConsumed) return;
    _initialDraftConsumed = true;
    final initial = readInitialDraft();
    if (initial != null) unawaited(sendDraft(initial));
  }

  ChatMsg _fromDbMessage(AiMessage message) {
    return ChatMsg(
      role: message.role,
      content: message.content,
      attachments: AiPromptDraft.attachmentsFromMetadata(message.metadataJson),
      toolEvents: toolEventsFromMetadata(message.metadataJson),
      sourceReferences: AiSourceReference.fromMetadata(message.metadataJson),
      readingScope: AiHistoryScope.fromMetadata(message.metadataJson),
    );
  }

  Future<void> refreshConversations() async {
    final conversations =
        await aiService.getConversations(bookId: agentContext.bookId);
    if (_disposed) return;
    _conversations = conversations;
    _notify();
  }

  Future<void> refreshPersonas() async {
    final personas = await aiService.getPersonas(bookId: agentContext.bookId);
    final selectedPersona = _findPersona(personas, _selectedPersona?.id);
    if (_selectedPersona != null && selectedPersona == null) {
      try {
        await personaSelectionStore.write(agentContext.bookId, null);
      } catch (_) {
        // Keep the refreshed list usable even if preference cleanup fails.
      }
    }
    if (_disposed) return;
    _personas = personas;
    _selectedPersona = selectedPersona;
    _notify();
  }

  Future<void> selectPersona(
    AiPersona? persona, {
    String failurePrefix = '人格选择已生效，但保存失败：',
  }) async {
    _selectedPersona = persona;
    _notify();
    try {
      await personaSelectionStore.write(agentContext.bookId, persona?.id);
    } catch (error) {
      if (_disposed) return;
      onFeedback('$failurePrefix${describeAIError(error)}', hideCurrent: false);
    }
  }

  Future<void> createCustomPersona({
    required String name,
    required String systemPrompt,
  }) async {
    try {
      await assetService.createCustomPersona(
        name: name,
        systemPrompt: systemPrompt,
        bookId: agentContext.bookId,
      );
    } catch (error) {
      if (_disposed) return;
      onFeedback('创建人格失败：${describeAIError(error)}', hideCurrent: false);
      return;
    }
    if (_disposed) return;
    try {
      await refreshPersonas();
    } catch (error) {
      if (_disposed) return;
      onFeedback(
        '人格已创建，但刷新列表失败：${describeAIError(error)}',
        hideCurrent: false,
      );
    }
  }

  Future<void> saveEditedPersona(
    int personaId, {
    required String name,
    required String systemPrompt,
    required String documentMarkdown,
  }) async {
    try {
      await aiService.savePersona(
        AiPersonasCompanion(
          name: Value(name),
          systemPrompt: Value(systemPrompt),
          documentMarkdown: Value(documentMarkdown),
          updatedAt: Value(DateTime.now()),
        ),
        personaId: personaId,
      );
      if (_disposed) return;
      await refreshPersonas();
      if (_disposed) return;
      onFeedback('人格已保存', hideCurrent: false);
    } catch (error) {
      if (_disposed) return;
      onFeedback('保存人格失败：${describeAIError(error)}', hideCurrent: false);
    }
  }

  Future<void> discardCharacterPersonaCheckpoint() async {
    final checkpoint = _characterPersonaCheckpoint;
    if (checkpoint == null) return;
    try {
      await assetService.deleteCharacterPersonaCheckpoint(checkpoint.bookId);
      if (_disposed) return;
      _characterPersonaCheckpoint = null;
      _notify();
      onFeedback('已删除未完成的角色人格进度', hideCurrent: false);
    } catch (error) {
      if (_disposed) return;
      onFeedback('删除失败：$error', hideCurrent: false);
    }
  }

  /// 发送纯文本消息；成功通过前置检查时回调 [onAccepted]（例如清空输入框）。
  Future<void> sendText(String rawText, {VoidCallback? onAccepted}) async {
    final text = rawText.trim();
    if (text.isEmpty || !canStartSend) return;
    if (hasUnsavedAssistantMessages &&
        !await persistPendingAssistantMessages()) {
      return;
    }
    if (!canStartSend) return;
    // 没配 Provider 时发不出去；输入框里的话留着，别让人再打一遍。
    if (!await ensureProviderConfigured()) return;
    if (_disposed || !canStartSend) return;
    onAccepted?.call();
    await sendDraft(
      AiPromptDraft(instruction: text),
      pendingPersistenceChecked: true,
      providerChecked: true,
    );
  }

  Future<void> sendChapterShortcut(String instruction) async {
    var requestContext = agentContext;
    var authorized = false;
    if (requestContext.spoilerProtectionLevel == SpoilerProtectionLevel.ask &&
        !requestContext.includesWholeCurrentChapter) {
      authorized = await onConfirmUnreadAccess(
        reason: '此操作可以使用本章未读正文。本次是否允许？',
      );
      if (_disposed || !canStartSend) return;
      requestContext = agentContext.copyWith(
        chapterUnreadContentAuthorized: authorized,
      );
    }
    final chapter = requestContext.allowedChapterContent;
    if (chapter.trim().isEmpty) {
      onFeedback('当前没有可用的章节正文，请先阅读本章的一部分。', hideCurrent: false);
      return;
    }
    await sendDraft(
      AiPromptDraft(
        instruction: instruction,
        attachments: [
          AiAttachment(
            id: 'chapter-${DateTime.now().microsecondsSinceEpoch}',
            title:
                requestContext.includesWholeCurrentChapter ? '本章内容' : '本章已读内容',
            content: chapter,
            kind: AiAttachment.chapterKind,
          ),
        ],
      ),
      chapterUnreadContentAuthorized: authorized,
    );
  }

  Future<void> sendDraft(
    AiPromptDraft draft, {
    ChatMsg? existingUserMessage,
    bool userAlreadyPersisted = false,
    bool pendingPersistenceChecked = false,
    bool providerChecked = false,
    bool unreadContentAuthorized = false,
    bool chapterUnreadContentAuthorized = false,
  }) async {
    if (draft.instruction.trim().isEmpty || !canStartSend) {
      return;
    }
    if (!pendingPersistenceChecked &&
        hasUnsavedAssistantMessages &&
        !await persistPendingAssistantMessages()) {
      return;
    }
    if (!canStartSend) return;
    if (!providerChecked && !await ensureProviderConfigured()) return;
    if (_disposed || !canStartSend) return;

    final requestContext = agentContext.copyWith(
      unreadContentAuthorized: unreadContentAuthorized,
      chapterUnreadContentAuthorized: chapterUnreadContentAuthorized,
    );
    final requestDraft = draft.forContext(requestContext);
    final requestScope = requestContext.historyScope;
    final requestId = ++_sendRequestId;
    final cancellation = AIRequestCancellation();
    _activeCancellation = cancellation;
    final userMessage = existingUserMessage ??
        ChatMsg(
          role: 'user',
          content: requestDraft.instruction.trim(),
          attachments: requestDraft.attachments,
          readingScope: requestScope,
        );
    if (existingUserMessage == null) _messages.add(userMessage);
    _loading = true;
    _toolEvents.clear();
    _sourceReferences.clear();
    _notify();
    onScrollToBottom(force: true);

    final buffer = StringBuffer();
    var assistantAdded = false;
    var retryWithUnreadAccess = false;
    Timer? streamRenderTimer;

    void cancelStreamTimer() {
      streamRenderTimer?.cancel();
      if (identical(_activeStreamRenderTimer, streamRenderTimer)) {
        _activeStreamRenderTimer = null;
      }
      streamRenderTimer = null;
    }

    void flushStreamBuffer() {
      cancelStreamTimer();
      if (!_isActiveSend(requestId) || !assistantAdded || _messages.isEmpty) {
        return;
      }
      final content = buffer.toString();
      if (_messages.last.content == content) return;
      _messages.last = _messages.last.copyWith(content: content);
      _notify();
      onScrollToBottom(animated: false);
    }

    void scheduleStreamRender() {
      if (streamRenderTimer?.isActive == true) return;
      streamRenderTimer = Timer(_streamRenderInterval, flushStreamBuffer);
      _activeStreamRenderTimer = streamRenderTimer;
    }

    void showTerminalStatus(String content, {bool canRetry = false}) {
      final status = ChatMsg(
        role: 'status',
        content: content,
        toolEvents: List.of(_toolEvents),
        sourceReferences: List.of(_sourceReferences),
        retryDraft: canRetry ? draft : null,
        retryUserMessage: canRetry ? userMessage : null,
        retryUserPersisted: userAlreadyPersisted,
      );
      if (assistantAdded && _messages.isNotEmpty) {
        _messages.last = status;
      } else {
        _messages.add(status);
        assistantAdded = true;
      }
      _notify();
    }

    try {
      _conversationId ??= await aiService.createConversation(
        '新对话',
        bookId: agentContext.bookId,
      );
      if (!_isActiveSend(requestId)) return;
      if (!userAlreadyPersisted) {
        final metadataJson = await requestDraft.toPersistedMetadataJson(
          historyScope: requestScope,
        );
        if (!_isActiveSend(requestId)) return;
        await aiService.appendMessage(
          _conversationId!,
          'user',
          userMessage.content,
          metadataJson: metadataJson,
        );
        userAlreadyPersisted = true;
      }
      if (!_isActiveSend(requestId)) return;

      final history = buildModelHistory(userMessage, requestContext);

      _messages.add(
        ChatMsg(
          role: 'assistant',
          content: '',
          isStreaming: true,
          readingScope: requestScope,
        ),
      );
      assistantAdded = true;
      _notify();

      await for (final event in agentService.send(
        requestDraft,
        context: requestContext,
        history: history,
        persona: _selectedPersona,
        cancellation: cancellation,
      )) {
        if (!_isActiveSend(requestId)) return;
        if (event.type == AgentEventType.status) {
          if (_requiresUnreadConfirmation(event)) {
            final approved = await onConfirmUnreadAccess();
            if (!_isActiveSend(requestId)) return;
            if (approved) {
              retryWithUnreadAccess = true;
              cancellation.cancel('用户已授权本次访问未读内容。');
              if (assistantAdded &&
                  _messages.isNotEmpty &&
                  _messages.last.isStreaming) {
                _messages.removeLast();
                assistantAdded = false;
                _notify();
              }
              break;
            }
          }
          _toolEvents.add(event.content);
          _addSourceReferences(
            sourceReferencesFromStatus(
              event,
              fallbackBookId: readBaseAgentContext()?.bookId,
            ),
          );
          _messages.last = _messages.last.copyWith(
            toolEvents: List.of(_toolEvents),
            sourceReferences: List.of(_sourceReferences),
          );
          _notify();
        } else if (event.type == AgentEventType.delta) {
          buffer.write(event.content);
          scheduleStreamRender();
          continue;
        } else {
          cancelStreamTimer();
          final finalText = buffer.isEmpty ? event.content : buffer.toString();
          final completedMessage = _messages.last.copyWith(
            content: finalText,
            isStreaming: false,
            toolEvents: List.of(_toolEvents),
            sourceReferences: List.of(_sourceReferences),
          );
          _messages.last = completedMessage;
          _notify();
          try {
            await aiService.appendMessage(
              _conversationId!,
              'assistant',
              finalText,
              metadataJson: _assistantMetadataJson(completedMessage),
            );
          } catch (error) {
            if (_disposed || !_isActiveSend(requestId)) return;
            final index = _messages.indexOf(completedMessage);
            if (index >= 0) {
              _messages[index] = completedMessage.copyWith(isUnsaved: true);
              _notify();
            }
            onFeedback(
              '回答已生成，但保存失败：${describeAIError(error)}',
              hideCurrent: false,
            );
          }
        }
        onScrollToBottom();
      }
      if (!retryWithUnreadAccess) cancellation.throwIfCancelled();
    } on AIRequestCancelledException {
      cancelStreamTimer();
      if (!_isActiveSend(requestId)) return;
      if (!retryWithUnreadAccess) {
        final partial = buffer.toString().trim();
        showTerminalStatus(
          partial.isEmpty ? '已停止生成' : '$partial\n\n*已停止生成*',
        );
        onScrollToBottom();
      }
    } catch (error) {
      cancelStreamTimer();
      if (!_isActiveSend(requestId)) return;
      showTerminalStatus(
        '请求失败：${describeAIError(error)}',
        canRetry: true,
      );
      onScrollToBottom();
    } finally {
      cancelStreamTimer();
      if (_isActiveSend(requestId)) {
        _loading = false;
        if (identical(_activeCancellation, cancellation)) {
          _activeCancellation = null;
        }
        _notify();
      }
    }
    if (retryWithUnreadAccess && !_disposed && requestId == _sendRequestId) {
      await sendDraft(
        draft,
        existingUserMessage: userMessage,
        userAlreadyPersisted: true,
        pendingPersistenceChecked: true,
        unreadContentAuthorized: true,
        chapterUnreadContentAuthorized: chapterUnreadContentAuthorized,
      );
    }
  }

  bool _requiresUnreadConfirmation(AgentEvent event) {
    final result = event.metadata?['result'];
    return result is Map &&
        result['spoilerBlocked'] == true &&
        result['requiresConfirmation'] == true;
  }

  bool _isActiveSend(int requestId) =>
      !_disposed && requestId == _sendRequestId;

  List<ChatMessage> buildModelHistory(
    ChatMsg currentUserMessage,
    AgentContext requestContext,
  ) {
    final restricted = requestContext.bookId != null &&
        requestContext.spoilerProtectionLevel !=
            SpoilerProtectionLevel.fullBook;
    final recent = <ChatMessage>[];
    var remainingChars = AIAgentService.maxHistoryChars;

    final currentUserIndex = _messages.lastIndexWhere(
      (message) => identical(message, currentUserMessage),
    );
    final startIndex =
        currentUserIndex >= 0 ? currentUserIndex - 1 : _messages.length - 1;

    for (var index = startIndex; index >= 0; index--) {
      final message = _messages[index];
      if (identical(message, currentUserMessage) ||
          message.isStreaming ||
          message.role != 'user' && message.role != 'assistant') {
        continue;
      }

      final scope = message.readingScope;
      if (restricted &&
          (scope == null ||
              scope.bookId != requestContext.bookId ||
              scope.includesUnboundedText)) {
        // Do not decode attachments from older, unverified or privileged turns.
        break;
      }
      final estimatedLength = message.modelHistoryContentLength;
      if (estimatedLength == 0) continue;
      if (estimatedLength > remainingChars) break;

      final content = message.toModelHistoryContent().trim();
      if (content.isEmpty) continue;
      if (content.length > remainingChars) break;
      recent.add(
        ChatMessage(
          role: message.role,
          content: content,
          readingScope: scope,
        ),
      );
      remainingChars -= content.length;
    }

    return recent.reversed.toList(growable: false);
  }

  void stopGeneration() {
    _activeCancellation?.cancel();
  }

  ChatMsg? _findPrecedingUserMessage(ChatMsg assistantMessage) {
    final index = _messages.indexOf(assistantMessage);
    if (index <= 0) return null;
    for (var i = index - 1; i >= 0; i--) {
      if (_messages[i].role == 'user') return _messages[i];
    }
    return null;
  }

  ChatMsg? precedingUserMessageFor(ChatMsg assistantMessage) =>
      _findPrecedingUserMessage(assistantMessage);

  bool canRegenerateMessage(ChatMsg message) =>
      _messages.isNotEmpty &&
      identical(_messages.last, message) &&
      message.role == 'assistant' &&
      !message.isStreaming &&
      _findPrecedingUserMessage(message) != null;

  Future<void> regenerateMessage(ChatMsg assistantMessage) async {
    if (!canStartSend || !canRegenerateMessage(assistantMessage)) return;
    _regenerating = true;
    _notify();
    final ChatMsg targetUserMessage;
    try {
      final hasOtherUnsaved = _messages.any(
        (message) => !identical(message, assistantMessage) && message.isUnsaved,
      );
      if (hasOtherUnsaved && !await persistPendingAssistantMessages()) {
        return;
      }
      if (!await ensureProviderConfigured()) return;
      if (_disposed || !canRegenerateMessage(assistantMessage)) {
        return;
      }
      final userMessage = _findPrecedingUserMessage(assistantMessage);
      if (userMessage == null) return;

      final conversationId = _conversationId;
      if (conversationId != null && !assistantMessage.isUnsaved) {
        try {
          await aiService.deleteLatestAssistantMessage(conversationId);
        } catch (_) {
          // 清理旧库行失败不阻塞重新生成。
        }
      }
      if (_disposed || !canRegenerateMessage(assistantMessage)) {
        return;
      }

      _messages.removeLast();
      targetUserMessage = userMessage;
    } finally {
      _regenerating = false;
      if (!_disposed) _notify();
    }

    if (_disposed) return;
    await sendDraft(
      AiPromptDraft(
        instruction: targetUserMessage.content,
        attachments: targetUserMessage.attachments,
      ),
      existingUserMessage: targetUserMessage,
      userAlreadyPersisted: true,
      pendingPersistenceChecked: true,
      providerChecked: true,
    );
  }

  void retryMessage(ChatMsg message) {
    final draft = message.retryDraft;
    final userMessage = message.retryUserMessage;
    if (_loading || draft == null || userMessage == null) return;
    final index = _messages.indexOf(message);
    if (index < 0) return;
    _messages.removeAt(index);
    _notify();
    unawaited(
      sendDraft(
        draft,
        existingUserMessage: userMessage,
        userAlreadyPersisted: message.retryUserPersisted,
      ),
    );
  }

  Future<void> retryAssistantPersistence(ChatMsg message) async {
    if (_loading || message.isPersisting || !message.isUnsaved) return;
    await persistAssistantMessage(message);
  }

  Future<bool> persistPendingAssistantMessages() async {
    final pending =
        _messages.where((message) => message.isUnsaved).toList(growable: false);
    if (pending.isEmpty) return true;
    if (_persistingPendingMessages) return false;

    _persistingPendingMessages = true;
    _notify();
    var allSaved = true;
    try {
      for (final message in pending) {
        if (!await persistAssistantMessage(message, showSuccess: false)) {
          allSaved = false;
          break;
        }
      }
    } finally {
      if (!_disposed) {
        _persistingPendingMessages = false;
        _notify();
      }
    }

    if (allSaved && !_disposed) {
      onFeedback('未保存的回答已自动补存', hideCurrent: true);
    }
    return allSaved;
  }

  Future<bool> persistAssistantMessage(
    ChatMsg message, {
    bool showSuccess = true,
  }) async {
    final conversationId = _conversationId;
    final index = _messages.indexOf(message);
    if (conversationId == null || index < 0) return false;
    final persistingMessage = message.copyWith(isPersisting: true);
    _messages[index] = persistingMessage;
    _notify();

    try {
      await aiService.appendMessage(
        conversationId,
        'assistant',
        message.content,
        metadataJson: _assistantMetadataJson(message),
      );
      if (_disposed) return false;
      final currentIndex = _messages.indexOf(persistingMessage);
      if (currentIndex >= 0) {
        _messages[currentIndex] = persistingMessage.copyWith(
          isUnsaved: false,
          isPersisting: false,
        );
        _notify();
      }
      if (showSuccess) {
        onFeedback('回答已保存', hideCurrent: true);
      }
      return true;
    } catch (error) {
      if (_disposed) return false;
      final currentIndex = _messages.indexOf(persistingMessage);
      if (currentIndex >= 0) {
        _messages[currentIndex] = persistingMessage.copyWith(
          isPersisting: false,
        );
        _notify();
      }
      onFeedback('保存仍然失败：${describeAIError(error)}', hideCurrent: true);
      return false;
    }
  }

  String _assistantMetadataJson(ChatMsg message) {
    return jsonEncode({
      'toolEvents': message.toolEvents,
      if (message.readingScope case final scope?)
        AiHistoryScope.metadataKey: scope.toJson(),
      'references':
          message.sourceReferences.map((item) => item.toJson()).toList(),
    });
  }

  void _invalidateActiveSend(String reason) {
    _activeCancellation?.cancel(reason);
    _activeCancellation = null;
    _activeStreamRenderTimer?.cancel();
    _activeStreamRenderTimer = null;
    _sendRequestId++;
  }

  Future<void> switchConversation(int id) async {
    if (id == _conversationId) return;
    if (hasUnsavedAssistantMessages &&
        !await persistPendingAssistantMessages()) {
      return;
    }
    if (_disposed || id == _conversationId) return;
    final loadRequestId = ++_conversationLoadRequestId;
    _invalidateActiveSend('会话已切换。');
    _loading = false;
    _switchingConversation = true;
    _notify();
    try {
      final msgs = await aiService.getMessages(id);
      if (_disposed || loadRequestId != _conversationLoadRequestId) return;
      _conversationId = id;
      _switchingConversation = false;
      _messages
        ..clear()
        ..addAll(msgs.map(_fromDbMessage));
      _notify();
    } catch (error) {
      if (_disposed || loadRequestId != _conversationLoadRequestId) return;
      _switchingConversation = false;
      _notify();
      onFeedback('加载会话失败：$error', hideCurrent: false);
    }
  }

  Future<void> newConversation() async {
    if (hasUnsavedAssistantMessages &&
        !await persistPendingAssistantMessages()) {
      return;
    }
    if (_disposed) return;
    _conversationLoadRequestId++;
    _invalidateActiveSend('正在新建会话。');
    _loading = false;
    _switchingConversation = true;
    _notify();

    late final int id;
    try {
      id = await aiService.createConversation(
        '新对话',
        bookId: agentContext.bookId,
      );
    } catch (error) {
      if (_disposed) return;
      _switchingConversation = false;
      _notify();
      onFeedback('新建会话失败：${describeAIError(error)}', hideCurrent: false);
      return;
    }
    if (_disposed) return;
    try {
      await refreshConversations();
    } catch (error) {
      if (_disposed) return;
      _conversationId = id;
      _switchingConversation = false;
      _messages.clear();
      _notify();
      onFeedback(
        '新会话已创建，但刷新列表失败：${describeAIError(error)}',
        hideCurrent: false,
      );
      return;
    }
    if (_disposed) return;
    _switchingConversation = false;
    _notify();
    await switchConversation(id);
  }

  Future<void> renameConversation(int id, String newTitle) async {
    final trimmed = newTitle.trim();
    if (trimmed.isEmpty) return;
    try {
      await aiService.renameConversation(id, trimmed);
    } catch (error) {
      if (_disposed) return;
      onFeedback('重命名会话失败：${describeAIError(error)}', hideCurrent: false);
      return;
    }
    if (_disposed) return;
    try {
      await refreshConversations();
    } catch (error) {
      if (_disposed) return;
      onFeedback(
        '会话已重命名，但刷新列表失败：${describeAIError(error)}',
        hideCurrent: false,
      );
    }
  }

  Future<void> deleteConversation(int id) async {
    final deletingCurrentConversation = id == _conversationId;
    if (deletingCurrentConversation) {
      _conversationLoadRequestId++;
      _invalidateActiveSend('当前会话已删除。');
      _loading = false;
      _switchingConversation = true;
      _notify();
    }
    try {
      await aiService.deleteConversation(id);
    } catch (error) {
      if (_disposed) return;
      _switchingConversation = false;
      _notify();
      onFeedback('删除会话失败：${describeAIError(error)}', hideCurrent: false);
      return;
    }
    if (_disposed) return;
    _conversations = _conversations
        .where((conversation) => conversation.id != id)
        .toList(growable: false);
    if (deletingCurrentConversation) {
      _conversationId = null;
      _messages.clear();
    }
    _notify();
    try {
      await refreshConversations();
    } catch (error) {
      if (_disposed) return;
      _switchingConversation = false;
      _notify();
      onFeedback(
        '会话已删除，但刷新列表失败：${describeAIError(error)}',
        hideCurrent: false,
      );
      return;
    }
    if (_disposed || !deletingCurrentConversation) return;
    if (_conversations.isNotEmpty) {
      _switchingConversation = false;
      _notify();
      await switchConversation(_conversations.first.id);
    } else {
      _conversationId = null;
      _loading = false;
      _switchingConversation = false;
      _messages.clear();
      _notify();
    }
  }

  void _addSourceReferences(List<AiSourceReference> references) {
    if (references.isEmpty) return;
    final existingKeys = {
      for (final reference in _sourceReferences) sourceReferenceKey(reference),
    };
    for (final reference in references) {
      if (reference.snippet.trim().isEmpty) continue;
      final key = sourceReferenceKey(reference);
      if (existingKeys.add(key)) {
        _sourceReferences.add(reference);
      }
      if (_sourceReferences.length >= 8) break;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _activeCancellation?.cancel('AI 面板已关闭。');
    _activeCancellation = null;
    _activeStreamRenderTimer?.cancel();
    _activeStreamRenderTimer = null;
    _initializationRequestId++;
    _conversationLoadRequestId++;
    _sendRequestId++;
    super.dispose();
  }
}
