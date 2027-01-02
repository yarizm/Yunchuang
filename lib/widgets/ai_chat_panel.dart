import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/book_wiki_entry.dart';
import '../pages/settings/ai_provider_list.dart';
import '../providers/ai/agent_models.dart';
import '../providers/ai/ai_http.dart';
import '../providers/ai/spoiler_protection_provider.dart';
import '../providers/book_wiki_provider.dart';
import '../providers/database_provider.dart';
import '../providers/note_provider.dart';
import '../theme/glass_page_route.dart';
import 'ai_chat/ai_chat_controller.dart';
import 'ai_chat/ai_chat_sheets.dart';
import 'ai_chat/ai_message_bubble.dart';
import 'ai_chat/ai_persona_flow.dart';
import 'ai_chat/book_wiki_sheet.dart';
import 'ai_chat/chat_message.dart';
import 'empty_state.dart';

class AiChatPanel extends ConsumerStatefulWidget {
  final String? initialPrompt;
  final AiPromptDraft? initialDraft;
  final String? chapterContent;
  final AgentContext? agentContext;
  final ValueChanged<AiSourceReference>? onOpenReference;

  const AiChatPanel({
    super.key,
    this.initialPrompt,
    this.initialDraft,
    this.chapterContent,
    this.agentContext,
    this.onOpenReference,
  });

  @override
  ConsumerState<AiChatPanel> createState() => _AiChatPanelState();
}

class _AiChatPanelState extends ConsumerState<AiChatPanel> {
  static const _autoScrollThreshold = 120.0;

  final _inputCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();
  late final AiChatController _controller;
  late final AiPersonaFlow _personaFlow;

  @override
  void initState() {
    super.initState();
    _controller = AiChatController(
      aiService: ref.read(aiServiceProvider),
      agentService: ref.read(aiAgentServiceProvider),
      assetService: ref.read(aiAssetServiceProvider),
      personaSelectionStore: ref.read(aiPersonaSelectionStoreProvider),
      readBaseAgentContext: () => widget.agentContext,
      readChapterContent: () => widget.chapterContent,
      readInitialDraft: () =>
          widget.initialDraft ??
          (widget.initialPrompt == null || widget.initialPrompt!.isEmpty
              ? null
              : AiPromptDraft(instruction: widget.initialPrompt!)),
      onConfirmUnreadAccess: ({reason}) => mounted
          ? showUnreadAccessConfirmDialog(context, reason: reason)
          : Future.value(false),
      onProviderMissing: _showProviderMissingSnackBar,
      onFeedback: _showFeedbackSnackBar,
      onScrollToBottom: _scrollToBottom,
    );
    _personaFlow = AiPersonaFlow(
      controller: _controller,
      readContext: () => context,
      isMounted: () => mounted,
    );
    unawaited(_controller.initConversation());
  }

