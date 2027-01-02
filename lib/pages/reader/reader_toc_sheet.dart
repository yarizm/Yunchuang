import 'dart:async';
import 'dart:developer' as developer;

import 'package:flutter/material.dart';

import '../../database/app_database.dart';
import '../../database/daos/note_dao.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/glass_container.dart';
import 'reader_controller.dart';
import 'reader_highlights.dart';

class ReaderTocSheet {
  static void show(
    BuildContext context, {
    required List<Chapter> chapters,
    required ReaderController controller,
    required dynamic noteDao,
    required ValueChanged<int> onChapterSelected,
    required void Function(int chapterIndex, double position)
        onBookmarkSelected,
    Future<void> Function(int noteId)? onBookmarkDeleted,
    Future<List<Note>> Function()? loadNotes,
    ValueChanged<Note>? onNoteSelected,
    Future<void> Function(Note note)? onNoteDeleted,
    Future<List<Chapter>?> Function()? onSyncRemoteBook,
    VoidCallback? onSyncNotesToSource,
  }) {
    final openStopwatch = Stopwatch()..start();
    final openTimeline = developer.TimelineTask()
      ..start(
        'reader_toc_open',
        arguments: {
          'book_id': controller.bookId,
          'chapter_count': chapters.length,
        },
      );

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.16),
      builder: (_) => _ReaderTocSheetBody(
        chapters: chapters,
        controller: controller,
        noteDao: noteDao,
        onChapterSelected: onChapterSelected,
        onBookmarkSelected: onBookmarkSelected,
        onBookmarkDeleted: onBookmarkDeleted,
        loadNotes: loadNotes,
        onNoteSelected: onNoteSelected,
        onNoteDeleted: onNoteDeleted,
        onSyncRemoteBook: onSyncRemoteBook,
        onSyncNotesToSource: onSyncNotesToSource,
      ),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      openTimeline
        ..instant(
          'reader_toc_first_frame',
          arguments: {'elapsed_ms': openStopwatch.elapsedMilliseconds},
        )
        ..finish();
      developer.log(
        'reader_toc_first_frame=${openStopwatch.elapsedMilliseconds}ms '
        'chapters=${chapters.length}',
        name: 'reader.performance',
      );
    });
  }
}

class _ReaderTocSheetBody extends StatefulWidget {
  final List<Chapter> chapters;
  final ReaderController controller;
  final dynamic noteDao;
  final ValueChanged<int> onChapterSelected;
  final void Function(int chapterIndex, double position) onBookmarkSelected;
  final Future<void> Function(int noteId)? onBookmarkDeleted;
  final Future<List<Note>> Function()? loadNotes;
  final ValueChanged<Note>? onNoteSelected;
  final Future<void> Function(Note note)? onNoteDeleted;
  final Future<List<Chapter>?> Function()? onSyncRemoteBook;
  final VoidCallback? onSyncNotesToSource;

  const _ReaderTocSheetBody({
    required this.chapters,
    required this.controller,
    required this.noteDao,
    required this.onChapterSelected,
    required this.onBookmarkSelected,
    this.onBookmarkDeleted,
    this.loadNotes,
    this.onNoteSelected,
    this.onNoteDeleted,
    this.onSyncRemoteBook,
    this.onSyncNotesToSource,
  });

  @override
  State<_ReaderTocSheetBody> createState() => _ReaderTocSheetBodyState();
}

class _ReaderTocSheetBodyState extends State<_ReaderTocSheetBody> {
  static const _tocItemExtent = 68.0;

  ScrollController? _tocScrollController;
  final TextEditingController _filterController = TextEditingController();
  late List<Chapter> _chapters;
  late Map<int, Chapter> _chaptersById;
  late Map<int, int> _chapterIndicesById;

  late int _previewChapterIndex;
  bool _reversed = false;
  bool _syncingRemote = false;
  String _filterQuery = '';
  List<int>? _filteredIndices;

  List<dynamic>? _bookmarks;
  bool _bookmarksLoading = true;
  String? _bookmarksError;

  List<Note>? _notes;
  bool _notesLoading = true;
  String? _notesError;

  @override
  void initState() {
    super.initState();
    _chapters = widget.chapters;
    _previewChapterIndex = widget.controller.currentChapterIndex;
    _rebuildChapterMaps();
    unawaited(_loadBookmarks());
    unawaited(_loadNotes());
  }

  void _rebuildChapterMaps() {
    _chaptersById = {
      for (final chapter in _chapters) chapter.id: chapter,
    };
    _chapterIndicesById = {
      for (var i = 0; i < _chapters.length; i++) _chapters[i].id: i,
    };
  }

