import 'dart:async';

import 'package:flutter/material.dart';

import '../../database/app_database.dart';
import '../../models/reader_locator.dart';
import '../../services/search_service.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/glass_container.dart';

typedef InBookSearchHandler = Future<List<SearchResult>> Function(
  String query, {
  int? maxSortOrder,
});

/// 阅读器内本书全文检索面板：支持「仅搜已读（防剧透）」与「全书搜索」切换，
/// 命中后高亮关键词并跳转定位。
class ReaderSearchSheet extends StatefulWidget {
  final int bookId;
  final String bookFormat;
  final List<Chapter> chapters;
  final int currentChapterIndex;
  final bool initialReadOnly;
  final InBookSearchHandler onSearch;

  const ReaderSearchSheet({
    super.key,
    required this.bookId,
    required this.bookFormat,
    required this.chapters,
    required this.currentChapterIndex,
    required this.initialReadOnly,
    required this.onSearch,
  });

  static Future<ReaderLocator?> show(
    BuildContext context, {
    required int bookId,
    required String bookFormat,
    required List<Chapter> chapters,
    required int currentChapterIndex,
    required bool initialReadOnly,
    required InBookSearchHandler onSearch,
  }) {
    return showModalBottomSheet<ReaderLocator>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.16),
      builder: (_) => ReaderSearchSheet(
        bookId: bookId,
        bookFormat: bookFormat,
        chapters: chapters,
        currentChapterIndex: currentChapterIndex,
        initialReadOnly: initialReadOnly,
        onSearch: onSearch,
      ),
    );
  }

  /// 清理 SQL 摘要里的标记与 EPUB 残留 HTML 标签，便于预览显示。
  static String cleanSnippet(String raw, {required bool stripHtml}) {
    var text = raw.replaceAll('»', '').replaceAll('«', '');
    if (stripHtml) {
      text = text
          .replaceAll(RegExp(r'<[^>]*>'), ' ')
          .replaceFirst(RegExp(r'^[^<>]*>'), ' ')
          .replaceFirst(RegExp(r'<[^<>]*$'), ' ')
          .replaceAll('&nbsp;', ' ')
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>')
          .replaceAll('&amp;', '&')
          .replaceAll('&quot;', '"');
    }
    return text.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  @override
  State<ReaderSearchSheet> createState() => _ReaderSearchSheetState();
}

class _ReaderSearchSheetState extends State<ReaderSearchSheet> {
  final _controller = TextEditingController();
  late bool _readOnly;
  late final Map<int, int> _chapterIndexById;
  Timer? _debounce;
  int _requestId = 0;
  bool _loading = false;
  String? _error;
  String _submittedQuery = '';
  List<SearchResult> _results = const [];

