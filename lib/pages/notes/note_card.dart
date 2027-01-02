import 'package:flutter/material.dart';
import '../../database/app_database.dart';
import '../../pages/reader/reader_highlights.dart';
import '../../widgets/glass_container.dart';
import '../../widgets/press_scale.dart';

class NoteCard extends StatelessWidget {
  final Note note;
  final List<Tag> tags;
  final VoidCallback? onTap;
  final VoidCallback? onDelete;
  final VoidCallback? onShareQuoteCard;

  const NoteCard({
    super.key,
    required this.note,
    this.tags = const [],
    this.onTap,
    this.onDelete,
    this.onShareQuoteCard,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return PressScale(
      scale: 0.98,
      child: GlassContainer.stable(
        margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        padding: EdgeInsets.zero,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(20),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (note.selectedText != null) ...[
                            Container(
                              padding: const EdgeInsets.only(left: 10),
                              decoration: BoxDecoration(
                                border: Border(
                                  left: BorderSide(
                                    width: 3,
                                    color: HighlightColor.fromStorage(
                                      note.color,
                                    ).swatch,
                                  ),
                                ),
                              ),
                              child: Text(
                                note.selectedText!,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontStyle: FontStyle.italic,
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                          ],
                          if (note.content != null)
                            Text(
                              note.content!,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    if (onShareQuoteCard != null || onDelete != null) ...[
                      const SizedBox(width: 4),
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (onShareQuoteCard != null)
                            IconButton(
                              tooltip: '生成书摘卡片',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.style_outlined, size: 20),
                              color: theme.colorScheme.primary,
                              onPressed: onShareQuoteCard,
                            ),
                          if (onDelete != null)
                            IconButton(
                              tooltip: '删除笔记',
                              visualDensity: VisualDensity.compact,
                              icon: const Icon(Icons.delete_outline),
                              color: theme.colorScheme.error,
                              onPressed: onDelete,
                            ),
                        ],
                      ),
                    ],
                  ],
                ),
                if (tags.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 4,
                    children: tags
                        .map((t) => Chip(
                              label: Text(t.name,
                                  style: const TextStyle(fontSize: 11)),
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                            ))
                        .toList(),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
