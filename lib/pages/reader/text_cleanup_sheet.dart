import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/text_cleanup_rule.dart';
import '../../providers/text_cleanup_provider.dart';
import '../../services/text_cleanup_service.dart';
import '../../widgets/glass_container.dart';

/// 文本净化与听书纠音规则管理面板（支持全局与单书规则、正文/听书作用域、常用模板与实时预览）。
class TextCleanupSheet extends ConsumerWidget {
  final int? bookId;
  final String? bookTitle;
  final String sampleText;

  const TextCleanupSheet({
    super.key,
    this.bookId,
    this.bookTitle,
    this.sampleText = '',
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final allRules = ref.watch(textCleanupRulesProvider);
    final bookRules = bookId == null
        ? const <TextCleanupRule>[]
        : [
            for (final rule in allRules)
              if (rule.bookId == bookId) rule,
          ];
    final globalRules = [
      for (final rule in allRules)
        if (rule.bookId == null) rule,
    ];

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.84,
        ),
        child: ScaffoldMessenger(
          child: ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: GlassContainer.stable(
                borderRadius: 24,
                color: theme.colorScheme.surface,
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
                        child: Row(
                          children: [
                            Icon(
                              Icons.cleaning_services_outlined,
                              size: 20,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    '文本净化与听书纠音',
                                    style: theme.textTheme.titleMedium?.copyWith(
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  Text(
                                    '可分别作用于正文显示或听书发音，不修改原始书籍文件',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            FilledButton.tonalIcon(
                              key: const Key('add-cleanup-rule-button'),
                              onPressed: () => _openRuleEditor(context, ref),
                              icon: const Icon(Icons.add_rounded, size: 18),
                              label: const Text('新增'),
                            ),
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      Flexible(
                        child: Builder(
                          builder: (sheetCtx) => ListView(
                            shrinkWrap: true,
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
                            children: [
                              _buildPresetsSection(sheetCtx, ref),
                              if (bookId != null) ...[
                                const SizedBox(height: 14),
                                _buildRuleSection(
                                  sheetCtx,
                                  ref,
                                  title: '本书专属（${bookTitle ?? '当前书籍'}）',
                                  emptyHint: '暂未给本书设置专属净化或听书纠音规则',
                                  rules: bookRules,
                                ),
                              ],
                              const SizedBox(height: 14),
                              _buildRuleSection(
                                sheetCtx,
                                ref,
                                title: '全局规则（所有书籍生效）',
                                emptyHint: '暂未设置全局替换或听书纠音规则',
                                rules: globalRules,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPresetsSection(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '常用模板（一键添加为全局规则）',
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final preset in TextCleanupService.presetTemplates)
              ActionChip(
                avatar: Icon(
                  preset.scope == TextCleanupScope.tts
                      ? Icons.record_voice_over_outlined
                      : Icons.auto_fix_high_rounded,
                  size: 16,
                ),
                label: Text(preset.name),
                onPressed: () {
                  final added = ref
                      .read(textCleanupRulesProvider.notifier)
                      .addPreset(preset);
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(
                        content: Text(
                          added ? '已添加全局规则「${preset.name}」' : '该模板已存在',
                        ),
                      ),
                    );
                },
              ),
          ],
        ),
      ],
    );
  }

  Widget _buildRuleSection(
    BuildContext context,
    WidgetRef ref, {
    required String title,
    required String emptyHint,
    required List<TextCleanupRule> rules,
  }) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        if (rules.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              emptyHint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          )
        else
          for (final rule in rules)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              elevation: 0,
              color: theme.colorScheme.surfaceContainerLow,
              child: ListTile(
                contentPadding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
                title: Text(
                  rule.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          _ScopeBadge(scope: rule.scope),
                          if (rule.isRegex)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: theme.colorScheme.primaryContainer,
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                '正则',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: theme.colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '「${rule.pattern}」→「${rule.replacement.isEmpty ? '删除' : rule.replacement}」',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Transform.scale(
                      scale: 0.88,
                      child: Switch(
                        value: rule.enabled,
                        onChanged: (value) => ref
                            .read(textCleanupRulesProvider.notifier)
                            .toggleRule(rule.id, value),
                      ),
                    ),
                    IconButton(
                      tooltip: '编辑规则',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.edit_outlined, size: 18),
                      onPressed: () =>
                          _openRuleEditor(context, ref, existing: rule),
                    ),
                    IconButton(
                      tooltip: '删除规则',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 36,
                        minHeight: 36,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.delete_outline_rounded, size: 18),
                      onPressed: () => ref
                          .read(textCleanupRulesProvider.notifier)
                          .removeRule(rule.id),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  Future<void> _openRuleEditor(
    BuildContext context,
    WidgetRef ref, {
    TextCleanupRule? existing,
  }) async {
    final draft = await showDialog<TextCleanupRule>(
      context: context,
      builder: (_) => _TextCleanupRuleDialog(
        bookId: bookId,
        existing: existing,
        sampleText: sampleText,
      ),
    );
    if (draft == null) return;
    final notifier = ref.read(textCleanupRulesProvider.notifier);
    if (existing == null) {
      notifier.addRule(
        name: draft.name,
        pattern: draft.pattern,
        replacement: draft.replacement,
        isRegex: draft.isRegex,
        caseSensitive: draft.caseSensitive,
        bookId: draft.bookId,
        scope: draft.scope,
      );
    } else {
      notifier.updateRule(draft);
    }
  }
}

class _ScopeBadge extends StatelessWidget {
  final TextCleanupScope scope;

  const _ScopeBadge({required this.scope});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, bg, fg) = switch (scope) {
      TextCleanupScope.display => (
          '正文',
          theme.colorScheme.surfaceContainerHighest,
          theme.colorScheme.onSurfaceVariant,
        ),
      TextCleanupScope.tts => (
          '听书纠音',
          theme.colorScheme.tertiaryContainer,
          theme.colorScheme.onTertiaryContainer,
        ),
      TextCleanupScope.both => (
          '正文+听书',
          theme.colorScheme.secondaryContainer,
          theme.colorScheme.onSecondaryContainer,
        ),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(color: fg),
      ),
    );
  }
}

class _TextCleanupRuleDialog extends StatefulWidget {
  final int? bookId;
  final TextCleanupRule? existing;
  final String sampleText;

  const _TextCleanupRuleDialog({
    required this.bookId,
    required this.existing,
    required this.sampleText,
  });

  @override
  State<_TextCleanupRuleDialog> createState() => _TextCleanupRuleDialogState();
}

class _TextCleanupRuleDialogState extends State<_TextCleanupRuleDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _patternController;
  late final TextEditingController _replacementController;
  late bool _isRegex;
  late bool _caseSensitive;
  late bool _scopeToCurrentBook;
  late TextCleanupScope _scope;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _nameController = TextEditingController(text: existing?.name ?? '');
    _patternController = TextEditingController(text: existing?.pattern ?? '');
    _replacementController =
        TextEditingController(text: existing?.replacement ?? '');
    _isRegex = existing?.isRegex ?? false;
    _caseSensitive = existing?.caseSensitive ?? true;
    _scopeToCurrentBook = widget.bookId != null &&
        (existing != null ? existing.bookId != null : true);
    _scope = existing?.scope ?? TextCleanupScope.display;
  }

  @override
  void dispose() {
    _nameController.dispose();
    _patternController.dispose();
    _replacementController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final excerpt = widget.sampleText.length > 160
        ? widget.sampleText.substring(0, 160)
        : widget.sampleText;
    final previewRule = TextCleanupRule(
      id: 'preview',
      name: 'preview',
      pattern: _patternController.text,
      replacement: _replacementController.text,
      isRegex: _isRegex,
      caseSensitive: _caseSensitive,
      scope: _scope,
    );
    final validationError = _patternController.text.isEmpty
        ? null
        : TextCleanupService.validatePattern(
            _patternController.text,
            isRegex: _isRegex,
          );
    final previewResult = (excerpt.isNotEmpty && validationError == null)
        ? TextCleanupService.apply(excerpt, [previewRule])
        : null;
    final isTtsOnly = _scope == TextCleanupScope.tts;

    return AlertDialog(
      title: Text(widget.existing == null ? '新增净化 / 纠音规则' : '编辑净化 / 纠音规则'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '生效阶段',
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final option in TextCleanupScope.values)
                    ChoiceChip(
                      label: Text(option.label),
                      selected: _scope == option,
                      onSelected: (_) => setState(() => _scope = option),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameController,
                decoration: InputDecoration(
                  labelText: '规则名称（可选）',
                  hintText: isTtsOnly
                      ? '例如：修正多音字读音 / 跳过注释'
                      : '例如：去除网站水印 / 统一角色译名',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _patternController,
                decoration: InputDecoration(
                  labelText: _isRegex ? '匹配正则' : '查找文本',
                  hintText: _isRegex
                      ? (isTtsOnly ? r'例如：【[^】]*】' : r'例如：\n{3,}')
                      : (isTtsOnly ? '例如：长孙 / 行长' : '例如：某网站首发'),
                  errorText: _errorText ?? validationError,
                ),
                onChanged: (_) => setState(() => _errorText = null),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _replacementController,
                decoration: InputDecoration(
                  labelText: isTtsOnly
                      ? '朗读替换为（留空表示听书时跳过）'
                      : '替换为（留空表示删除）',
                  hintText: isTtsOnly
                      ? '例如：掌孙 / 航长（正文显示不变）'
                      : r'正则支持 $1 捕获组与 \n',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  FilterChip(
                    label: const Text('正则表达式'),
                    selected: _isRegex,
                    onSelected: (v) => setState(() => _isRegex = v),
                  ),
                  FilterChip(
                    label: const Text('区分大小写'),
                    selected: _caseSensitive,
                    onSelected: (v) => setState(() => _caseSensitive = v),
                  ),
                  if (widget.bookId != null) ...[
                    ChoiceChip(
                      label: const Text('仅本书生效'),
                      selected: _scopeToCurrentBook,
                      onSelected: (_) =>
                          setState(() => _scopeToCurrentBook = true),
                    ),
                    ChoiceChip(
                      label: const Text('全部书籍生效'),
                      selected: !_scopeToCurrentBook,
                      onSelected: (_) =>
                          setState(() => _scopeToCurrentBook = false),
                    ),
                  ],
                ],
              ),
              if (previewResult != null && previewResult != excerpt) ...[
                const SizedBox(height: 12),
                Text(
                  isTtsOnly ? '听书送入语音引擎预览' : '当前章片段替换预览',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 4),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    previewResult,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () {
            final err = TextCleanupService.validatePattern(
              _patternController.text,
              isRegex: _isRegex,
            );
            if (err != null) {
              setState(() => _errorText = err);
              return;
            }
            final targetBookId = _scopeToCurrentBook ? widget.bookId : null;
            final existing = widget.existing;
            final trimmedName = _nameController.text.trim();
            final result = existing == null
                ? TextCleanupRule(
                    id: '',
                    name: trimmedName.isEmpty
                        ? _patternController.text
                        : trimmedName,
                    pattern: _patternController.text,
                    replacement: _replacementController.text,
                    isRegex: _isRegex,
                    caseSensitive: _caseSensitive,
                    bookId: targetBookId,
                    scope: _scope,
                  )
                : existing.copyWith(
                    name: trimmedName.isEmpty
                        ? _patternController.text
                        : trimmedName,
                    pattern: _patternController.text,
                    replacement: _replacementController.text,
                    isRegex: _isRegex,
                    caseSensitive: _caseSensitive,
                    bookId: targetBookId,
                    clearBookId: targetBookId == null,
                    scope: _scope,
                  );
            Navigator.of(context).pop(result);
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}
