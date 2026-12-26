import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../database/app_database.dart';
import '../../providers/ai/agent_models.dart';
import '../../services/tts_service.dart';
import '../../widgets/ai_chat_panel.dart';
import '../../widgets/glass_container.dart';
import '../../widgets/tts_control_panel.dart';
import '../notes/note_editor.dart';
import 'reader_controller.dart';
import 'reader_highlights.dart';
import '../../theme/glass_page_route.dart';

class ReaderOverlays {
  static void showTtsPanel(
    BuildContext context,
    String content, {
    Listenable? chapterListenable,
    int Function()? currentChapterIndex,
    int chapterCount = 0,
    Future<void> Function()? onPreviousChapter,
    Future<void> Function()? onNextChapter,
    Future<void> Function()? onBeforePlay,
    Future<void> Function()? onStartPlayback,
    Future<void> Function(double rate)? onSpeechRateChanged,
    Future<void> Function(String language)? onLanguageChanged,
    Future<void> Function(TTSVoice? voice)? onVoiceChanged,
    Future<void> Function(TTSSleepTimerOption option)? onSleepTimerChanged,
    Future<void> Function()? onResetBookSettings,
  }) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.8,
            ),
            child: GlassContainer.stable(
              borderRadius: 24,
              color: Theme.of(context).colorScheme.surface,
              child: TtsControlPanel(
                content: content,
                chapterListenable: chapterListenable,
                currentChapterIndex: currentChapterIndex,
                chapterCount: chapterCount,
                onPreviousChapter: onPreviousChapter,
                onNextChapter: onNextChapter,
                onBeforePlay: onBeforePlay,
                onStartPlayback: onStartPlayback,
                onSpeechRateChanged: onSpeechRateChanged,
                onLanguageChanged: onLanguageChanged,
                onVoiceChanged: onVoiceChanged,
                onSleepTimerChanged: onSleepTimerChanged,
                onResetBookSettings: onResetBookSettings,
              ),
            ),
          ),
        );
      },
    );
  }

  static Future<bool> showEpubFootnote(
    BuildContext context, {
    required String text,
    String? label,
  }) async {
    final openInText = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        final theme = Theme.of(sheetContext);
        return SafeArea(
          top: false,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.65,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          label?.trim().isNotEmpty == true ? label! : '脚注',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '关闭脚注',
                        onPressed: () => Navigator.of(sheetContext).pop(false),
                        icon: const Icon(Icons.close_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Flexible(
                    child: SingleChildScrollView(
                      child: SelectableText(
                        text,
                        style: theme.textTheme.bodyLarge?.copyWith(height: 1.7),
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => Navigator.of(sheetContext).pop(true),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: const Text('在正文中打开'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
    return openInText ?? false;
  }

  static Future<void> showImagePreview(
    BuildContext context, {
    required Uint8List bytes,
    String? caption,
  }) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.88),
      builder: (dialogContext) {
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: SafeArea(
            child: Stack(
              fit: StackFit.expand,
              children: [
                InteractiveViewer(
                  minScale: 0.8,
                  maxScale: 5.0,
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Image.memory(
                        bytes,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                      ),
                    ),
                  ),
                ),
                if (caption != null && caption.trim().isNotEmpty)
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 20,
                    child: Text(
                      caption.trim(),
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                      ),
                    ),
                  ),
                Positioned(
                  top: 8,
                  right: 12,
                  child: IconButton.filledTonal(
                    key: const Key('epub-image-preview-close'),
                    tooltip: '关闭预览',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    icon: const Icon(Icons.close_rounded),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  static void showAiPanel(
    BuildContext context, {
    required int bookId,
    Book? book,
    Chapter? chapter,
    required ReaderController controller,
    String? chapterContent,
    String? initialPrompt,
    AiPromptDraft? initialDraft,
    String? selectedText,
    SpoilerProtectionLevel spoilerProtectionLevel =
        SpoilerProtectionLevel.strict,
    ValueChanged<AiSourceReference>? onOpenReference,
  }) {
    final effectiveDraft = resolveInitialDraft(
      initialDraft: initialDraft,
      initialPrompt: initialPrompt,
      selectedText: selectedText,
    );
    final effectiveInitialPrompt =
        effectiveDraft == null ? initialPrompt : null;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) {
        return FractionallySizedBox(
          heightFactor: 0.85,
          child: GlassContainer.stable(
            borderRadius: 24,
            color:
                Theme.of(context).colorScheme.surface.withValues(alpha: 0.98),
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Theme.of(context).dividerColor,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Expanded(
                  child: AiChatPanel(
                    initialPrompt: effectiveInitialPrompt,
                    initialDraft: effectiveDraft,
                    chapterContent: chapterContent,
                    agentContext: AgentContext(
                      bookId: bookId,
                      bookTitle: book?.title,
                      currentChapterId: chapter?.id,
                      currentChapterTitle: chapter?.title,
                      currentChapterOrder: controller.currentChapterIndex,
                      currentPosition: controller.scrollPosition,
                      selectedText: selectedText,
                      spoilerProtectionLevel: spoilerProtectionLevel,
                    ),
                    onOpenReference: onOpenReference == null
                        ? null
                        : (reference) {
                            Navigator.of(context).pop();
                            onOpenReference(reference);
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

  static AiPromptDraft? draftFromLegacyPrompt(String? prompt) {
    if (prompt == null) return null;
    final split = prompt.indexOf('\n\n');
    if (split <= 0 || split >= prompt.length - 2) return null;
    final attachmentContent = prompt.substring(split + 2).trim();
    if (attachmentContent.length < 40) return null;
    return AiPromptDraft(
      instruction: prompt.substring(0, split).trim(),
      attachments: [
        AiAttachment(
          id: 'legacy-${DateTime.now().microsecondsSinceEpoch}',
          title: '长文本内容',
          content: attachmentContent,
        ),
      ],
    );
  }

  static AiPromptDraft selectionPromptDraft(String text) {
    return AiPromptDraft(
      instruction: '请解释这段选中文本，并结合上下文说明它在当前章节中的含义。',
      attachments: [
        AiAttachment(
          id: 'selection-${DateTime.now().microsecondsSinceEpoch}',
          title: '选中文本',
          content: text,
          kind: AiAttachment.selectionKind,
        ),
      ],
    );
  }

  static AiPromptDraft? resolveInitialDraft({
    AiPromptDraft? initialDraft,
    String? initialPrompt,
    String? selectedText,
  }) {
    if (initialDraft != null) return initialDraft;
    final legacyDraft = draftFromLegacyPrompt(initialPrompt);
    if (legacyDraft != null) return legacyDraft;
    if (initialPrompt != null) return null;
    final normalizedSelection = selectedText?.trim();
    if (normalizedSelection == null || normalizedSelection.isEmpty) return null;
    return selectionPromptDraft(normalizedSelection);
  }

  static String? surroundingTextAtPosition(
    String content,
    double position, {
    int maxChars = 1200,
  }) {
    final text = content.trim();
    if (text.isEmpty || maxChars <= 0) return null;
    if (text.length <= maxChars) return text;

    final normalizedPosition =
        position.isFinite ? position.clamp(0.0, 1.0).toDouble() : 0.0;
    final anchor = (normalizedPosition * (text.length - 1)).round();
    final maxStart = text.length - maxChars;
    final start = (anchor - maxChars ~/ 2).clamp(0, maxStart).toInt();
    return text.substring(start, start + maxChars);
  }

  static double? positionForSearchQuery(String content, String query) {
    final normalizedContent = content.toLowerCase();
    if (normalizedContent.isEmpty) return null;

    final candidates = <String>[
      query.trim(),
      ...query
          .trim()
          .split(RegExp(r'\s+'))
          .map((term) => term.replaceAll(RegExp(r'["“”‘’»«]+'), '').trim())
          .where((term) => term.isNotEmpty),
    ];

    int? bestIndex;
    for (final candidate in candidates) {
      if (candidate.isEmpty) continue;
      final index = normalizedContent.indexOf(candidate.toLowerCase());
      if (index >= 0 && (bestIndex == null || index < bestIndex)) {
        bestIndex = index;
      }
    }
    if (bestIndex == null) return null;
    return (bestIndex / content.length).clamp(0.0, 1.0).toDouble();
  }

  static Future<int> handleNote(
    BuildContext context, {
    required int bookId,
    required Chapter chapter,
    required String text,
    required int start,
    required int end,
    required dynamic noteService, // Passed from provider
    VoidCallback? onCreated,
  }) async {
    final int noteId = await noteService.createNote(
      bookId: bookId,
      chapterId: chapter.id,
      type: 'note',
      selectedText: text,
      content: '',
      positionStart: start,
      positionEnd: end,
    );
    onCreated?.call();

    if (context.mounted) {
      await Navigator.of(context, rootNavigator: true).push<void>(
        GlassPageRoute(builder: (_) => NoteEditor(noteId: noteId)),
      );
    }
    return noteId;
  }

  static Future<int> handleHighlight(
    BuildContext context, {
    required int bookId,
    required Chapter chapter,
    required String text,
    required int start,
    required int end,
    required dynamic noteService,
  }) async {
    final int noteId = await noteService.createNote(
      bookId: bookId,
      chapterId: chapter.id,
      type: 'highlight',
      selectedText: text,
      content: '',
      positionStart: start,
      positionEnd: end,
    );

    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已添加高亮'),
          duration: Duration(seconds: 2),
        ),
      );
    }
    return noteId;
  }

  static Future<void> showAnnotationSheet(
    BuildContext context, {
    required Note note,
    required Future<void> Function() onEdit,
    required Future<void> Function() onDelete,
    Future<void> Function(HighlightColor color)? onColorChanged,
  }) async {
    final hasCommentary = note.content?.trim().isNotEmpty ?? false;
    final isPlainHighlight = note.type == 'highlight' && !hasCommentary;
    var selectedColor = HighlightColor.fromStorage(note.color);
    final action = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final theme = Theme.of(sheetContext);
            final quote = note.selectedText?.trim();
            return SafeArea(
              top: false,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.65,
                ),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              isPlainHighlight ? '划线' : '笔记',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '关闭',
                            onPressed: () => Navigator.of(sheetContext).pop(),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                      if (onColorChanged != null) ...[
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            Text(
                              '颜色',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(width: 12),
                            for (final color in HighlightColor.values)
                              Padding(
                                padding: const EdgeInsets.only(right: 10),
                                child: Tooltip(
                                  message: color.label,
                                  child: InkWell(
                                    key: Key(
                                      'annotation-color-${color.storageValue}',
                                    ),
                                    customBorder: const CircleBorder(),
                                    onTap: () async {
                                      if (selectedColor == color) return;
                                      setSheetState(
                                        () => selectedColor = color,
                                      );
                                      await onColorChanged(color);
                                    },
                                    child: Container(
                                      width: 28,
                                      height: 28,
                                      decoration: BoxDecoration(
                                        color: color.swatch,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: selectedColor == color
                                              ? theme.colorScheme.onSurface
                                              : Colors.transparent,
                                          width: 2,
                                        ),
                                      ),
                                      child: selectedColor == color
                                          ? const Icon(
                                              Icons.check_rounded,
                                              size: 16,
                                              color: Colors.black87,
                                            )
                                          : null,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ],
                      if (quote != null && quote.isNotEmpty) ...[
                        const SizedBox(height: 10),
                        Flexible(
                          child: SingleChildScrollView(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color:
                                        theme.colorScheme.surfaceContainerHigh,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border(
                                      left: BorderSide(
                                        color: selectedColor.swatch,
                                        width: 3.5,
                                      ),
                                    ),
                                  ),
                                  child: SelectableText(
                                    quote,
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontStyle: FontStyle.italic,
                                      height: 1.6,
                                    ),
                                  ),
                                ),
                                if (hasCommentary) ...[
                                  const SizedBox(height: 12),
                                  SelectableText(
                                    note.content!.trim(),
                                    style: theme.textTheme.bodyLarge?.copyWith(
                                      height: 1.6,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                        ),
                      ] else if (hasCommentary) ...[
                        const SizedBox(height: 8),
                        Flexible(
                          child: SingleChildScrollView(
                            child: SelectableText(
                              note.content!.trim(),
                              style: theme.textTheme.bodyLarge?.copyWith(
                                height: 1.6,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton.icon(
                            key: const Key('reader-annotation-delete'),
                            onPressed: () =>
                                Navigator.of(sheetContext).pop('delete'),
                            icon: Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                              color: theme.colorScheme.error,
                            ),
                            label: Text(
                              isPlainHighlight ? '删除划线' : '删除笔记',
                              style: TextStyle(color: theme.colorScheme.error),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.tonalIcon(
                            key: const Key('reader-annotation-edit'),
                            onPressed: () =>
                                Navigator.of(sheetContext).pop('edit'),
                            icon: const Icon(Icons.edit_note_rounded, size: 18),
                            label: Text(hasCommentary ? '编辑笔记' : '写批注'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
    if (action == 'delete') {
      await onDelete();
    } else if (action == 'edit') {
      await onEdit();
    }
  }
}
