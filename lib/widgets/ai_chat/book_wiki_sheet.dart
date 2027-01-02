import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/book_wiki_entry.dart';
import '../../providers/ai/agent_models.dart';
import '../../providers/book_wiki_provider.dart';
import '../empty_state.dart';
import '../glass_container.dart';
import 'ai_markdown_style.dart';
import 'source_reference_list.dart';

/// 弹出「存入 / 编辑本书人物设定档案」对话框。
Future<BookWikiEntry?> showSaveToWikiDialog(
  BuildContext context, {
  required int bookId,
  BookWikiEntry? existing,
  String? initialName,
  String initialSummary = '',
  int? currentChapterIndex,
  String? currentChapterTitle,
  List<AiSourceReference> sourceReferences = const [],
  bool createdUnderFullBook = false,
}) {
  return showDialog<BookWikiEntry>(
    context: context,
    builder: (_) => _BookWikiEditorDialog(
      bookId: bookId,
      existing: existing,
      initialName: initialName,
      initialSummary: initialSummary,
      currentChapterIndex: currentChapterIndex,
      currentChapterTitle: currentChapterTitle,
      sourceReferences: sourceReferences,
      createdUnderFullBook: createdUnderFullBook,
    ),
  );
}

/// 弹出本书「防剧透人物 / 设定档案」抽屉。
Future<void> showBookWikiSheet(
  BuildContext context, {
  required int bookId,
  required String bookTitle,
  required SpoilerProtectionLevel spoilerLevel,
  int? currentChapterIndex,
  String? currentChapterTitle,
  ValueChanged<AiSourceReference>? onOpenReference,
  ValueChanged<String>? onAskAiPrompt,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.2),
    builder: (_) => _BookWikiSheet(
      bookId: bookId,
      bookTitle: bookTitle,
      spoilerLevel: spoilerLevel,
      currentChapterIndex: currentChapterIndex,
      currentChapterTitle: currentChapterTitle,
      onOpenReference: onOpenReference,
      onAskAiPrompt: onAskAiPrompt,
    ),
  );
}

class _BookWikiSheet extends ConsumerStatefulWidget {
  final int bookId;
  final String bookTitle;
  final SpoilerProtectionLevel spoilerLevel;
  final int? currentChapterIndex;
  final String? currentChapterTitle;
  final ValueChanged<AiSourceReference>? onOpenReference;
  final ValueChanged<String>? onAskAiPrompt;

  const _BookWikiSheet({
    required this.bookId,
    required this.bookTitle,
    required this.spoilerLevel,
    this.currentChapterIndex,
    this.currentChapterTitle,
    this.onOpenReference,
    this.onAskAiPrompt,
  });

  @override
  ConsumerState<_BookWikiSheet> createState() => _BookWikiSheetState();
}

class _BookWikiSheetState extends ConsumerState<_BookWikiSheet> {
  final _searchCtrl = TextEditingController();
  BookWikiCategory? _selectedCategory;
  String _query = '';

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _addEntry() async {
    await showSaveToWikiDialog(
      context,
      bookId: widget.bookId,
      currentChapterIndex: widget.currentChapterIndex,
      currentChapterTitle: widget.currentChapterTitle,
      createdUnderFullBook:
          widget.spoilerLevel == SpoilerProtectionLevel.fullBook,
    );
  }

  Future<void> _editEntry(BookWikiEntry entry) async {
    await showSaveToWikiDialog(
      context,
      bookId: widget.bookId,
      existing: entry,
      currentChapterIndex: widget.currentChapterIndex,
      currentChapterTitle: widget.currentChapterTitle,
      sourceReferences: entry.sourceReferences,
      createdUnderFullBook:
          widget.spoilerLevel == SpoilerProtectionLevel.fullBook,
    );
  }