  Future<void> _handleSyncRemoteBook() async {
    final handler = widget.onSyncRemoteBook;
    if (handler == null || _syncingRemote) return;
    setState(() => _syncingRemote = true);
    try {
      final updated = await handler();
      if (!mounted) return;
      if (updated != null) {
        setState(() {
          _chapters = updated;
          _rebuildChapterMaps();
          if (_chapters.isNotEmpty) {
            _previewChapterIndex = widget.controller.currentChapterIndex
                .clamp(0, _chapters.length - 1)
                .toInt();
          } else {
            _previewChapterIndex = 0;
          }
          if (_filterQuery.isNotEmpty) {
            _filteredIndices = [
              for (var i = 0; i < _chapters.length; i++)
                if (_chapters[i].title.toLowerCase().contains(_filterQuery)) i,
            ];
          }
        });
        unawaited(_loadBookmarks());
        unawaited(_loadNotes());
      }
    } finally {
      if (mounted) {
        setState(() => _syncingRemote = false);
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_tocScrollController == null) {
      final screenHeight = MediaQuery.sizeOf(context).height;
      final initialOffset =
          (widget.controller.currentChapterIndex * _tocItemExtent -
                  screenHeight * 0.12)
              .clamp(0.0, double.infinity);
      _tocScrollController = ScrollController(
        initialScrollOffset: initialOffset,
      );
    }
  }

  @override
  void dispose() {
    _tocScrollController?.dispose();
    _filterController.dispose();
    super.dispose();
  }

  Future<void> _loadBookmarks() async {
    try {
      final list = await widget.noteDao.bookmarksForBook(
        widget.controller.bookId,
      ) as List<dynamic>;
      if (!mounted) return;
      setState(() {
        _bookmarks = List<dynamic>.from(list);
        _bookmarksLoading = false;
        _bookmarksError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _bookmarks = const [];
        _bookmarksLoading = false;
        _bookmarksError = '$error';
      });
    }
  }

  Future<void> _loadNotes() async {
    try {
      List<Note> list;
      if (widget.loadNotes != null) {
        list = await widget.loadNotes!();
      } else if (widget.noteDao is NoteDao) {
        final all = await (widget.noteDao as NoteDao).getNotesForBook(
          widget.controller.bookId,
        );
        list = all.where((note) => note.type != 'bookmark').toList();
      } else {
        list = const [];
      }
      if (!mounted) return;
      setState(() {
        _notes = List<Note>.from(list);
        _notesLoading = false;
        _notesError = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _notes = const [];
        _notesLoading = false;
        _notesError = '$error';
      });
    }
  }

  void _updateFilter(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized == _filterQuery) return;
    List<int>? indices;
    if (normalized.isNotEmpty) {
      indices = <int>[];
      for (var i = 0; i < _chapters.length; i++) {
        if (_chapters[i].title.toLowerCase().contains(normalized)) {
          indices.add(i);
        }
      }
    }
    setState(() {
      _filterQuery = normalized;
      _filteredIndices = indices;
    });
    if (_tocScrollController?.hasClients ?? false) {
      _tocScrollController!.jumpTo(0);
    }
  }

  void _toggleReversed() {
    setState(() => _reversed = !_reversed);
    if (_tocScrollController?.hasClients ?? false) {
      if (_filteredIndices != null) {
        _tocScrollController!.jumpTo(0);
      } else {
        final visualIndex = _reversed
            ? _chapters.length - 1 - _previewChapterIndex
            : _previewChapterIndex;
        _scrollToVisualIndex(visualIndex);
      }
    }
  }

  void _scrollToVisualIndex(int visualIndex) {
    final controller = _tocScrollController;
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    final target =
        (visualIndex * _tocItemExtent - position.viewportDimension / 2)
            .clamp(0.0, position.maxScrollExtent)
            .toDouble();
    controller.jumpTo(target);
  }