  void _showProviderMissingSnackBar() {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('还没有配置 AI 服务，无法发送。'),
        action: SnackBarAction(
          label: '去配置',
          onPressed: _openProviderSettings,
        ),
      ),
    );
  }

  void _showFeedbackSnackBar(String message, {bool hideCurrent = false}) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    if (hideCurrent) messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openProviderSettings() async {
    await Navigator.of(context, rootNavigator: true).push(
      GlassPageRoute<void>(builder: (_) => const AiProviderListPage()),
    );
    if (!mounted) return;
    // 回来之后重新看一眼，配好了就把空状态换掉。
    await _controller.refreshProviderAvailability();
  }

  Future<void> _send([String? textOverride]) {
    return _controller.sendText(
      textOverride ?? _inputCtrl.text,
      onAccepted: textOverride == null ? _inputCtrl.clear : null,
    );
  }

  Future<void> _showConversationList() async {
    try {
      await _controller.refreshConversations();
    } catch (error) {
      if (!mounted) return;
      _showFeedbackSnackBar('加载会话列表失败：${describeAIError(error)}');
      return;
    }
    if (!mounted) return;
    showConversationListSheet(
      context,
      conversations: _controller.conversations,
      activeConversationId: _controller.conversationId,
      onNewConversation: () => unawaited(_controller.newConversation()),
      onSelectConversation: (id) =>
          unawaited(_controller.switchConversation(id)),
      onRenameConversation: (id) => unawaited(_renameConversation(id)),
      onDeleteConversation: (id) => unawaited(_deleteConversation(id)),
    );
  }

  Future<void> _renameConversation(int id) async {
    final current = _controller.conversations.where((c) => c.id == id);
    if (current.isEmpty) return;
    final result = await showRenameConversationDialog(
      context,
      initialTitle: current.first.title ?? '',
    );
    if (result != null && result.isNotEmpty && mounted) {
      await _controller.renameConversation(id, result);
    }
  }

  Future<void> _deleteConversation(int id) async {
    final confirmed = await showDeleteConversationDialog(context);
    if (!confirmed || !mounted) return;
    await _controller.deleteConversation(id);
  }

  Future<void> _showSpoilerProtectionSheet() async {
    final bookId = _controller.agentContext.bookId;
    if (bookId == null || _controller.loading) return;
    final settings = ref.read(spoilerProtectionProvider);
    final choice = await showSpoilerProtectionSheet(
      context,
      defaultLevel: settings.defaultLevel,
      currentOverride: settings.overrideFor(bookId),
    );
    if (choice == null || !mounted) return;
    final override = choice == 'inherit'
        ? null
        : SpoilerProtectionLevel.fromWireName(choice);
    ref
        .read(spoilerProtectionProvider.notifier)
        .updateBookLevel(bookId, override);
    if (!mounted) return;
    _controller.setSpoilerProtectionLevel(
      override ?? ref.read(spoilerProtectionProvider).defaultLevel,
    );
  }

  Future<void> _showProviderSwitcher() async {
    await _controller.refreshProviderAvailability();
    if (!mounted) return;
    showProviderSwitcherSheet(
      context,
      providers: _controller.providers,
      activeProviderId: _controller.activeProvider?.id,
      onSelectProvider: (provider) =>
          unawaited(_controller.switchProvider(provider)),
      onManageProviders: () => unawaited(_openProviderSettings()),
    );
  }

  Future<void> _copyMessage(ChatMsg message) async {
    final text = message.content.trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    _showFeedbackSnackBar('已复制回答', hideCurrent: true);
  }

  Future<void> _saveMessageAsNote(ChatMsg message) async {
    final contextInfo = _controller.agentContext;
    final bookId = contextInfo.bookId;
    final content = message.content.trim();
    if (bookId == null || content.isEmpty) return;

    AiSourceReference? primaryReference;
    for (final refItem in message.sourceReferences) {
      if (refItem.bookId == null || refItem.bookId == bookId) {
        primaryReference = refItem;
        break;
      }
    }
    final chapterId =
        primaryReference?.chapterId ?? contextInfo.currentChapterId;
    final precedingUser = _controller.precedingUserMessageFor(message);
    String? selectionAttachment;
    if (precedingUser != null) {
      for (final attachment in precedingUser.attachments) {
        if (attachment.kind == AiAttachment.selectionKind &&
            attachment.content.trim().isNotEmpty) {
          selectionAttachment = attachment.content.trim();
          break;
        }
      }
    }
    final refSnippet = primaryReference?.snippet.trim();
    final quote = selectionAttachment ??
        (refSnippet != null && refSnippet.isNotEmpty ? refSnippet : null);

    try {
      await ref.read(noteServiceProvider).createNote(
            bookId: bookId,
            chapterId: chapterId,
            type: 'note',
            selectedText: quote,
            content: content,
          );
      if (!mounted) return;
      ref.invalidate(notesForBookProvider(bookId));
      ref.invalidate(allNotesProvider);
      _showFeedbackSnackBar('已存为本书笔记', hideCurrent: true);
    } catch (error) {
      if (!mounted) return;
      _showFeedbackSnackBar('保存笔记失败：$error', hideCurrent: true);
    }
  }

  Future<void> _saveMessageToWiki(ChatMsg message) async {
    final contextInfo = _controller.agentContext;
    final bookId = contextInfo.bookId;
    final content = message.content.trim();
    if (bookId == null || content.isEmpty) return;

    final scope = message.readingScope;
    var createdUnderFullBook =
        _controller.spoilerProtectionLevel == SpoilerProtectionLevel.fullBook ||
            scope == null ||
            scope.includesUnboundedText ||
            scope.bookId != bookId;
    var recordedChapterIndex = contextInfo.currentChapterOrder;
    var recordedChapterTitle = contextInfo.currentChapterTitle;

    if (!createdUnderFullBook) {
      try {
        final scopeChapter = await ref
            .read(bookDaoProvider)
            .getChapterSummaryForBook(bookId, scope.chapterId);
        if (scopeChapter == null) {
          // 章节已变更（例如重新分章）无法确认安全边界时，保守按全书模式归档。
          createdUnderFullBook = true;
        } else if (recordedChapterIndex == null ||
            scopeChapter.sortOrder > recordedChapterIndex) {
          recordedChapterIndex = scopeChapter.sortOrder;
          recordedChapterTitle = scopeChapter.title;
        }
      } catch (_) {
        createdUnderFullBook = true;
      }
    }
    if (!mounted) return;

    final precedingUser = _controller.precedingUserMessageFor(message);
    String? selectionAttachment;
    if (precedingUser != null) {
      for (final attachment in precedingUser.attachments) {
        if (attachment.kind == AiAttachment.selectionKind &&
            attachment.content.trim().isNotEmpty) {
          selectionAttachment = attachment.content.trim();
          break;
        }
      }
    }
    final guessedName = BookWikiStore.guessEntityNameFromQuestion(
      precedingUser?.content,
      selectedText: selectionAttachment,
    );

    final saved = await showSaveToWikiDialog(
      context,
      bookId: bookId,
      initialName: guessedName,
      initialSummary: content,
      currentChapterIndex: recordedChapterIndex,
      currentChapterTitle: recordedChapterTitle,
      sourceReferences: message.sourceReferences,
      createdUnderFullBook: createdUnderFullBook,
    );
    if (saved != null && mounted) {
      _showFeedbackSnackBar('已存入设定档案「${saved.name}」', hideCurrent: true);
    }
  }

  Future<void> _openBookWiki() async {
    final ctx = _controller.agentContext;
    final bookId = ctx.bookId;
    if (bookId == null) return;
    await showBookWikiSheet(
      context,
      bookId: bookId,
      bookTitle: ctx.bookTitle ?? '当前书籍',
      spoilerLevel: _controller.spoilerProtectionLevel,
      currentChapterIndex: ctx.currentChapterOrder,
      currentChapterTitle: ctx.currentChapterTitle,
      onOpenReference: widget.onOpenReference,
      onAskAiPrompt: (prompt) => unawaited(_send(prompt)),
    );
  }

  void _scrollToBottom({bool animated = true, bool force = false}) {
    final shouldFollow = force ||
        !_scrollCtrl.hasClients ||
        _scrollCtrl.position.extentAfter <= _autoScrollThreshold;
    if (!shouldFollow) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      final target = _scrollCtrl.position.maxScrollExtent;
      if (animated) {
        _scrollCtrl.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      } else {
        _scrollCtrl.jumpTo(target);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) => Column(
        children: [
          _buildModelHeader(context),
          Expanded(child: _buildConversationBody()),
          _buildShortcuts(),
          _buildInputBar(),
        ],
      ),
    );
  }

  Widget _buildModelHeader(BuildContext context) {
    final active = _controller.activeProvider;
    final bookId = _controller.agentContext.bookId;
    if (_controller.initializing || (active == null && bookId == null)) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    var visibleWikiCount = 0;
    if (bookId != null) {
      final allWiki = ref.watch(bookWikiEntriesProvider(bookId));
      visibleWikiCount = allWiki
          .where(
            (e) => e.isVisibleUnder(
              spoilerLevel: _controller.spoilerProtectionLevel,
              currentChapterIndex:
                  _controller.agentContext.currentChapterOrder,
            ),
          )
          .length;
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Row(
        children: [
          if (active != null)
            Flexible(
              child: ActionChip(
                key: const Key('ai-chat-model-switcher'),
                visualDensity: VisualDensity.compact,
                avatar: Icon(
                  Icons.smart_toy_outlined,
                  size: 16,
                  color: theme.colorScheme.primary,
                ),
                label: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        active.modelName.trim().isEmpty
                            ? active.name
                            : '${active.name} · ${active.modelName.trim()}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 2),
                    const Icon(Icons.keyboard_arrow_down_rounded, size: 16),
                  ],
                ),
                onPressed: _controller.loading
                    ? null
                    : () => unawaited(_showProviderSwitcher()),
              ),
            ),
          if (bookId != null) ...[
            if (active != null) const SizedBox(width: 8),
            ActionChip(
              key: const Key('ai-chat-book-wiki'),
              visualDensity: VisualDensity.compact,
              avatar: Icon(
                Icons.auto_stories_outlined,
                size: 16,
                color: theme.colorScheme.primary,
              ),
              label: Text(
                visibleWikiCount > 0 ? '设定档案 ($visibleWikiCount)' : '设定档案',
              ),
              onPressed: () => unawaited(_openBookWiki()),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildConversationBody() {
    if (_controller.initializing) {
      return const Center(child: CircularProgressIndicator());
    }
    final initializationError = _controller.initializationError;
    if (initializationError != null) {
      return EmptyState(
        icon: Icons.error_outline,
        title: '无法加载 AI 会话',
        subtitle: initializationError,
        action: FilledButton.icon(
          onPressed: _controller.initConversation,
          icon: const Icon(Icons.refresh),
          label: const Text('重试'),
        ),
      );
    }
    final messages = _controller.messages;
    if (messages.isEmpty) {
      if (!_controller.hasProvider) {
        return EmptyState(
          icon: Icons.smart_toy_outlined,
          title: '还没有配置 AI 服务',
          subtitle: '添加一个 AI Provider 后就可以在这里提问。',
          action: FilledButton.icon(
            key: const Key('ai-chat-configure-provider'),
            onPressed: _openProviderSettings,
            icon: const Icon(Icons.settings_outlined),
            label: const Text('去配置'),
          ),
        );
      }
      return const EmptyState(
        icon: Icons.auto_awesome,
        title: '开始对话',
        subtitle: '输入问题，AI 会按需搜索当前书籍和阅读上下文。',
      );
    }
    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.all(16),
      itemCount: messages.length,
      itemBuilder: (context, index) {
        final msg = messages[index];
        return AiMessageBubble(
          message: msg,
          isLoading: _controller.loading,
          isAttachmentExpanded: _controller.isAttachmentExpanded,
          onToggleAttachment: _controller.toggleAttachmentExpanded,
          onOpenReference: widget.onOpenReference,
          onRetryPersistence: (m) =>
              unawaited(_controller.retryAssistantPersistence(m)),
          onRetryMessage: _controller.retryMessage,
          onCopyMessage: () => unawaited(_copyMessage(msg)),
          onSaveAsNote: _controller.agentContext.bookId == null
              ? null
              : () => unawaited(_saveMessageAsNote(msg)),
          onSaveToWiki: _controller.agentContext.bookId == null
              ? null
              : () => unawaited(_saveMessageToWiki(msg)),
          onRegenerate: _controller.canRegenerateMessage(msg)
              ? () => unawaited(_controller.regenerateMessage(msg))
              : null,
        );
      },
    );
  }

  Widget _buildShortcuts() {
    final requestContext = _controller.agentContext;
    final hasChapter =
        requestContext.currentChapterContent?.trim().isNotEmpty == true;
    final hasBook = requestContext.bookId != null;
    if (!hasChapter && !hasBook) {
      return const SizedBox.shrink();
    }
    final readOnly = requestContext.spoilerProtectionLevel ==
            SpoilerProtectionLevel.strict &&
        !requestContext.includesWholeCurrentChapter;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Row(
        children: [
          if (hasBook) ...[
            ActionChip(
              key: const Key('ai-shortcut-recap'),
              avatar: const Icon(Icons.history_edu_outlined, size: 16),
              label: const Text('前情提要'),
              onPressed: _controller.canStartSend
                  ? () => unawaited(
                        _send(
                          BookWikiStore.buildSpoilerFreeRecapPrompt(
                            spoilerLevel: _controller.spoilerProtectionLevel,
                            currentChapterIndex:
                                requestContext.currentChapterOrder,
                            currentChapterTitle:
                                requestContext.currentChapterTitle,
                          ),
                        ),
                      )
                  : null,
            ),
            if (hasChapter) const SizedBox(width: 8),
          ],
          if (hasChapter) ...[
            _buildShortcutChip(
              readOnly ? '总结已读部分' : '总结本章',
              '请只根据随附的正文，总结其核心内容与主要情节。'
              '不要转而回答历史对话中的问题，不要引入附件之外的情节。',
            ),
            const SizedBox(width: 8),
            _buildShortcutChip(
              readOnly ? '已读部分提纲' : '本章提纲',
              '请只根据随附的正文，用层次化要点列出提纲。'
              '忽略旧对话的未完成话题，不要分析其他内容。',
            ),
            const SizedBox(width: 8),
            _buildShortcutChip(
              readOnly ? '从已读处续写' : '续写本章',
              '请只以随附的正文为上文，延续其故事发展、叙事视角和文风合理续写。'
              '不要回答旧问题，也不要声称已知道原作后续。',
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildShortcutChip(String label, String instruction) {
    return ActionChip(
      label: Text(label),
      onPressed: _controller.canStartSend
          ? () => unawaited(_controller.sendChapterShortcut(instruction))
          : null,
    );
  }

  Widget _buildInputBar() {
    final theme = Theme.of(context);
    final selectedPersona = _controller.selectedPersona;
    final spoilerLevel = _controller.spoilerProtectionLevel;
    final ready =
        !_controller.initializing && _controller.initializationError == null;

    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        border: Border(top: BorderSide(color: theme.dividerColor)),
      ),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            IconButton(
              icon: const Icon(Icons.list_alt),
              tooltip: '会话列表',
              onPressed: ready ? _showConversationList : null,
            ),
            IconButton(
              icon: Icon(
                selectedPersona == null ? Icons.person_outline : Icons.person,
              ),
              tooltip: 'AI 人格',
              onPressed: ready ? _personaFlow.showPersonaSheet : null,
            ),
            if (_controller.agentContext.bookId != null)
              IconButton(
                icon: Icon(
                  spoilerLevel == SpoilerProtectionLevel.fullBook
                      ? Icons.gpp_maybe_outlined
                      : Icons.shield_outlined,
                ),
                tooltip: '防剧透：${spoilerProtectionLabel(spoilerLevel)}',
                onPressed: ready ? _showSpoilerProtectionSheet : null,
              ),
            Expanded(
              child: TextField(
                controller: _inputCtrl,
                enabled: ready &&
                    !_controller.switchingConversation &&
                    !_controller.persistingPendingMessages,
                decoration: InputDecoration(
                  hintText: selectedPersona == null
                      ? '输入消息...'
                      : '以 ${selectedPersona.name} 对话...',
                  filled: true,
                  fillColor: theme.colorScheme.surfaceContainerHighest,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(24),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                ),
                onSubmitted: (_) => _send(),
                textInputAction: TextInputAction.send,
              ),
            ),
            const SizedBox(width: 8),
            SizedBox.square(
              dimension: 48,
              child: _controller.switchingConversation ||
                      _controller.persistingPendingMessages
                  ? const Center(
                      child: SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    )
                  : IconButton(
                      icon: Icon(
                        _controller.loading ? Icons.stop_rounded : Icons.send,
                      ),
                      tooltip: _controller.loading ? '停止生成' : '发送',
                      color: theme.colorScheme.primary,
                      onPressed: !ready
                          ? null
                          : (_controller.loading
                              ? _controller.stopGeneration
                              : (_controller.canStartSend ? _send : null)),
                    ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _personaFlow.dispose();
    _controller.dispose();
    _inputCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }
}