  Future<void> _deleteEntry(BookWikiEntry entry) async {
    final confirmed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('删除词条'),
            content: Text('确定删除设定档案「${entry.name}」吗？'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(
                  '删除',
                  style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                ),
              ),
            ],
          ),
        ) ??
        false;
    if (!confirmed || !mounted) return;
    await ref
        .read(bookWikiEntriesProvider(widget.bookId).notifier)
        .delete(entry.id);
  }

  void _askAiToRefresh(BookWikiEntry entry) {
    final callback = widget.onAskAiPrompt;
    if (callback == null) return;
    Navigator.pop(context);
    callback(
      '请严格在当前已读范围内，整理并补充关于「${entry.name}」（${entry.category.label}）的最新档案：'
      '包含身份/背景、关键经历、与其他角色的关系，并附上相关原文出处。\n'
      '（已有档案摘要：${entry.summary}）',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final allEntries = ref.watch(bookWikiEntriesProvider(widget.bookId));

    final visible = <BookWikiEntry>[];
    var hiddenCount = 0;
    for (final entry in allEntries) {
      if (entry.isVisibleUnder(
        spoilerLevel: widget.spoilerLevel,
        currentChapterIndex: widget.currentChapterIndex,
      )) {
        visible.add(entry);
      } else {
        hiddenCount++;
      }
    }

    final normalizedQuery = _query.trim().toLowerCase();
    final filtered = visible.where((entry) {
      if (_selectedCategory != null && entry.category != _selectedCategory) {
        return false;
      }
      if (normalizedQuery.isEmpty) return true;
      return entry.name.toLowerCase().contains(normalizedQuery) ||
          entry.summary.toLowerCase().contains(normalizedQuery) ||
          entry.aliases.any((a) => a.toLowerCase().contains(normalizedQuery));
    }).toList(growable: false);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 20, 12, 12),
        child: GlassContainer.stable(
          borderRadius: 28,
          color: theme.colorScheme.surface,
          border: Border.all(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.3),
          ),
          child: Material(
            type: MaterialType.transparency,
            child: SizedBox(
              height: screenHeight * 0.82,
              child: Column(
                children: [
                  const SizedBox(height: 8),
                  Container(
                    width: 42,
                    height: 4,
                    decoration: BoxDecoration(
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 10, 12, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '人物与设定档案',
                                style: theme.textTheme.titleLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '《${widget.bookTitle}》 · 共 ${visible.length} 条',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        FilledButton.tonalIcon(
                          key: const Key('wiki-add-entry-button'),
                          onPressed: () => unawaited(_addEntry()),
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('新建'),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close_rounded),
                        ),
                      ],
                    ),
                  ),
                  if (hiddenCount > 0)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
                      child: Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.secondaryContainer
                              .withValues(alpha: 0.6),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 16,
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                '防剧透生效：已隐藏 $hiddenCount 条记录于更后进度或全书模式下的词条',
                                style: theme.textTheme.labelMedium?.copyWith(
                                  color: theme.colorScheme.onSecondaryContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
                    child: TextField(
                      key: const Key('wiki-search-input'),
                      controller: _searchCtrl,
                      decoration: InputDecoration(
                        hintText: '搜索人物、别名或设定…',
                        isDense: true,
                        prefixIcon: const Icon(Icons.search_rounded, size: 18),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清空',
                                icon: const Icon(Icons.clear_rounded, size: 18),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _query = '');
                                },
                              ),
                        filled: true,
                        fillColor: theme.colorScheme.surfaceContainerHighest,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(14),
                          borderSide: BorderSide.none,
                        ),
                      ),
                      onChanged: (v) => setState(() => _query = v),
                    ),
                  ),
                  SizedBox(
                    height: 44,
                    child: ListView(
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: const Text('全部'),
                            selected: _selectedCategory == null,
                            onSelected: (selected) {
                              if (selected) {
                                setState(() => _selectedCategory = null);
                              }
                            },
                          ),
                        ),
                        for (final cat in BookWikiCategory.values)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: ChoiceChip(
                              label: Text(cat.label),
                              selected: _selectedCategory == cat,
                              onSelected: (selected) {
                                setState(
                                  () => _selectedCategory =
                                      selected ? cat : null,
                                );
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 6),
                  Expanded(
                    child: filtered.isEmpty
                        ? Center(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(20),
                              child: EmptyState(
                                icon: Icons.auto_stories_outlined,
                                title: visible.isEmpty
                                    ? '还没有设定档案'
                                    : '没有匹配的词条',
                                subtitle: visible.isEmpty
                                    ? '在 AI 对话中问完人名或设定后，点回答下方「存入档案」即可按已读进度沉淀百科卡片。'
                                    : '试试切换分类或清空搜索词。',
                              ),
                            ),
                          )
                        : ListView.separated(
                            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                            itemCount: filtered.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 10),
                            itemBuilder: (ctx, index) {
                              final entry = filtered[index];
                              return _BookWikiCard(
                                entry: entry,
                                onEdit: () => unawaited(_editEntry(entry)),
                                onDelete: () => unawaited(_deleteEntry(entry)),
                                onAskAiRefresh: widget.onAskAiPrompt == null
                                    ? null
                                    : () => _askAiToRefresh(entry),
                                onOpenReference: widget.onOpenReference == null
                                    ? null
                                    : (refItem) {
                                        Navigator.pop(context);
                                        widget.onOpenReference!(refItem);
                                      },
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BookWikiCard extends StatelessWidget {
  final BookWikiEntry entry;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback? onAskAiRefresh;
  final ValueChanged<AiSourceReference>? onOpenReference;

  const _BookWikiCard({
    required this.entry,
    required this.onEdit,
    required this.onDelete,
    this.onAskAiRefresh,
    this.onOpenReference,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chapterBadge = entry.recordedChapterTitle != null &&
            entry.recordedChapterTitle!.trim().isNotEmpty
        ? '截至 ${entry.recordedChapterTitle!.trim()}'
        : (entry.recordedChapterIndex != null
            ? '截至第 ${entry.recordedChapterIndex! + 1} 章'
            : null);

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.25),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  entry.category.label,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onPrimaryContainer,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entry.name,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (onAskAiRefresh != null)
                IconButton(
                  tooltip: '让 AI 按当前进度补充',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.auto_awesome_outlined, size: 18),
                  onPressed: onAskAiRefresh,
                ),
              IconButton(
                tooltip: '编辑',
                visualDensity: VisualDensity.compact,
                icon: const Icon(Icons.edit_outlined, size: 18),
                onPressed: onEdit,
              ),
              IconButton(
                tooltip: '删除',
                visualDensity: VisualDensity.compact,
                icon: Icon(
                  Icons.delete_outline_rounded,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                onPressed: onDelete,
              ),
            ],
          ),
          if (entry.aliases.isNotEmpty || chapterBadge != null) ...[
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                if (chapterBadge != null)
                  Text(
                    chapterBadge,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                    ),
                  ),
                if (entry.aliases.isNotEmpty)
                  Text(
                    '别名：${entry.aliases.join('、')}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ],
          if (entry.summary.isNotEmpty) ...[
            const SizedBox(height: 8),
            MarkdownBody(
              data: entry.summary,
              selectable: true,
              styleSheet: aiMarkdownStyleSheet(theme),
            ),
          ],
          if (entry.sourceReferences.isNotEmpty)
            AiSourceReferenceList(
              references: entry.sourceReferences,
              onOpen: onOpenReference,
            ),
        ],
      ),
    );
  }
}

