import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/book_source.dart';
import '../../providers/book_provider.dart';
import '../../providers/book_source_provider.dart';
import '../../providers/database_provider.dart';
import '../../providers/note_provider.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/glass_container.dart';

/// 统一的多书源管理页：支持 SilverBullet、GitHub 仓库、OPDS 书库与 RSS/Atom 订阅。
class BookSourcesPage extends ConsumerStatefulWidget {
  const BookSourcesPage({super.key});

  @override
  ConsumerState<BookSourcesPage> createState() => _BookSourcesPageState();
}

class _BookSourcesPageState extends ConsumerState<BookSourcesPage> {
  bool _syncingAll = false;
  final Set<String> _syncingSourceIds = {};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final sources = ref.watch(bookSourceConfigsProvider);
    final store = ref.watch(bookSourceStoreProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('在线书源'),
        actions: [
          if (sources.any((s) => s.enabled))
            TextButton.icon(
              key: const Key('book-sources-sync-all'),
              onPressed: _syncingAll ? null : _syncAll,
              icon: _syncingAll
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sync_rounded, size: 18),
              label: const Text('全部同步'),
            ),
          IconButton(
            key: const Key('book-sources-add-button'),
            tooltip: '添加书源',
            icon: const Icon(Icons.add_rounded),
            onPressed: () => _openSourceEditor(),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          GlassContainer.stable(
            borderRadius: 16,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启动应用时自动检查更新'),
                    subtitle: const Text('自动拉取已启用书源的新章节，正在阅读的书会自动避让'),
                    value: store.autoSyncEnabled,
                    onChanged: (value) async {
                      await store.setAutoSyncEnabled(value);
                      if (mounted) setState(() {});
                    },
                  ),
                  const Divider(height: 1),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('自动导入站点新书'),
                    subtitle: const Text('关闭后只更新书架里已有的连载，不自动拉取未导入书目'),
                    value: store.autoImportNewEnabled,
                    onChanged: (value) async {
                      await store.setAutoImportNewEnabled(value);
                      if (mounted) setState(() {});
                    },
                  ),
                  if (store.lastSyncSummary != null) ...[
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 4),
                      child: Text(
                        '最近同步：${store.lastSyncSummary}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 16),
          if (sources.isEmpty)
            GlassContainer.stable(
              borderRadius: 16,
              padding: const EdgeInsets.all(24),
              child: EmptyState(
                icon: Icons.cloud_download_outlined,
                title: '还没有配置在线书源',
                subtitle: '支持 SilverBullet 站点、GitHub Markdown 仓库、OPDS 书库与 RSS/Atom 连载订阅',
                action: FilledButton.icon(
                  onPressed: () => _openSourceEditor(),
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('添加第一个书源'),
                ),
              ),
            )
          else
            for (final source in sources) ...[
              _buildSourceCard(context, source),
              const SizedBox(height: 12),
            ],
        ],
      ),
    );
  }

  Widget _buildSourceCard(BuildContext context, BookSourceConfig source) {
    final theme = Theme.of(context);
    final busy = _syncingAll || _syncingSourceIds.contains(source.id);

    return GlassContainer.stable(
      key: Key('book-source-card-${source.id}'),
      borderRadius: 16,
      padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _SourceTypeChip(type: source.type),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  source.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Switch(
                value: source.enabled,
                onChanged: (value) async {
                  await ref
                      .read(bookSourceConfigsProvider.notifier)
                      .updateSource(source.copyWith(enabled: value));
                },
              ),
            ],
          ),
          if (source.url.trim() != source.displayName)
            Text(
              source.url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          if (source.type == BookSourceType.github &&
              (source.branch.isNotEmpty || source.rootPath.isNotEmpty)) ...[
            const SizedBox(height: 2),
            Text(
              [
                if (source.branch.isNotEmpty) '分支：${source.branch}',
                if (source.rootPath.isNotEmpty) '目录：${source.rootPath}',
              ].join(' · '),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton.tonalIcon(
                onPressed: busy ? null : () => _openCatalogSheet(source),
                icon: const Icon(Icons.menu_book_outlined, size: 16),
                label: const Text('预览书目'),
              ),
              OutlinedButton.icon(
                onPressed: busy ? null : () => _syncSingleSource(source),
                icon: busy
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.sync_rounded, size: 16),
                label: const Text('立即同步'),
              ),
              IconButton(
                tooltip: '编辑书源',
                icon: const Icon(Icons.edit_outlined, size: 19),
                onPressed: busy ? null : () => _openSourceEditor(existing: source),
              ),
              IconButton(
                tooltip: '删除书源',
                icon: const Icon(Icons.delete_outline_rounded, size: 19),
                onPressed: busy ? null : () => _confirmDeleteSource(source),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _syncAll() async {
    setState(() => _syncingAll = true);
    try {
      final result =
          await ref.read(bookSourceSyncServiceProvider).syncAllEnabledSources();
      if (!mounted) return;
      _invalidateIfChanged(result.hasLocalChanges);
      _showSnack(result.summary);
    } catch (e) {
      if (mounted) _showSnack('同步失败：$e');
    } finally {
      if (mounted) setState(() => _syncingAll = false);
    }
  }

  Future<void> _syncSingleSource(BookSourceConfig source) async {
    setState(() => _syncingSourceIds.add(source.id));
    try {
      final result =
          await ref.read(bookSourceSyncServiceProvider).syncSource(source);
      if (!mounted) return;
      _invalidateIfChanged(result.hasLocalChanges);
      _showSnack(result.summary);
    } catch (e) {
      if (mounted) _showSnack('同步失败：$e');
    } finally {
      if (mounted) setState(() => _syncingSourceIds.remove(source.id));
    }
  }

  void _invalidateIfChanged(bool changed) {
    if (!changed) return;
    ref.invalidate(booksProvider);
    ref.invalidate(allNotesProvider);
    ref.invalidate(notesForBookProvider);
    ref.invalidate(allReadingProgressProvider);
    ref.read(bookSourceNewChapterBadgesProvider.notifier).refresh();
  }

  Future<void> _confirmDeleteSource(BookSourceConfig source) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除书源'),
        content: Text('确定删除「${source.displayName}」？已导入书架的书籍不会被删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ref.read(bookSourceConfigsProvider.notifier).removeSource(source.id);
    if (mounted) _showSnack('已删除书源「${source.displayName}」');
  }

  Future<void> _openSourceEditor({BookSourceConfig? existing}) async {
    final result = await showDialog<BookSourceConfig>(
      context: context,
      builder: (_) => _BookSourceEditorDialog(
        existing: existing,
        onTest: (candidate) =>
            ref.read(bookSourceSyncServiceProvider).testSource(candidate),
      ),
    );
    if (result == null || !mounted) return;
    final notifier = ref.read(bookSourceConfigsProvider.notifier);
    if (existing == null) {
      await notifier.addSource(
        type: result.type,
        name: result.name,
        url: result.url,
        token: result.token,
        username: result.username,
        branch: result.branch,
        rootPath: result.rootPath,
        autoSync: result.autoSync,
        autoImportNew: result.autoImportNew,
      );
    } else {
      await notifier.updateSource(result);
    }
    if (mounted) _showSnack('书源已保存');
  }

  Future<void> _openCatalogSheet(BookSourceConfig source) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _BookSourceCatalogSheet(
        source: source,
        onBooksChanged: () => _invalidateIfChanged(true),
      ),
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }
}

class _BookSourceEditorDialog extends StatefulWidget {
  final BookSourceConfig? existing;
  final Future<List<RemoteBookItem>> Function(BookSourceConfig candidate)
      onTest;

  const _BookSourceEditorDialog({
    required this.existing,
    required this.onTest,
  });

  @override
  State<_BookSourceEditorDialog> createState() =>
      _BookSourceEditorDialogState();
}

class _BookSourceEditorDialogState extends State<_BookSourceEditorDialog> {
  late BookSourceType _type;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _tokenCtrl;
  late final TextEditingController _usernameCtrl;
  late final TextEditingController _branchCtrl;
  late final TextEditingController _rootPathCtrl;
  late bool _autoSync;
  late bool _autoImportNew;
  bool _testing = false;
  String? _testMessage;
  bool _testSucceeded = false;

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _type = existing?.type ?? BookSourceType.silverbullet;
    _nameCtrl = TextEditingController(text: existing?.name ?? '');
    _urlCtrl = TextEditingController(text: existing?.url ?? '');
    _tokenCtrl = TextEditingController(text: existing?.token ?? '');
    _usernameCtrl = TextEditingController(text: existing?.username ?? '');
    _branchCtrl = TextEditingController(text: existing?.branch ?? '');
    _rootPathCtrl = TextEditingController(text: existing?.rootPath ?? '');
    _autoSync = existing?.autoSync ?? true;
    _autoImportNew = existing?.autoImportNew ?? true;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    _usernameCtrl.dispose();
    _branchCtrl.dispose();
    _rootPathCtrl.dispose();
    super.dispose();
  }

  BookSourceConfig _buildCandidate() => BookSourceConfig(
        id: widget.existing?.id ?? 'draft',
        type: _type,
        name: _nameCtrl.text.trim(),
        url: _urlCtrl.text.trim(),
        token: _tokenCtrl.text.trim(),
        username: _usernameCtrl.text.trim(),
        branch: _branchCtrl.text.trim(),
        rootPath: _rootPathCtrl.text.trim(),
        enabled: widget.existing?.enabled ?? true,
        autoSync: _autoSync,
        autoImportNew: _autoImportNew,
      );

  @override
  Widget build(BuildContext context) {
    final urlLabel = switch (_type) {
      BookSourceType.silverbullet => '站点地址',
      BookSourceType.github => '仓库地址（owner/repo 或 URL）',
      BookSourceType.opds => 'OPDS 目录 URL',
      BookSourceType.rss => 'RSS / Atom 订阅 URL',
    };
    final urlHint = switch (_type) {
      BookSourceType.silverbullet => 'https://notes.example.com',
      BookSourceType.github => 'owner/my-novels',
      BookSourceType.opds => 'https://books.example.com/opds',
      BookSourceType.rss => 'https://blog.example.com/feed.xml',
    };
    final tokenLabel = switch (_type) {
      BookSourceType.silverbullet => '访问令牌（Bearer Token）',
      BookSourceType.github => 'Personal Access Token（私有库或防限流可选）',
      BookSourceType.opds => '密码或 Bearer Token（公开书库可留空）',
      BookSourceType.rss => '访问令牌（公开订阅可留空）',
    };

    return AlertDialog(
      title: Text(widget.existing == null ? '添加在线书源' : '编辑在线书源'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButtonFormField<BookSourceType>(
                initialValue: _type,
                decoration: const InputDecoration(labelText: '书源类型'),
                items: [
                  for (final item in BookSourceType.values)
                    DropdownMenuItem(
                      value: item,
                      child: Text(item.label),
                    ),
                ],
                onChanged: widget.existing != null
                    ? null
                    : (value) {
                        if (value == null) return;
                        setState(() {
                          _type = value;
                          _testMessage = null;
                        });
                      },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(
                  labelText: '书源名称（可选）',
                  hintText: '例如：我的小说站 / Calibre 书库',
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('source-editor-url'),
                controller: _urlCtrl,
                decoration: InputDecoration(
                  labelText: urlLabel,
                  hintText: urlHint,
                ),
              ),
              if (_type == BookSourceType.opds) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _usernameCtrl,
                  decoration: const InputDecoration(
                    labelText: '用户名（Basic 认证可选）',
                  ),
                ),
              ],
              const SizedBox(height: 10),
              TextField(
                key: const Key('source-editor-token'),
                controller: _tokenCtrl,
                obscureText: true,
                decoration: InputDecoration(labelText: tokenLabel),
              ),
              if (_type == BookSourceType.github) ...[
                const SizedBox(height: 10),
                TextField(
                  controller: _branchCtrl,
                  decoration: const InputDecoration(
                    labelText: '分支（留空自动读取默认分支）',
                    hintText: 'main',
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _rootPathCtrl,
                  decoration: const InputDecoration(
                    labelText: '子目录（可选）',
                    hintText: '例如：novels',
                  ),
                ),
              ],
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _autoSync,
                title: const Text('参与启动自动更新'),
                onChanged: (v) => setState(() => _autoSync = v ?? true),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _autoImportNew,
                title: const Text('同步时自动导入新书'),
                onChanged: (v) => setState(() => _autoImportNew = v ?? true),
              ),
              if (_testMessage != null) ...[
                const SizedBox(height: 6),
                Text(
                  _testMessage!,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: _testSucceeded
                            ? Theme.of(context).colorScheme.primary
                            : Theme.of(context).colorScheme.error,
                      ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _testing
              ? null
              : () async {
                  setState(() {
                    _testing = true;
                    _testMessage = null;
                  });
                  try {
                    final books = await widget.onTest(_buildCandidate());
                    if (!mounted) return;
                    setState(() {
                      _testSucceeded = true;
                      _testMessage = '连接成功，发现 ${books.length} 本可拉取书目';
                    });
                  } catch (e) {
                    if (!mounted) return;
                    setState(() {
                      _testSucceeded = false;
                      _testMessage = '连接失败：$e';
                    });
                  } finally {
                    if (mounted) setState(() => _testing = false);
                  }
                },
          child: Text(_testing ? '测试中...' : '测试连接'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(null),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const Key('source-editor-save'),
          onPressed: () {
            if (_urlCtrl.text.trim().isEmpty) {
              setState(() {
                _testSucceeded = false;
                _testMessage = '请先填写目标地址';
              });
              return;
            }
            Navigator.of(context).pop(_buildCandidate());
          },
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _SourceTypeChip extends StatelessWidget {
  final BookSourceType type;

  const _SourceTypeChip({required this.type});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = switch (type) {
      BookSourceType.silverbullet => 'SilverBullet',
      BookSourceType.github => 'GitHub',
      BookSourceType.opds => 'OPDS',
      BookSourceType.rss => 'RSS',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSecondaryContainer,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}

class _BookSourceCatalogSheet extends ConsumerStatefulWidget {
  final BookSourceConfig source;
  final VoidCallback onBooksChanged;

  const _BookSourceCatalogSheet({
    required this.source,
    required this.onBooksChanged,
  });

  @override
  ConsumerState<_BookSourceCatalogSheet> createState() =>
      _BookSourceCatalogSheetState();
}

class _BookSourceCatalogSheetState
    extends ConsumerState<_BookSourceCatalogSheet> {
  bool _loading = true;
  String? _error;
  List<BookSourceBookOverview> _items = const [];
  final Set<String> _busyKeys = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final list = await ref
          .read(bookSourceSyncServiceProvider)
          .loadOverviews(widget.source);
      if (!mounted) return;
      setState(() {
        _items = list;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  Future<void> _pullBook(RemoteBookItem remote) async {
    setState(() => _busyKeys.add(remote.sourceKey));
    try {
      final outcome = await ref
          .read(bookSourceSyncServiceProvider)
          .syncSingleBook(widget.source, remote);
      if (!mounted) return;
      if (outcome.created || outcome.updated) {
        widget.onBooksChanged();
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            outcome.created
                ? '已导入《${outcome.title}》'
                : outcome.updated
                    ? '已更新《${outcome.title}》'
                    : '《${outcome.title}》已是最新',
          ),
        ),
      );
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('拉取失败：$e')),
        );
      }
    } finally {
      if (mounted) setState(() => _busyKeys.remove(remote.sourceKey));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.82,
        ),
        child: GlassContainer.stable(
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
                    Expanded(
                      child: Text(
                        '${widget.source.displayName} · 远端书目',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '刷新书目',
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: _loading ? null : _load,
                    ),
                  ],
                ),
              ),
              const Divider(height: 1),
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(36),
                  child: CircularProgressIndicator(),
                )
              else if (_error != null)
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: EmptyState(
                    icon: Icons.error_outline,
                    title: '读取远端书目失败',
                    subtitle: _error,
                    action: FilledButton(
                      onPressed: _load,
                      child: const Text('重试'),
                    ),
                  ),
                )
              else if (_items.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(24),
                  child: EmptyState(
                    icon: Icons.library_books_outlined,
                    title: '远端暂无可识别书目',
                    subtitle: '请检查目录结构、权限或订阅内容',
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
                    itemCount: _items.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = _items[index];
                      final remote = item.remoteBook;
                      final busy = _busyKeys.contains(remote.sourceKey);
                      final subtitleParts = <String>[
                        if (remote.author.isNotEmpty) remote.author,
                        if (remote.kind == RemoteBookKind.structuredChapters)
                          '共 ${remote.chapterCount} 章'
                        else
                          (remote.fileFormat ?? 'epub').toUpperCase(),
                        switch (item.status) {
                          BookSourceBookStatus.notImported => '未导入',
                          BookSourceBookStatus.upToDate => '已最新',
                          BookSourceBookStatus.locallyDeleted => '本地已删',
                          BookSourceBookStatus.hasUpdates => [
                              if (item.addedChapters > 0)
                                '+${item.addedChapters} 新章',
                              if (item.modifiedChapters > 0)
                                '${item.modifiedChapters} 处更新',
                              if (item.removedChapters > 0)
                                '-${item.removedChapters} 章',
                            ].join(' / '),
                        },
                      ];
                      final actionLabel = switch (item.status) {
                        BookSourceBookStatus.notImported => '拉取',
                        BookSourceBookStatus.locallyDeleted => '重新拉取',
                        BookSourceBookStatus.hasUpdates => '更新',
                        BookSourceBookStatus.upToDate => '已最新',
                      };
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          remote.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyLarge?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        subtitle: Text(
                          subtitleParts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: FilledButton.tonal(
                          onPressed: busy ||
                                  item.status == BookSourceBookStatus.upToDate
                              ? null
                              : () => _pullBook(remote),
                          child: busy
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : Text(actionLabel),
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
          ),
        ),
      ),
    );
  }
}
