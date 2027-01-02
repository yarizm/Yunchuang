import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../database/app_database.dart';
import '../../models/book_source.dart';
import '../../providers/book_source_provider.dart';
import '../../providers/note_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../services/note_writeback_service.dart';
import '../../theme/glass_page_route.dart';
import '../settings/book_sources_page.dart';

/// 弹出「回写本书笔记到 SilverBullet / GitHub」对话框。
Future<void> showNoteWritebackDialog(
  BuildContext context,
  WidgetRef ref, {
  required Book book,
  required List<Note> notes,
}) async {
  List<BookSourceConfig> allSources;
  BookSourceConfig? boundSource;
  try {
    final store = ref.read(bookSourceStoreProvider);
    allSources = store.loadConfigs();
    boundSource = store.findConfigForBookId(book.id);
  } on UnimplementedError {
    allSources = const [];
    boundSource = null;
  }

  final writableSources = allSources
      .where(NoteWritebackService.supportsWriteback)
      .toList(growable: false);

  if (writableSources.isEmpty) {
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('同步笔记到书源'),
        content: const Text(
          '暂未配置支持写入的书源。\n\n'
          '请先在「设置 → 在线书源」中添加 SilverBullet 站点，'
          '或配置带写入权限（PAT）的 GitHub 仓库书源。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('关闭'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(dialogContext);
              Navigator.of(context, rootNavigator: true).push(
                GlassPageRoute(builder: (_) => const BookSourcesPage()),
              );
            },
            child: const Text('前往配置'),
          ),
        ],
      ),
    );
    return;
  }

  String initialDir = NoteWritebackService.defaultDirectory;
  try {
    initialDir = NoteWritebackService.loadPreferredDirectory(
      ref.read(sharedPreferencesProvider),
    );
  } on UnimplementedError {
    initialDir = NoteWritebackService.defaultDirectory;
  }

  final initialSource = (boundSource != null &&
          NoteWritebackService.supportsWriteback(boundSource))
      ? boundSource
      : writableSources.first;

  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _NoteWritebackDialog(
      book: book,
      notes: notes,
      writableSources: writableSources,
      initialSource: initialSource,
      initialPath: NoteWritebackService.defaultRemotePathForBook(
        book,
        directory: initialDir,
      ),
    ),
  );
}

class _NoteWritebackDialog extends ConsumerStatefulWidget {
  final Book book;
  final List<Note> notes;
  final List<BookSourceConfig> writableSources;
  final BookSourceConfig initialSource;
  final String initialPath;

  const _NoteWritebackDialog({
    required this.book,
    required this.notes,
    required this.writableSources,
    required this.initialSource,
    required this.initialPath,
  });

  @override
  ConsumerState<_NoteWritebackDialog> createState() =>
      _NoteWritebackDialogState();
}

class _NoteWritebackDialogState extends ConsumerState<_NoteWritebackDialog> {
  late BookSourceConfig _selectedSource;
  late final TextEditingController _pathCtrl;
  bool _includeBookmarks = false;
  bool _submitting = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _selectedSource = widget.initialSource;
    _pathCtrl = TextEditingController(text: widget.initialPath);
    final nonBookmarkCount =
        widget.notes.where((n) => n.type != 'bookmark').length;
    if (nonBookmarkCount == 0 && widget.notes.isNotEmpty) {
      _includeBookmarks = true;
    }
  }

  @override
  void dispose() {
    _pathCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final noteService = ref.read(noteServiceProvider);
      final writeback = ref.read(noteWritebackServiceProvider);
      final rows = await noteService.buildExportRows(widget.notes);
      final remotePath = _pathCtrl.text.trim();
      final result = await writeback.syncBookNotes(
        source: _selectedSource,
        book: widget.book,
        rows: rows,
        remotePath: remotePath,
        includeBookmarks: _includeBookmarks,
      );
      // 仅记录用户填写的相对目录（不带 GitHub 仓库的 rootPath 前缀），避免跨书源二次拼接。
      final normalizedInput = remotePath
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^/+'), '');
      final slashIndex = normalizedInput.lastIndexOf('/');
      if (slashIndex > 0) {
        try {
          await NoteWritebackService.savePreferredDirectory(
            ref.read(sharedPreferencesProvider),
            normalizedInput.substring(0, slashIndex),
          );
        } on UnimplementedError {
          // 忽略测试环境未注入偏好。
        }
      }
      if (!mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      Navigator.pop(context);
      messenger.showSnackBar(SnackBar(content: Text(result.summary)));
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final nonBookmarkCount =
        widget.notes.where((n) => n.type != 'bookmark').length;
    final bookmarkCount = widget.notes.length - nonBookmarkCount;
    final effectiveCount =
        _includeBookmarks ? widget.notes.length : nonBookmarkCount;

    return PopScope<void>(
      canPop: !_submitting,
      child: AlertDialog(
        title: Text('同步《${widget.book.title}》笔记'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButtonFormField<String>(
                key: const Key('writeback-source-dropdown'),
                initialValue: _selectedSource.id,
                decoration: const InputDecoration(
                  labelText: '目标书源',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final source in widget.writableSources)
                    DropdownMenuItem(
                      value: source.id,
                      child: Text(
                        '${source.displayName}（${source.type.label}）',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: _submitting
                    ? null
                    : (id) {
                        if (id == null) return;
                        final found = widget.writableSources
                            .where((s) => s.id == id)
                            .firstOrNull;
                        if (found != null) {
                          setState(() => _selectedSource = found);
                        }
                      },
              ),
              const SizedBox(height: 12),
              TextField(
                key: const Key('writeback-path-input'),
                controller: _pathCtrl,
                enabled: !_submitting,
                decoration: const InputDecoration(
                  labelText: '远端 Markdown 路径',
                  hintText: 'ReadingNotes/书名.md',
                  border: OutlineInputBorder(),
                ),
              ),
              if (bookmarkCount > 0) ...[
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('同时包含书签'),
                  subtitle: Text('当前另有 $bookmarkCount 条书签'),
                  value: _includeBookmarks,
                  onChanged: _submitting
                      ? null
                      : (v) => setState(() => _includeBookmarks = v),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                effectiveCount == 0
                    ? '当前没有可导出的划线或批注，请开启「同时包含书签」或先添加笔记。'
                    : '将导出 $effectiveCount 条记录为结构化 Markdown 并覆盖写入远端目标文件。',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 10),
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
            onPressed: _submitting ? null : () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton.icon(
            key: const Key('writeback-submit-button'),
            onPressed: (_submitting || effectiveCount == 0) ? null : _submit,
            icon: _submitting
                ? const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.cloud_upload_outlined, size: 18),
            label: Text(_submitting ? '正在同步…' : '立即同步'),
          ),
        ],
      ),
    );
  }
}
