import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/book_provider.dart';
import '../../providers/database_provider.dart';
import '../../providers/note_provider.dart';
import '../../providers/silverbullet_provider.dart';
import '../../services/silverbullet_service.dart';
import '../../services/silverbullet_sync_service.dart';
import '../../widgets/glass_container.dart';

String _two(int n) => n.toString().padLeft(2, '0');

String _formatTime(DateTime? at) {
  if (at == null) return '尚未同步';
  final local = at.toLocal();
  return '${local.year}-${_two(local.month)}-${_two(local.day)} '
      '${_two(local.hour)}:${_two(local.minute)}';
}

/// 在线书源（SilverBullet 小说站点）配置与同步页。
///
/// 用户填写目标站点地址与访问令牌后即可测试连接、预览站点书目、一键拉取或按书
/// 增量更新章节，并可开启启动时自动更新。
class SilverBulletSourcePage extends ConsumerStatefulWidget {
  const SilverBulletSourcePage({super.key});

  @override
  ConsumerState<SilverBulletSourcePage> createState() =>
      _SilverBulletSourcePageState();
}

class _SilverBulletSourcePageState
    extends ConsumerState<SilverBulletSourcePage> {
  late final TextEditingController _urlController;
  late final TextEditingController _tokenController;

  bool _busy = false;
  bool _obscureToken = true;
  String? _status;
  SilverBulletSyncProgress? _progress;
  List<SilverBulletBookOverview>? _overviews;

  @override
  void initState() {
    super.initState();
    final config = ref.read(silverBulletConfigProvider);
    _urlController = TextEditingController(text: config.baseUrl);
    _tokenController = TextEditingController(text: config.token);
  }

  @override
  void dispose() {
    _urlController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  SilverBulletConfig get _formConfig => SilverBulletConfig(
        baseUrl: _urlController.text,
        token: _tokenController.text,
      );

  void _report(String message) {
    if (!mounted) return;
    setState(() => _status = message);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<SilverBulletConfig> _persistForm() async {
    final config = _formConfig;
    await ref.read(silverBulletConfigProvider.notifier).save(config);
    return config;
  }

  void _invalidateLibrary() {
    ref.invalidate(booksProvider);
    ref.invalidate(allNotesProvider);
    ref.invalidate(notesForBookProvider);
    ref.invalidate(allReadingProgressProvider);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
      _progress = null;
    });
    try {
      await action();
    } on SilverBulletException catch (error) {
      _report(error.message);
    } catch (error) {
      _report('操作失败：$error');
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
  }

  Future<void> _testAndInspect() => _run(() async {
        final config = await _persistForm();
        final list = await ref
            .read(silverBulletSyncServiceProvider)
            .inspectRemoteBooks(config);
        if (!mounted) return;
        setState(() => _overviews = list);
        _report(
          list.isEmpty
              ? '连接成功，但站点上暂未找到包含 Markdown 章节的书籍目录'
              : '连接成功，发现 ${list.length} 本书',
        );
      });

  Future<void> _syncAll() => _run(() async {
        final config = await _persistForm();
        final syncService = ref.read(silverBulletSyncServiceProvider);
        final result = await syncService.syncAll(
          config,
          autoMode: false,
          onProgress: (progress) {
            if (!mounted) return;
            setState(() => _progress = progress);
          },
        );
        if (result.hasLocalChanges) {
          _invalidateLibrary();
        }
        final refreshed = await syncService.inspectRemoteBooks(config);
        if (!mounted) return;
        setState(() => _overviews = refreshed);
        _report(result.summary);
      });

  Future<void> _syncSingleBook(SilverBulletRemoteBook book) => _run(() async {
        final config = await _persistForm();
        final syncService = ref.read(silverBulletSyncServiceProvider);
        final report = await syncService.syncBook(
          config,
          book,
          allowReimportDeleted: true,
          onChapterProgress: (done, total) {
            if (!mounted) return;
            setState(
              () => _progress = SilverBulletSyncProgress(
                completedBooks: 0,
                totalBooks: 1,
                currentBookTitle: book.title,
                completedChapters: done,
                totalChapters: total,
              ),
            );
          },
        );
        if (report.outcome == SilverBulletBookSyncOutcome.imported ||
            report.outcome == SilverBulletBookSyncOutcome.updated) {
          _invalidateLibrary();
        }
        final refreshed = await syncService.inspectRemoteBooks(config);
        if (!mounted) return;
        setState(() => _overviews = refreshed);
        switch (report.outcome) {
          case SilverBulletBookSyncOutcome.imported:
            _report('已导入《${book.title}》（共 ${report.totalChapters} 章）');
            break;
          case SilverBulletBookSyncOutcome.updated:
            _report(
              '已更新《${book.title}》（拉取 ${report.downloadedChapters} 章，共 ${report.totalChapters} 章）',
            );
            break;
          case SilverBulletBookSyncOutcome.unchanged:
            _report('《${book.title}》已是最新');
            break;
          case SilverBulletBookSyncOutcome.skippedDeleted:
            _report('已跳过《${book.title}》');
            break;
        }
      });

  Widget _buildAutoSyncControls() {
    final autoService = ref.watch(autoSilverBulletSyncServiceProvider);
    final autoEnabled = autoService.enabled;
    final autoImportNew = autoService.autoImportNewEnabled;
    final lastSync = autoService.lastSyncAt;
    final lastSummary = autoService.lastSyncSummary;

    final subtitleText = !autoEnabled
        ? '关闭。开启后会在应用启动时静默检查并拉取新增或修改的章节'
        : lastSync == null
            ? '已开启；尚未自动同步过'
            : '已开启；上次 ${_formatTime(lastSync)}'
                '${lastSummary == null || lastSummary.isEmpty ? '' : '（$lastSummary）'}';

    return GlassContainer.stable(
      padding: EdgeInsets.zero,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            SwitchListTile(
              key: const Key('silverbullet-auto-sync'),
              secondary: const Icon(Icons.sync_outlined),
              title: const Text('启动时自动更新'),
              subtitle: Text(subtitleText),
              value: autoEnabled,
              onChanged: _busy
                  ? null
                  : (value) async {
                      await autoService.setEnabled(value);
                      if (!mounted) return;
                      setState(() {});
                    },
            ),
            const Divider(height: 1),
            SwitchListTile(
              key: const Key('silverbullet-auto-import-new'),
              secondary: const Icon(Icons.library_add_outlined),
              title: const Text('自动拉取站点新书'),
              subtitle: const Text(
                '站点新增小说目录时自动加入书架；在书架中手动删除过的书不会自动拉回',
              ),
              value: autoImportNew,
              onChanged: _busy || !autoEnabled
                  ? null
                  : (value) async {
                      await autoService.setAutoImportNewEnabled(value);
                      if (!mounted) return;
                      setState(() {});
                    },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOverviewCard(
    ThemeData theme,
    List<SilverBulletBookOverview> overviews,
  ) {
    return GlassContainer.stable(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('站点书目（${overviews.length}）', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          if (overviews.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text('未发现包含 Markdown 章节的小说目录'),
            )
          else
            Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  for (final item in overviews)
                    ListTile(
                      key: Key(
                        'silverbullet-book-${item.remoteBook.folderName}',
                      ),
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        item.remoteBook.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${item.remoteBook.chapters.length} 章 · ${item.statusLabel}',
                      ),
                      trailing: _buildBookTrailing(theme, item),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBookTrailing(
    ThemeData theme,
    SilverBulletBookOverview item,
  ) {
    final actionKey = Key(
      'silverbullet-sync-book-${item.remoteBook.folderName}',
    );
    switch (item.status) {
      case SilverBulletBookStatus.upToDate:
        return Icon(
          Icons.check_circle_outline,
          color: theme.colorScheme.primary,
        );
      case SilverBulletBookStatus.notImported:
        return FilledButton.tonal(
          key: actionKey,
          onPressed: _busy ? null : () => _syncSingleBook(item.remoteBook),
          child: const Text('拉取'),
        );
      case SilverBulletBookStatus.hasUpdates:
        return FilledButton.tonal(
          key: actionKey,
          onPressed: _busy ? null : () => _syncSingleBook(item.remoteBook),
          child: const Text('更新'),
        );
      case SilverBulletBookStatus.locallyDeleted:
        return OutlinedButton(
          key: actionKey,
          onPressed: _busy ? null : () => _syncSingleBook(item.remoteBook),
          child: const Text('重新拉取'),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final overviews = _overviews;
    final progress = _progress;

    return Scaffold(
      appBar: AppBar(
        title: const Text('在线书源'),
        leading: Padding(
          padding: const EdgeInsets.all(8.0),
          child: IconButton.filled(
            icon: const Icon(Icons.arrow_back, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('SilverBullet 站点', style: theme.textTheme.titleSmall),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('silverbullet-url'),
                  controller: _urlController,
                  enabled: !_busy,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: '目标站点地址',
                    hintText: 'https://notes.example.com',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  key: const Key('silverbullet-token'),
                  controller: _tokenController,
                  enabled: !_busy,
                  obscureText: _obscureToken,
                  decoration: InputDecoration(
                    labelText: '访问令牌',
                    hintText: '输入站点 Bearer Token',
                    suffixIcon: IconButton(
                      icon: Icon(
                        _obscureToken ? Icons.visibility_off : Icons.visibility,
                      ),
                      onPressed: () =>
                          setState(() => _obscureToken = !_obscureToken),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FilledButton.tonal(
                      key: const Key('silverbullet-test'),
                      onPressed: _busy ? null : _testAndInspect,
                      child: const Text('测试并查看书目'),
                    ),
                    FilledButton.icon(
                      key: const Key('silverbullet-sync-all'),
                      onPressed: _busy ? null : _syncAll,
                      icon: const Icon(Icons.cloud_download_outlined, size: 18),
                      label: const Text('立即同步'),
                    ),
                    if (_busy && progress == null)
                      const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                  ],
                ),
                if (progress != null) ...[
                  const SizedBox(height: 14),
                  LinearProgressIndicator(
                    value: progress.totalChapters > 0
                        ? progress.completedChapters / progress.totalChapters
                        : null,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '正在同步《${progress.currentBookTitle}》'
                    '（${progress.completedChapters}/${progress.totalChapters} 章）',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (_status != null) ...[
                  const SizedBox(height: 12),
                  Text(_status!, style: theme.textTheme.bodySmall),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          _buildAutoSyncControls(),
          if (overviews != null) ...[
            const SizedBox(height: 16),
            _buildOverviewCard(theme, overviews),
          ],
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              '约定：站点根目录下每个包含 Markdown 文件的非系统文件夹视为一本书，'
              '同步时按章节修改时间与体积增量拉取，仅下载新增或改动的章节，并自动保留阅读进度与笔记。'
              '访问令牌仅保存在本机，不会随备份包导出。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