  @override
  void initState() {
    super.initState();
    _readOnly = widget.initialReadOnly;
    _chapterIndexById = {
      for (var i = 0; i < widget.chapters.length; i++) widget.chapters[i].id: i,
    };
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  int? get _currentChapterSortOrder {
    if (widget.chapters.isEmpty) return null;
    final clamped =
        widget.currentChapterIndex.clamp(0, widget.chapters.length - 1);
    return widget.chapters[clamped].sortOrder;
  }

  void _onQueryChanged(String value) {
    _debounce?.cancel();
    if (value.trim().isEmpty) {
      _requestId++;
      setState(() {
        _submittedQuery = '';
        _results = const [];
        _error = null;
        _loading = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 250), () {
      unawaited(_runSearch(value));
    });
  }

  void _setReadOnly(bool readOnly) {
    if (_readOnly == readOnly) return;
    setState(() => _readOnly = readOnly);
    final query = _controller.text.trim();
    if (query.isNotEmpty) {
      _debounce?.cancel();
      unawaited(_runSearch(query));
    }
  }

  Future<void> _runSearch(String rawQuery) async {
    final query = rawQuery.trim();
    final requestId = ++_requestId;
    if (query.isEmpty) {
      setState(() {
        _submittedQuery = '';
        _results = const [];
        _error = null;
        _loading = false;
      });
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
      _submittedQuery = query;
    });
    try {
      final hits = await widget.onSearch(
        query,
        maxSortOrder: _readOnly ? _currentChapterSortOrder : null,
      );
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _results = hits;
        _loading = false;
      });
    } catch (error) {
      if (!mounted || requestId != _requestId) return;
      setState(() {
        _results = const [];
        _error = error.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final mediaQuery = MediaQuery.of(context);
    final sheetHeight = mediaQuery.size.height * 0.78;
    final currentChapterNum = widget.chapters.isEmpty
        ? 0
        : widget.currentChapterIndex.clamp(0, widget.chapters.length - 1) + 1;

    return AnimatedPadding(
      duration: const Duration(milliseconds: 160),
      padding: EdgeInsets.only(bottom: mediaQuery.viewInsets.bottom),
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
                height: sheetHeight,
                child: Column(
                  children: [
                    const SizedBox(height: 10),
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
                      padding: const EdgeInsets.fromLTRB(18, 14, 12, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              '书内搜索',
                              style: theme.textTheme.titleLarge?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: '关闭',
                            onPressed: () => Navigator.pop(context),
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: TextField(
                        key: const Key('reader-search-input'),
                        controller: _controller,
                        autofocus: true,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: '搜索本书正文关键词…',
                          prefixIcon: const Icon(Icons.search_rounded),
                          suffixIcon: _controller.text.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: '清空',
                                  icon: const Icon(Icons.clear_rounded),
                                  onPressed: () {
                                    _controller.clear();
                                    _onQueryChanged('');
                                  },
                                ),
                          filled: true,
                          fillColor: theme.colorScheme.surfaceContainerHighest,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(16),
                            borderSide: BorderSide.none,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 12,
                          ),
                        ),
                        onChanged: (value) {
                          setState(() {});
                          _onQueryChanged(value);
                        },
                        onSubmitted: (value) {
                          _debounce?.cancel();
                          unawaited(_runSearch(value));
                        },
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                      child: Row(
                        children: [
                          ChoiceChip(
                            key: const Key('reader-search-scope-read'),
                            label: Text('仅已读（至第 $currentChapterNum 章）'),
                            selected: _readOnly,
                            onSelected: (selected) {
                              if (selected) _setReadOnly(true);
                            },
                          ),
                          const SizedBox(width: 8),
                          ChoiceChip(
                            key: const Key('reader-search-scope-all'),
                            label: const Text('全书搜索'),
                            selected: !_readOnly,
                            onSelected: (selected) {
                              if (selected) _setReadOnly(false);
                            },
                          ),
                          const Spacer(),
                          if (!_loading &&
                              _submittedQuery.isNotEmpty &&
                              _results.isNotEmpty)
                            Text(
                              '${_results.length} 章命中',
                              style: theme.textTheme.labelMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    Expanded(child: _buildBody(theme)),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: EmptyState(
            icon: Icons.error_outline,
            title: '搜索失败',
            subtitle: _error!,
          ),
        ),
      );
    }
    if (_submittedQuery.isEmpty) {
      final hint = widget.bookFormat == 'pdf'
          ? '输入关键词查找本书内容（PDF 仅检索已打开并提取过文本的页面）'
          : '输入人物、地名或句子片段，点击结果直接跳转原文';
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: EmptyState(
            icon: Icons.manage_search_rounded,
            title: '搜索本书正文',
            subtitle: hint,
          ),
        ),
      );
    }
    if (_results.isEmpty) {
      final subtitle = _readOnly
          ? '已读章节中未找到「$_submittedQuery」，可切换为全书搜索'
          : widget.bookFormat == 'pdf'
              ? '未找到「$_submittedQuery」（PDF 仅检索已提取文本的页面）'
              : '本书正文中未找到「$_submittedQuery」';
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: EmptyState(
            icon: Icons.search_off_rounded,
            title: '没有找到匹配内容',
            subtitle: subtitle,
            action: _readOnly
                ? FilledButton.tonal(
                    key: const Key('reader-search-switch-full'),
                    onPressed: () => _setReadOnly(false),
                    child: const Text('改为全书搜索'),
                  )
                : null,
          ),
        ),
      );
    }

    final stripHtml = widget.bookFormat == 'epub';
    final terms = SearchPlan.forQuery(_submittedQuery).terms;

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
      itemCount: _results.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = _results[index];
        final chapterIndex =
            item.chapterId == null ? null : _chapterIndexById[item.chapterId!];
        final snippet = item.highlight == null
            ? ''
            : ReaderSearchSheet.cleanSnippet(
                item.highlight!,
                stripHtml: stripHtml,
              );
        return Material(
          color: Colors.transparent,
          child: InkWell(
            key: ValueKey('reader-search-hit-$index'),
            borderRadius: BorderRadius.circular(16),
            onTap: () {
              final locator = item.locator ??
                  ReaderLocator(
                    bookId: widget.bookId,
                    chapterId: item.chapterId,
                    query: _submittedQuery,
                  );
              Navigator.of(context).pop(locator);
            },
            child: Ink(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(16),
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
                      if (chapterIndex != null)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          margin: const EdgeInsets.only(right: 8),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primaryContainer,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '第 ${chapterIndex + 1} 章',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: theme.colorScheme.onPrimaryContainer,
                            ),
                          ),
                        ),
                      Expanded(
                        child: Text(
                          item.chapterTitle ?? item.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        size: 18,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                  if (snippet.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Text.rich(
                      _highlightSnippet(snippet, terms, theme),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  TextSpan _highlightSnippet(
    String snippet,
    List<String> terms,
    ThemeData theme,
  ) {
    final baseStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.45,
    );
    if (terms.isEmpty) return TextSpan(text: snippet, style: baseStyle);

    final escaped = terms
        .where((term) => term.isNotEmpty)
        .map(RegExp.escape)
        .toList(growable: false);
    if (escaped.isEmpty) return TextSpan(text: snippet, style: baseStyle);

    final pattern = RegExp(escaped.join('|'), caseSensitive: false);
    final spans = <TextSpan>[];
    var cursor = 0;
    for (final match in pattern.allMatches(snippet)) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: snippet.substring(cursor, match.start)));
      }
      spans.add(
        TextSpan(
          text: snippet.substring(match.start, match.end),
          style: TextStyle(
            color: theme.colorScheme.onPrimaryContainer,
            backgroundColor:
                theme.colorScheme.primaryContainer.withValues(alpha: 0.78),
            fontWeight: FontWeight.w700,
          ),
        ),
      );
      cursor = match.end;
    }
    if (cursor < snippet.length) {
      spans.add(TextSpan(text: snippet.substring(cursor)));
    }
    return TextSpan(style: baseStyle, children: spans);
  }
}
