import 'package:flutter/material.dart';

import '../../database/app_database.dart';
import '../../providers/ai/agent_models.dart';
import 'spoiler_choice_tile.dart';

String spoilerProtectionLabel(SpoilerProtectionLevel level) {
  return switch (level) {
    SpoilerProtectionLevel.strict => '严格防剧透',
    SpoilerProtectionLevel.ask => '访问前询问',
    SpoilerProtectionLevel.fullBook => '允许全书',
  };
}

Future<bool> showUnreadAccessConfirmDialog(
  BuildContext context, {
  String? reason,
}) async {
  return await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('可能包含剧透'),
          content: Text(
            reason ?? 'AI 需要检索当前阅读位置之后的内容。本次问题是否允许访问？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('仅使用已读内容'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('本次允许'),
            ),
          ],
        ),
      ) ??
      false;
}

Future<String?> showRenameConversationDialog(
  BuildContext context, {
  required String initialTitle,
}) async {
  final controller = TextEditingController(text: initialTitle);
  final result = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('重命名会话'),
      content: TextField(controller: controller, autofocus: true),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('取消'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(ctx, controller.text.trim()),
          child: const Text('确定'),
        ),
      ],
    ),
  );
  controller.dispose();
  return result;
}

Future<bool> showDeleteConversationDialog(BuildContext context) async {
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('删除会话'),
          content: const Text('确定删除该会话及所有消息？此操作不可撤销。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('删除'),
            ),
          ],
        ),
      ) ??
      false;
}

void showConversationListSheet(
  BuildContext context, {
  required List<AiConversation> conversations,
  required int? activeConversationId,
  required VoidCallback onNewConversation,
  required ValueChanged<int> onSelectConversation,
  required ValueChanged<int> onRenameConversation,
  required ValueChanged<int> onDeleteConversation,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetCtx) => SizedBox(
      height: MediaQuery.sizeOf(sheetCtx).height * 0.7,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Text('会话', style: Theme.of(sheetCtx).textTheme.titleLarge),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.add),
                  tooltip: '新会话',
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    onNewConversation();
                  },
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: conversations.isEmpty
                ? const Center(child: Text('暂无会话'))
                : ListView.builder(
                    itemCount: conversations.length,
                    itemBuilder: (ctx, index) {
                      final conversation = conversations[index];
                      final active = conversation.id == activeConversationId;
                      return ListTile(
                        selected: active,
                        leading: const Icon(Icons.chat_bubble_outline),
                        title: Text(
                          conversation.title ?? '新对话',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          onSelectConversation(conversation.id);
                        },
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit, size: 20),
                              tooltip: '重命名会话',
                              onPressed: () {
                                Navigator.pop(ctx);
                                onRenameConversation(conversation.id);
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, size: 20),
                              tooltip: '删除会话',
                              onPressed: () {
                                Navigator.pop(ctx);
                                onDeleteConversation(conversation.id);
                              },
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    ),
  );
}

Future<String?> showSpoilerProtectionSheet(
  BuildContext context, {
  required SpoilerProtectionLevel defaultLevel,
  required SpoilerProtectionLevel? currentOverride,
}) {
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => SafeArea(
      child: SizedBox(
        height: (MediaQuery.sizeOf(sheetContext).height * 0.68)
            .clamp(300.0, 480.0)
            .toDouble(),
        child: Column(
          children: [
            ListTile(
              title: const Text('本书防剧透范围'),
              subtitle: Text(
                currentOverride == null
                    ? '跟随全局 · ${spoilerProtectionLabel(defaultLevel)}'
                    : spoilerProtectionLabel(currentOverride),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 6),
                children: [
                  SpoilerChoiceTile(
                    selected: currentOverride == null,
                    icon:
                        currentOverride == null ? Icons.check : Icons.settings,
                    title: '跟随全局设置',
                    subtitle: spoilerProtectionLabel(defaultLevel),
                    onTap: () => Navigator.pop(sheetContext, 'inherit'),
                  ),
                  for (final level in SpoilerProtectionLevel.values)
                    SpoilerChoiceTile(
                      selected: currentOverride == level,
                      icon: currentOverride == level
                          ? Icons.check
                          : level == SpoilerProtectionLevel.fullBook
                              ? Icons.warning_amber
                              : Icons.shield_outlined,
                      title: spoilerProtectionLabel(level),
                      onTap: () => Navigator.pop(sheetContext, level.wireName),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

void showProviderSwitcherSheet(
  BuildContext context, {
  required List<AiProvider> providers,
  required int? activeProviderId,
  required ValueChanged<AiProvider> onSelectProvider,
  required VoidCallback onManageProviders,
}) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (sheetCtx) {
      final theme = Theme.of(sheetCtx);
      return SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: (MediaQuery.sizeOf(sheetCtx).height * 0.65)
                .clamp(280.0, 520.0)
                .toDouble(),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
                child: Row(
                  children: [
                    Text('切换 AI 模型', style: theme.textTheme.titleLarge),
                    const Spacer(),
                    TextButton.icon(
                      key: const Key('ai-provider-switcher-manage'),
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        onManageProviders();
                      },
                      icon: const Icon(Icons.tune_rounded, size: 18),
                      label: const Text('管理'),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: providers.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('还没有配置 AI 服务'),
                      )
                    : ListView.builder(
                        shrinkWrap: true,
                        itemCount: providers.length,
                        itemBuilder: (ctx, index) {
                          final provider = providers[index];
                          final active = provider.id == activeProviderId;
                          final subtitleParts = <String>[
                            if (provider.modelName.trim().isNotEmpty)
                              provider.modelName.trim(),
                            provider.type,
                          ];
                          return ListTile(
                            key: ValueKey('ai-provider-option-${provider.id}'),
                            selected: active,
                            leading: Icon(
                              active
                                  ? Icons.check_circle_rounded
                                  : Icons.smart_toy_outlined,
                              color: active ? theme.colorScheme.primary : null,
                            ),
                            title: Text(
                              provider.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: subtitleParts.isEmpty
                                ? null
                                : Text(
                                    subtitleParts.join(' · '),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                            onTap: () {
                              Navigator.pop(ctx);
                              if (!active) onSelectProvider(provider);
                            },
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
