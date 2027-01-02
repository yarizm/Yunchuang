import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../../providers/ai/agent_models.dart';
import 'ai_markdown_style.dart';
import 'attachment_viewer.dart';
import 'chat_message.dart';
import 'source_reference_list.dart';

/// 单条 AI 对话气泡（含工具轨迹、Markdown 正文、附件卡片、来源引用、补存与重试操作）。
class AiMessageBubble extends StatelessWidget {
  static const _inlineAttachmentCharLimit = 4000;

  final ChatMsg message;
  final bool isLoading;
  final bool Function(String attachmentId) isAttachmentExpanded;
  final ValueChanged<String> onToggleAttachment;
  final ValueChanged<AiSourceReference>? onOpenReference;
  final ValueChanged<ChatMsg> onRetryPersistence;
  final ValueChanged<ChatMsg> onRetryMessage;
  final VoidCallback? onCopyMessage;
  final VoidCallback? onSaveAsNote;
  final VoidCallback? onSaveToWiki;
  final VoidCallback? onRegenerate;

  const AiMessageBubble({
    super.key,
    required this.message,
    required this.isLoading,
    required this.isAttachmentExpanded,
    required this.onToggleAttachment,
    required this.onOpenReference,
    required this.onRetryPersistence,
    required this.onRetryMessage,
    this.onCopyMessage,
    this.onSaveAsNote,
    this.onSaveToWiki,
    this.onRegenerate,
  });

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == 'user';
    final theme = Theme.of(context);
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        constraints: const BoxConstraints(maxWidth: 340),
        decoration: BoxDecoration(
          color: isUser
              ? theme.colorScheme.primary
              : theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (message.toolEvents.isNotEmpty) ...[
              for (final event in message.toolEvents)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.manage_search,
                        size: 14,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          event,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: isUser
                                ? theme.colorScheme.onPrimary
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 4),
            ],
            if (isUser)
              Text(
                message.content,
                style: TextStyle(color: theme.colorScheme.onPrimary),
              )
            else if (message.content.isEmpty && message.isStreaming)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.auto_awesome_rounded,
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 9),
                  Text(
                    '正在生成回答…',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              )
            else
              MarkdownBody(
                data: message.content,
                selectable: true,
                styleSheet: aiMarkdownStyleSheet(theme),
              ),
            for (final attachment in message.attachments)
              _buildAttachmentCard(context, attachment, isUser),
            if (!isUser && message.sourceReferences.isNotEmpty)
              AiSourceReferenceList(
                references: message.sourceReferences,
                onOpen: onOpenReference,
              ),
            if (!isUser &&
                message.role == 'assistant' &&
                !message.isStreaming &&
                message.content.trim().isNotEmpty &&
                (onCopyMessage != null ||
                    onSaveAsNote != null ||
                    onSaveToWiki != null ||
                    onRegenerate != null)) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 4,
                runSpacing: 2,
                children: [
                  if (onCopyMessage != null)
                    _BubbleActionButton(
                      key: const Key('ai-msg-copy'),
                      icon: Icons.copy_outlined,
                      label: '复制',
                      onPressed: onCopyMessage,
                    ),
                  if (onSaveAsNote != null)
                    _BubbleActionButton(
                      key: const Key('ai-msg-save-note'),
                      icon: Icons.note_add_outlined,
                      label: '存为笔记',
                      onPressed: onSaveAsNote,
                    ),
                  if (onSaveToWiki != null)
                    _BubbleActionButton(
                      key: const Key('ai-msg-save-wiki'),
                      icon: Icons.auto_stories_outlined,
                      label: '存入档案',
                      onPressed: onSaveToWiki,
                    ),
                  if (onRegenerate != null)
                    _BubbleActionButton(
                      key: const Key('ai-msg-regenerate'),
                      icon: Icons.refresh_rounded,
                      label: '重新生成',
                      onPressed: isLoading ? null : onRegenerate,
                    ),
                ],
              ),
            ],
            if (!isUser && message.isUnsaved) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(
                    Icons.cloud_off_outlined,
                    size: 16,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '回答未保存',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: isLoading || message.isPersisting
                        ? null
                        : () => onRetryPersistence(message),
                    icon: message.isPersisting
                        ? const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined, size: 16),
                    label: Text(message.isPersisting ? '保存中' : '重新保存'),
                  ),
                ],
              ),
            ],
            if (message.retryDraft != null) ...[
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  onPressed: isLoading ? null : () => onRetryMessage(message),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('重试'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAttachmentCard(
    BuildContext context,
    AiAttachment attachment,
    bool isUser,
  ) {
    final expanded = isAttachmentExpanded(attachment.id);
    final useViewer = attachment.length > _inlineAttachmentCharLimit;
    final theme = Theme.of(context);
    final foreground = isUser
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.onSurface;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Semantics(
        button: true,
        label: useViewer ? '查看完整附件' : (expanded ? '收起附件' : '展开附件'),
        child: Material(
          color: isUser
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(12),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: useViewer
                ? () => unawaited(showAiAttachmentViewer(context, attachment))
                : () => onToggleAttachment(attachment.id),
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.notes,
                        size: 16,
                        color: foreground,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          attachment.summary,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: foreground,
                          ),
                        ),
                      ),
                      Icon(
                        useViewer
                            ? Icons.open_in_full
                            : (expanded
                                ? Icons.expand_less
                                : Icons.expand_more),
                        size: 20,
                        color: foreground,
                      ),
                    ],
                  ),
                  if (!useViewer && expanded) ...[
                    const SizedBox(height: 8),
                    Text(
                      attachment.content,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: foreground,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BubbleActionButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  const _BubbleActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return TextButton.icon(
      style: TextButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        minimumSize: Size.zero,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: theme.colorScheme.onSurfaceVariant,
      ),
      onPressed: onPressed,
      icon: Icon(icon, size: 15),
      label: Text(label, style: theme.textTheme.labelSmall),
    );
  }
}