class _BookWikiEditorDialog extends ConsumerStatefulWidget {
  final int bookId;
  final BookWikiEntry? existing;
  final String? initialName;
  final String initialSummary;
  final int? currentChapterIndex;
  final String? currentChapterTitle;
  final List<AiSourceReference> sourceReferences;
  final bool createdUnderFullBook;

  const _BookWikiEditorDialog({
    required this.bookId,
    this.existing,
    this.initialName,
    this.initialSummary = '',
    this.currentChapterIndex,
    this.currentChapterTitle,
    this.sourceReferences = const [],
    this.createdUnderFullBook = false,
  });

  @override
  ConsumerState<_BookWikiEditorDialog> createState() =>
      _BookWikiEditorDialogState();
}

class _BookWikiEditorDialogState extends ConsumerState<_BookWikiEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _aliasesCtrl;
  late final TextEditingController _summaryCtrl;
  late BookWikiCategory _category;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(
      text: widget.existing?.name ?? widget.initialName ?? '',
    );
    _aliasesCtrl = TextEditingController(
      text: widget.existing?.aliases.join('、') ?? '',
    );
    _summaryCtrl = TextEditingController(
      text: widget.existing?.summary ?? widget.initialSummary,
    );
    _category = widget.existing?.category ?? BookWikiCategory.character;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _aliasesCtrl.dispose();
    _summaryCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    if (name.isEmpty) {
      setState(() => _error = '请输入词条名称');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final aliases = _aliasesCtrl.text
          .split(RegExp(r'[,，、;；]'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList(growable: false);
      final saved = await ref
          .read(bookWikiEntriesProvider(widget.bookId).notifier)
          .upsert(
            id: widget.existing?.id,
            name: name,
            category: _category,
            summary: _summaryCtrl.text.trim(),
            aliases: aliases,
            recordedChapterIndex: widget.currentChapterIndex ??
                widget.existing?.recordedChapterIndex,
            recordedChapterTitle: widget.currentChapterTitle ??
                widget.existing?.recordedChapterTitle,
            sourceReferences: widget.sourceReferences.isNotEmpty
                ? widget.sourceReferences
                : (widget.existing?.sourceReferences ?? const []),
            createdUnderFullBook: widget.createdUnderFullBook,
          );
      if (!mounted) return;
      Navigator.pop(context, saved);
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(widget.existing == null ? '存入人物/设定档案' : '编辑设定档案'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              key: const Key('wiki-editor-name'),
              controller: _nameCtrl,
              decoration: const InputDecoration(
                labelText: '名称（如人物名、组织、地点）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final cat in BookWikiCategory.values)
                  ChoiceChip(
                    label: Text(cat.label),
                    selected: _category == cat,
                    onSelected: (selected) {
                      if (selected) setState(() => _category = cat);
                    },
                  ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('wiki-editor-aliases'),
              controller: _aliasesCtrl,
              decoration: const InputDecoration(
                labelText: '别名 / 称呼（可选，逗号或顿号分隔）',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('wiki-editor-summary'),
              controller: _summaryCtrl,
              maxLines: 6,
              minLines: 3,
              decoration: const InputDecoration(
                labelText: '设定摘要（支持 Markdown）',
                alignLabelWithHint: true,
                border: OutlineInputBorder(),
              ),
            ),
            if (widget.sourceReferences.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                '将同时关联 ${widget.sourceReferences.length} 条原文出处，后续可一键跳回原文。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 8),
              Text(
                _error!,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('wiki-editor-save'),
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}