  Future<void> _deleteBookmark(dynamic bookmark) async {
    final id = bookmark.id as int;
    try {
      if (widget.onBookmarkDeleted != null) {
        await widget.onBookmarkDeleted!(id);
      } else if (widget.noteDao is NoteDao) {
        await (widget.noteDao as NoteDao).deleteNote(id);
      }
      if (!mounted) return;
      setState(() {
        _bookmarks = _bookmarks?.where((item) => item.id != id).toList();
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除书签失败：$error')),
      );
    }
  }

  Future<void> _deleteNote(Note note) async {
    final hasCommentary = note.content?.trim().isNotEmpty ?? false;
    if (hasCommentary) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('删除笔记'),
          content: const Text('确定删除这条笔记吗？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(
                '删除',
                style: TextStyle(
                  color: Theme.of(dialogContext).colorScheme.error,
                ),
              ),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }

    try {
      if (widget.onNoteDeleted != null) {
        await widget.onNoteDeleted!(note);
      } else if (widget.noteDao is NoteDao) {
        await (widget.noteDao as NoteDao).deleteNote(note.id);
      }
      if (!mounted) return;
      setState(() {
        _notes = _notes?.where((item) => item.id != note.id).toList();
      });
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除失败：$error')),
      );
    }
  }

  int get _visibleChapterCount => _filteredIndices?.length ?? _chapters.length;

  int _chapterIndexAtVisual(int visualIndex) {
    final filtered = _filteredIndices;
    if (filtered != null) {
      return _reversed
          ? filtered[filtered.length - 1 - visualIndex]
          : filtered[visualIndex];
    }
    return _reversed ? _chapters.length - 1 - visualIndex : visualIndex;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final chapters = _chapters;
    final showProgressSlider = chapters.isNotEmpty && _filteredIndices == null;

    // 滑杆只放在「目录」页：放在 TabBarView 外面时切到「书签」也会显示，
    // 拖了只改标签，目录列表没挂载、跟不上。
    final progressBar = !showProgressSlider
        ? null
        : Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.24),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.swap_vert_rounded,
                          size: 16,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '全局定位',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Text(
                          '第 ${_previewChapterIndex + 1} / ${chapters.length} 章',
                          key: const Key('toc-global-progress-label'),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        trackHeight: 3,
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 14,
                        ),
                      ),
                      child: Slider(
                        key: const Key('toc-global-progress'),
                        min: 0,
                        max: chapters.length > 1
                            ? (chapters.length - 1).toDouble()
                            : 1,
                        value: chapters.length > 1
                            ? _previewChapterIndex.toDouble()
                            : 0,
                        onChanged: chapters.length <= 1
                            ? null
                            : (value) {
                                final index = value
                                    .round()
                                    .clamp(0, chapters.length - 1)
                                    .toInt();
                                if (index != _previewChapterIndex) {
                                  setState(() {
                                    _previewChapterIndex = index;
                                  });
                                }
                                final visualIndex = _reversed
                                    ? chapters.length - 1 - index
                                    : index;
                                _scrollToVisualIndex(visualIndex);
                              },
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );

    return DefaultTabController(
      length: 3,
      child: SafeArea(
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
                      padding: const EdgeInsets.fromLTRB(18, 10, 12, 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '目录',
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (widget.onSyncRemoteBook != null) ...[
                            IconButton(
                              key: const Key('toc-sync-remote-button'),
                              tooltip: '检查新章',
                              onPressed: _syncingRemote
                                  ? null
                                  : _handleSyncRemoteBook,
                              icon: _syncingRemote
                                  ? const SizedBox.square(
                                      dimension: 18,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Icon(Icons.cloud_sync_outlined),
                            ),
                            const SizedBox(width: 2),
                          ],
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: theme.colorScheme.primaryContainer,
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              '第 ${widget.controller.currentChapterIndex + 1} 章',
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                                color: theme.colorScheme.onPrimaryContainer,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: '关闭',
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: TabBar(
                          dividerColor: Colors.transparent,
                          indicatorSize: TabBarIndicatorSize.tab,
                          indicator: BoxDecoration(
                            borderRadius: BorderRadius.circular(14),
                            color: theme.colorScheme.primary
                                .withValues(alpha: 0.16),
                          ),
                          labelStyle: theme.textTheme.labelLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                          unselectedLabelColor:
                              theme.colorScheme.onSurfaceVariant,
                          tabs: const [
                            Tab(text: '目录'),
                            Tab(text: '书签'),
                            Tab(text: '笔记'),
                          ],
                        ),
                      ),
                    ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          _buildChaptersTab(theme, progressBar),
                          _buildBookmarksTab(theme),
                          _buildNotesTab(theme),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildChaptersTab(ThemeData theme, Widget? progressBar) {
    final visibleCount = _visibleChapterCount;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('toc-filter-input'),
                  controller: _filterController,
                  decoration: InputDecoration(
                    hintText: '筛选章节标题…',
                    isDense: true,
                    prefixIcon: const Icon(Icons.search_rounded, size: 18),
                    suffixIcon: _filterQuery.isEmpty
                        ? null
                        : IconButton(
                            tooltip: '清空筛选',
                            icon: const Icon(Icons.clear_rounded, size: 18),
                            onPressed: () {
                              _filterController.clear();
                              _updateFilter('');
                            },
                          ),
                    filled: true,
                    fillColor: theme.colorScheme.surfaceContainerHighest,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                  onChanged: _updateFilter,
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: _reversed ? '切换为正序' : '切换为倒序',
                child: OutlinedButton.icon(
                  key: const Key('toc-sort-toggle'),
                  onPressed: _chapters.length <= 1 ? null : _toggleReversed,
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 10,
                    ),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  icon: Icon(
                    _reversed ? Icons.north_rounded : Icons.south_rounded,
                    size: 16,
                  ),
                  label: Text(_reversed ? '倒序' : '正序'),
                ),
              ),
            ],
          ),
        ),
        if (progressBar != null) progressBar,
        Expanded(
          child: visibleCount == 0
              ? const Center(
                  child: SingleChildScrollView(
                    padding: EdgeInsets.all(16),
                    child: EmptyState(
                      icon: Icons.search_off_rounded,
                      title: '没有匹配的章节',
                      subtitle: '换一个关键词试试，或清空筛选查看完整目录',
                    ),
                  ),
                )
              : ListView.builder(
                  // 切到书签再切回来时列表会重建；按 key 从 PageStorage 取回滚动位置，
                  // 和滑杆标签对得上。
                  key: const PageStorageKey<String>('reader-toc-chapters'),
                  controller: _tocScrollController,
                  itemExtent: _tocItemExtent,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
                  itemCount: visibleCount,
                  itemBuilder: (ctx, visualIndex) {
                    final originalIndex = _chapterIndexAtVisual(visualIndex);
                    final chapter = _chapters[originalIndex];
                    final isCurrent =
                        originalIndex == widget.controller.currentChapterIndex;
                    return _buildTocTile(
                      theme,
                      chapter,
                      originalIndex,
                      isCurrent: isCurrent,
                      onTap: () {
                        Navigator.pop(ctx);
                        widget.onChapterSelected(originalIndex);
                      },
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildTocTile(
    ThemeData theme,
    Chapter chapter,
    int index, {
    required bool isCurrent,
    required VoidCallback onTap,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Ink(
            key: ValueKey('toc-chapter-$index'),
            padding: const EdgeInsets.symmetric(horizontal: 14),
            decoration: BoxDecoration(
              color: isCurrent
                  ? theme.colorScheme.primary.withValues(alpha: 0.12)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(12),
              border: isCurrent
                  ? Border.all(
                      color: theme.colorScheme.primary.withValues(alpha: 0.22),
                    )
                  : null,
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 34,
                  height: 34,
                  child: Center(
                    child: Text(
                      '${index + 1}',
                      style: theme.textTheme.labelMedium?.copyWith(
                        fontWeight:
                            isCurrent ? FontWeight.w700 : FontWeight.w500,
                        color: isCurrent
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Text(
                    chapter.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                      color: isCurrent
                          ? theme.colorScheme.primary
                          : theme.colorScheme.onSurface,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Icon(
                  isCurrent
                      ? Icons.play_circle_fill_rounded
                      : Icons.chevron_right_rounded,
                  size: 20,
                  color: isCurrent
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBookmarksTab(ThemeData theme) {
    if (_bookmarksLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_bookmarksError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: EmptyState(
            icon: Icons.error_outline,
            title: '加载书签失败',
            subtitle: _bookmarksError!,
          ),
        ),
      );
    }
    final bookmarks = _bookmarks ?? const [];
    if (bookmarks.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: GlassContainer.stable(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            borderRadius: 22,
            color: theme.colorScheme.surfaceContainerHigh,
            child: const EmptyState(
              icon: Icons.bookmark_add_outlined,
              title: '还没有书签',
              subtitle: '点击顶部书签按钮，把当前阅读位置保存下来',
            ),
          ),
        ),
      );
    }

    final canDelete =
        widget.onBookmarkDeleted != null || widget.noteDao is NoteDao;
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      itemCount: bookmarks.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (ctx, index) {
        final bm = bookmarks[index];
        final chapter =
            bm.chapterId == null ? null : _chaptersById[bm.chapterId];
        final positionLabel =
            '${((bm.positionStart ?? 0) / 100).toStringAsFixed(0)}%';
        final dateLabel = bm.createdAt.toIso8601String().substring(0, 10);
        return Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () {
              if (chapter == null) return;
              final idx = _chapterIndicesById[chapter.id] ?? -1;
              if (idx >= 0) {
                final position =
                    ((bm.positionStart ?? 0) / 10000).clamp(0.0, 1.0);
                Navigator.pop(context);
                widget.onBookmarkSelected(idx, position.toDouble());
              }
            },
            child: Ink(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.18),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    width: 38,
                    height: 38,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.bookmark_rounded,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          chapter?.title ?? '未知章节',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '$positionLabel · $dateLabel',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (canDelete)
                    IconButton(
                      key: ValueKey('toc-delete-bookmark-${bm.id}'),
                      tooltip: '删除书签',
                      icon: Icon(
                        Icons.delete_outline_rounded,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      onPressed: () => unawaited(_deleteBookmark(bm)),
                    )
                  else
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Icon(
                        Icons.chevron_right_rounded,
                        size: 20,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildNotesTab(ThemeData theme) {
    if (_notesLoading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_notesError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: EmptyState(
            icon: Icons.error_outline,
            title: '加载笔记失败',
            subtitle: _notesError!,
          ),
        ),
      );
    }
    final notes = _notes ?? const [];
    if (notes.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: GlassContainer.stable(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
            borderRadius: 22,
            color: theme.colorScheme.surfaceContainerHigh,
            child: const EmptyState(
              icon: Icons.edit_note_rounded,
              title: '本书还没有划线或笔记',
              subtitle: '长按选中正文后即可添加划线与批注',
            ),
          ),
        ),
      );
    }

    final canDelete = widget.onNoteDeleted != null || widget.noteDao is NoteDao;
    final list = ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      itemCount: notes.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (ctx, index) {
        final note = notes[index];
        final chapter =
            note.chapterId == null ? null : _chaptersById[note.chapterId!];
        final chapterIdx = note.chapterId == null
            ? null
            : _chapterIndicesById[note.chapterId!];
        final quote = note.selectedText?.trim() ?? '';
        final commentary = note.content?.trim() ?? '';
        final isHighlightOnly = note.type == 'highlight' && commentary.isEmpty;
        final highlightColor = HighlightColor.fromStorage(note.color);
        final dateLabel = note.createdAt.toIso8601String().substring(0, 10);

        return Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('toc-note-${note.id}'),
            borderRadius: BorderRadius.circular(18),
            onTap: widget.onNoteSelected == null
                ? null
                : () {
                    Navigator.pop(context);
                    widget.onNoteSelected!(note);
                  },
            child: Ink(
              padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(18),
                border: Border.all(
                  color:
                      theme.colorScheme.outlineVariant.withValues(alpha: 0.18),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: isHighlightOnly
                              ? highlightColor.swatch.withValues(alpha: 0.28)
                              : theme.colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          isHighlightOnly ? '划线' : '笔记',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            color: isHighlightOnly
                                ? theme.colorScheme.onSurface
                                : theme.colorScheme.onPrimaryContainer,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          chapter != null
                              ? '第 ${(chapterIdx ?? 0) + 1} 章 · ${chapter.title}'
                              : dateLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (canDelete)
                        IconButton(
                          key: ValueKey('toc-delete-note-${note.id}'),
                          tooltip: '删除',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          onPressed: () => unawaited(_deleteNote(note)),
                        ),
                    ],
                  ),
                  if (quote.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Container(
                      padding: const EdgeInsets.only(left: 10),
                      decoration: BoxDecoration(
                        border: Border(
                          left: BorderSide(
                            width: 3,
                            color: highlightColor.swatch,
                          ),
                        ),
                      ),
                      child: Text(
                        quote,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          height: 1.4,
                        ),
                      ),
                    ),
                  ],
                  if (commentary.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text(
                      commentary,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        height: 1.4,
                      ),
                    ),
                  ],
                  if (chapter != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      dateLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant
                            .withValues(alpha: 0.75),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
    final syncNotes = widget.onSyncNotesToSource;
    if (syncNotes == null) return list;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Text(
                '共 ${notes.length} 条划线与批注',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const Spacer(),
              FilledButton.tonalIcon(
                key: const Key('toc-sync-notes-button'),
                onPressed: () {
                  Navigator.pop(context);
                  syncNotes();
                },
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                ),
                icon: const Icon(Icons.cloud_upload_outlined, size: 16),
                label: const Text('同步到书源'),
              ),
            ],
          ),
        ),
        Expanded(child: list),
      ],
    );
  }
}
