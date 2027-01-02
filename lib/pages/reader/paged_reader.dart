import '../../models/reading_defaults.dart';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../../models/html_text_document.dart';
import '../../models/tts_highlight.dart';
import '../../utils/html_to_textspan.dart';
import '../../widgets/reader_context_menu.dart';
import '../../utils/font_utils.dart';
import '../../typography/chinese_typography.dart';
import '../../typography/typesetter.dart';
import 'format_reader.dart';
import 'paragraph_layout.dart';
import 'reader_highlights.dart';

class PagedReader extends FormatReader {
  final String content;
  final double fontSize;
  final double lineHeight;
  final double margin;
  final String? fontFamily;
  final double paragraphSpacing;
  final double letterSpacing;
  final double wordSpacing;
  final bool boldText;
  final TextAlign textAlign;
  final int paragraphIndent;
  final double topContentPadding;
  final bool chinesePunctuationOptimization;
  final String twoColumnMode;
  final String? chapterTitle;
  final ValueChanged<String>? onAiAction;
  final ValueChanged<String>? onTranslateAction;
  final void Function(String text, int start, int end)? onTtsAction;
  final void Function(String text, int start, int end)? onReadPassageAction;
  final void Function(String text, int start, int end)? onVocabularyAction;
  final void Function(String text, int start, int end)? onHighlightAction;
  final void Function(String text, int start, int end)? onNoteAction;
  final double initialPosition;
  final ValueChanged<double>? onPositionChanged;
  final ValueChanged<int>? onPageChanged;

  /// 分页完成，参数是每页第一个字在正文里的位置。
  final ValueChanged<List<int>>? onPaginated;
  final VoidCallback? onAdvanceBeyondLast;
  final VoidCallback? onRetreatBeforeFirst;
  final String pageTurnEffect;
  final int? locatorHighlightStart;
  final int? locatorHighlightEnd;

  /// 听书正在读的位置。不在当前页时自动翻过去。
  final TtsHighlight? ttsHighlight;
  final List<ReaderAnnotation> annotations;
  final ValueChanged<int>? onAnnotationTap;

  /// EPUB 章节原始 HTML。提供后保留加粗、斜体、标题字号与可点击脚注/插图，且字符偏移与 [content] 完全对齐。
  final String? htmlContent;
  final ValueChanged<HtmlTextLink>? onLinkTap;
  final ValueChanged<String>? onImageTap;
  final PagedReaderController? controller;

  const PagedReader({
    super.key,
    required this.content,
    this.chapterTitle,
    this.fontSize = ReadingDefaults.fontSize,
    this.lineHeight = ReadingDefaults.lineHeight,
    this.margin = ReadingDefaults.margin,
    this.fontFamily,
    this.paragraphSpacing = ReadingDefaults.paragraphSpacing,
    this.letterSpacing = ReadingDefaults.letterSpacing,
    this.wordSpacing = ReadingDefaults.wordSpacing,
    this.boldText = ReadingDefaults.boldText,
    this.textAlign = TextAlign.start,
    this.paragraphIndent = ReadingDefaults.paragraphIndent,
    this.topContentPadding = ReadingDefaults.topContentPadding,
    this.chinesePunctuationOptimization =
        ReadingDefaults.chinesePunctuationOptimization,
    this.twoColumnMode = ReadingDefaults.twoColumnMode,
    this.onAiAction,
    this.onTranslateAction,
    this.onTtsAction,
    this.onReadPassageAction,
    this.onVocabularyAction,
    this.onHighlightAction,
    this.onNoteAction,
    this.initialPosition = 0.0,
    this.onPositionChanged,
    this.onPageChanged,
    this.onPaginated,
    this.onAdvanceBeyondLast,
    this.onRetreatBeforeFirst,
    this.pageTurnEffect = 'curl',
    this.locatorHighlightStart,
    this.locatorHighlightEnd,
    this.ttsHighlight,
    this.annotations = const [],
    this.onAnnotationTap,
    this.htmlContent,
    this.onLinkTap,
    this.onImageTap,
    this.controller,
  });

  @override
  bool get supportsSelection => true;

  @override
  bool get supportsPagedMode => true;

  @override
  State<PagedReader> createState() => _PagedReaderState();
}

/// 分页阅读器外部翻页控制器，供沉浸式点击热区在不依赖 GlobalKey 的情况下
/// 触发上一页/下一页（避免换章动画期间同时挂载两份 PagedReader 引发键冲突）。
class PagedReaderController {
  void Function(int step)? _turnPage;

  void turnNextPage() => _turnPage?.call(1);

  void turnPreviousPage() => _turnPage?.call(-1);

  void _attach(void Function(int step) handler) {
    _turnPage = handler;
  }

  void _detach(void Function(int step) handler) {
    if (identical(_turnPage, handler)) {
      _turnPage = null;
    }
  }
}

class _PagedReaderState extends State<PagedReader> {
  static const _pageIndicatorReserve = 24.0;
  static const _pageBottomPadding = 16.0;
  static const _titleBottomSpacing = 24.0;
  static const _chapterBoundaryDelay = Duration(milliseconds: 180);

  /// RenderEditable 的 `_kCaretGap` 加上 SelectableText 默认的 cursorWidth。
  static const _selectableCaretMargin = 1.0 + 2.0;

  /// 滚轮攒够这么多纵向距离翻一页。Windows 一格滚轮是「每次滚动行数」
  /// × 100/3 像素（默认 3 行就是 100），设成 1 行是 33；高精度滚轮会把
  /// 一格拆成几段小事件，攒够了再翻。
  static const _wheelTurnThreshold = 30.0;
  static const _inputTurnDuration = Duration(milliseconds: 300);

  /// 宽屏双栏对开页的触发宽度与中缝间距。
  static const _twoColumnAutoMinWidth = 840.0;
  static const _twoColumnAlwaysMinWidth = 520.0;
  static const _twoColumnGutter = 36.0;

  late PageController _pageController;
  List<PageBox> _pages = const [];
  List<int> _pageOffsets = [];
  bool _activeTwoColumn = false;
  int _currentPage = 0;
  double _pageHeight = 0;
  double _pageWidth = 0;
  double _lastPageTopPadding = -1;

  bool _shouldUseTwoColumns(double viewportWidth) {
    switch (widget.twoColumnMode) {
      case 'always':
        return viewportWidth >= _twoColumnAlwaysMinWidth;
      case 'auto':
        return viewportWidth >= _twoColumnAutoMinWidth;
      case 'off':
      default:
        return false;
    }
  }

  int get _spreadCount {
    if (_pageOffsets.isEmpty) return 0;
    return _activeTwoColumn
        ? (_pageOffsets.length + 1) ~/ 2
        : _pageOffsets.length;
  }

  int _spreadForColumn(int columnIndex) {
    if (_pageOffsets.isEmpty) return 0;
    final clamped = columnIndex.clamp(0, _pageOffsets.length - 1);
    return _activeTwoColumn ? clamped ~/ 2 : clamped;
  }

  int _firstColumnOfSpread(int spreadIndex) {
    if (_pageOffsets.isEmpty) return 0;
    final col = _activeTwoColumn ? spreadIndex * 2 : spreadIndex;
    return col.clamp(0, _pageOffsets.length - 1);
  }

  int _lastColumnOfSpread(int spreadIndex) {
    if (_pageOffsets.isEmpty) return 0;
    final first = _firstColumnOfSpread(spreadIndex);
    if (!_activeTwoColumn) return first;
    return math.min(first + 1, _pageOffsets.length - 1);
  }

  double _cacheWidth = 0;
  bool _cacheTwoColumn = false;
  DateTime? _lastAdvanceBeyondLastAt;
  DateTime? _lastRetreatBeforeFirstAt;
  Timer? _chapterBoundaryTimer;
  bool _chapterBoundaryRequestPending = false;
  Offset? _pagePointerDownLocal;
  int? _pageTurnOrigin;
  int? _ttsTurnTarget;

  /// 滚轮或按键翻页正在翻向的那页。连着翻时从它接着算，不然上一页还没
  /// 翻完，下一下又算成翻向同一页。
  int? _inputTurnTarget;
  double _wheelDistance = 0;

  /// 鼠标和键盘翻页：PageView 默认不接鼠标拖动（拖动留给选字），纵向滚轮
  /// 它也不管，只用鼠标的话原本翻不了页。方向键挂在这里而不是全局：焦点
  /// 在某页正文上时，按键先冒泡到这一层，比应用顶层的文字编辑快捷键先拿到；
  /// Shift + 方向键不拦，照样扩选文字。
  late final Map<ShortcutActivator, VoidCallback> _pageTurnKeys = {
    const SingleActivator(LogicalKeyboardKey.arrowRight): () => _turnPageBy(1),
    const SingleActivator(LogicalKeyboardKey.arrowDown): () => _turnPageBy(1),
    const SingleActivator(LogicalKeyboardKey.pageDown): () => _turnPageBy(1),
    const SingleActivator(LogicalKeyboardKey.space): () => _turnPageBy(1),
    const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _turnPageBy(-1),
    const SingleActivator(LogicalKeyboardKey.arrowUp): () => _turnPageBy(-1),
    const SingleActivator(LogicalKeyboardKey.pageUp): () => _turnPageBy(-1),
    const SingleActivator(LogicalKeyboardKey.space, shift: true): () =>
        _turnPageBy(-1),
  };
  List<TextHighlightLayer> _highlightLayers = const [];
  List<ReaderAnnotationStyleLayer> _annotationLayers = const [];
  final Map<int, TapGestureRecognizer> _annotationRecognizers = {};
  List<({int start, int end, TextSpan span})> _indexedRichSpans = const [];
  List<GestureRecognizer> _linkRecognizers = [];

  bool _isComputingPages = false;
  int _paginationRevision = 0;
  int _activePaginationRevision = 0;
  ({double width, double height})? _pendingPageCompute;

  /// 段落文本（含缩进前缀）→ 行盒。宽度或排版样式变化时清空。
  final Map<String, List<LineBox>> _paragraphLineCache = {};

  double get currentPosition => _positionForPage(_currentPage);

  @override
  void initState() {
    super.initState();
    _pageController = PageController();
    widget.controller?._attach(_turnPageBy);
    _rebuildRichSpans();
    syncAnnotationRecognizers(
      _annotationRecognizers,
      widget.annotations,
      widget.onAnnotationTap,
    );
  }

  void _rebuildRichSpans() {
    final previousRecognizers = _linkRecognizers;
    _linkRecognizers = [];
    void disposePrevious() {
      if (previousRecognizers.isEmpty) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final recognizer in previousRecognizers) {
          recognizer.dispose();
        }
      });
    }

    final html = widget.htmlContent;
    if (html == null || html.isEmpty) {
      _indexedRichSpans = const [];
      disposePrevious();
      return;
    }

    final spans = htmlToTextSpans(
      html,
      baseFontSize: widget.fontSize,
      paragraphSpacing: 0,
      onLinkTap: widget.onLinkTap == null
          ? null
          : (link) => widget.onLinkTap?.call(link),
      onImageTap: widget.onImageTap == null
          ? null
          : (src) => widget.onImageTap?.call(src),
      recognizers: _linkRecognizers,
    );

    final indexed = <({int start, int end, TextSpan span})>[];
    final plainBuffer = StringBuffer();
    var cursor = 0;
    for (final span in spans) {
      if (span is! TextSpan) continue;
      final text = span.text ?? '';
      if (text.isEmpty) continue;
      plainBuffer.write(text);
      final end = cursor + text.length;
      indexed.add((start: cursor, end: end, span: span));
      cursor = end;
    }

    if (plainBuffer.toString() != widget.content) {
      _indexedRichSpans = const [];
      for (final recognizer in _linkRecognizers) {
        recognizer.dispose();
      }
      _linkRecognizers = [];
      disposePrevious();
      return;
    }

    _indexedRichSpans = List.unmodifiable(indexed);
    disposePrevious();
  }

  List<InlineSpan> _sliceBaseSpans(
    int rangeStart,
    int rangeEnd,
    String fallbackText,
  ) {
    if (_indexedRichSpans.isEmpty || rangeEnd <= rangeStart) {
      return [TextSpan(text: fallbackText)];
    }
    var low = 0;
    var high = _indexedRichSpans.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_indexedRichSpans[mid].end <= rangeStart) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    final result = <InlineSpan>[];
    for (var i = low; i < _indexedRichSpans.length; i++) {
      final entry = _indexedRichSpans[i];
      if (entry.start >= rangeEnd) break;
      final text = entry.span.text!;
      final localStart = math.max(0, rangeStart - entry.start);
      final localEnd = math.min(text.length, rangeEnd - entry.start);
      if (localEnd <= localStart) continue;
      if (localStart == 0 && localEnd == text.length) {
        result.add(entry.span);
      } else {
        result.add(
          TextSpan(
            text: text.substring(localStart, localEnd),
            style: entry.span.style,
            recognizer: entry.span.recognizer,
          ),
        );
      }
    }
    return result.isEmpty ? [TextSpan(text: fallbackText)] : result;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _paginationRevision++;
    _pageHeight = 0;
    _pageWidth = 0;
    _pages = const [];
    _pageOffsets = [];
    _paragraphLineCache.clear();
  }

  double get _effectiveTopPadding =>
      MediaQuery.paddingOf(context).top + widget.topContentPadding;

  bool _needsPageCompute(double width, double height) {
    return width != _pageWidth ||
        height != _pageHeight ||
        _effectiveTopPadding != _lastPageTopPadding ||
        _pageOffsets.isEmpty;
  }

  void _scheduleComputePages(double width, double height) {
    if (_isComputingPages) {
      if (width != _pageWidth ||
          height != _pageHeight ||
          _effectiveTopPadding != _lastPageTopPadding ||
          _activePaginationRevision != _paginationRevision) {
        _pendingPageCompute = (width: width, height: height);
      }
      return;
    }
    unawaited(_computePagesAsync(width, height));
  }

  Future<void> _computePagesAsync(double width, double height) async {
    if (!mounted) return;
    if (!_needsPageCompute(width, height)) {
      return;
    }

    final revision = _paginationRevision;
    final topPadding = _effectiveTopPadding;
    _activePaginationRevision = revision;
    _isComputingPages = true;

    try {
      final useTwoColumns = _shouldUseTwoColumns(width);
      // 必须在修改 _activeTwoColumn 之前读取当前锚点，避免 2栏 <-> 1栏 切换时位置折半。
      final anchor =
          _pageOffsets.isEmpty ? widget.initialPosition : currentPosition;
      if (_cacheWidth != width || _cacheTwoColumn != useTwoColumns) {
        _paragraphLineCache.clear();
        _cacheWidth = width;
        _cacheTwoColumn = useTwoColumns;
      }

      _pageHeight = height;
      _pageWidth = width;
      _lastPageTopPadding = topPadding;

      final nextPages = await _paginateContentAsync(
        _pageWidth,
        _pageHeight,
        revision,
        useTwoColumns: useTwoColumns,
      );

      if (!mounted ||
          nextPages == null ||
          revision != _paginationRevision ||
          _pendingPageCompute != null ||
          _pageWidth != width ||
          _pageHeight != height ||
          _effectiveTopPadding != topPadding) {
        return;
      }

      _activeTwoColumn = useTwoColumns;
      _pages = nextPages;
      _pageOffsets = nextPages.isEmpty
          ? const [0]
          : [for (final page in nextPages) page.startOffset];
      final startPage =
          anchor >= 1.0 ? _spreadCount - 1 : _pageForPosition(anchor);
      _currentPage = startPage;
      _pageTurnOrigin = null;
      _inputTurnTarget = null;

      setState(() {});
      widget.onPaginated?.call(List.unmodifiable(_pageOffsets));
      widget.onPageChanged?.call(_lastColumnOfSpread(startPage));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _pageController.hasClients) {
          _pageController.jumpToPage(startPage);
          _turnToTtsPage();
        }
      });
    } finally {
      _isComputingPages = false;
      if (mounted) {
        final pending = _pendingPageCompute;
        _pendingPageCompute = null;
        if (pending != null) {
          _scheduleComputePages(pending.width, pending.height);
        }
      }
    }
  }

  bool get _hasChapterTitle {
    final title = widget.chapterTitle?.trim();
    return title != null && title.isNotEmpty && title != '全文';
  }

  TextStyle get _bodyStyle {
    return TextStyle(
      fontSize: widget.fontSize,
      height: widget.lineHeight,
      fontFamily: FontUtils.resolveFontFamily(widget.fontFamily),
      fontFamilyFallback:
          FontUtils.resolveFontFamilyFallback(widget.fontFamily),
      letterSpacing: widget.letterSpacing,
      wordSpacing: widget.wordSpacing,
      fontWeight: widget.boldText ? FontWeight.w600 : FontWeight.normal,
    );
  }

  TextStyle get _titleStyle {
    return TextStyle(
      fontSize: widget.fontSize * 1.5,
      fontWeight: FontWeight.bold,
      height: 1.3,
      fontFamily: FontUtils.resolveFontFamily(widget.fontFamily),
      fontFamilyFallback:
          FontUtils.resolveFontFamilyFallback(widget.fontFamily),
    );
  }

  Future<List<PageBox>?> _paginateContentAsync(
    double pageWidth,
    double pageHeight,
    int revision, {
    required bool useTwoColumns,
  }) async {
    if (widget.content.isEmpty) return const [];

    final textDirection = Directionality.maybeOf(context) ?? TextDirection.ltr;
    final availableWidth = math.max(1.0, pageWidth - widget.margin * 2);
    final contentWidth = useTwoColumns
        ? math.max(1.0, (availableWidth - _twoColumnGutter) / 2)
        : availableWidth;
    // 正文是 SelectableText，底下的 RenderEditable 排版时先从宽度里扣掉
    // 光标的位置（1 像素间隙 + 光标宽 2 像素）。宽度对齐后保留一行安全
    // 缓冲（对抗西文单词在句级高亮拆分时的断行微差），较原先两行余量收回一行。
    final bodyWidth = math.max(1.0, contentWidth - _selectableCaretMargin);
    final pageBodyHeight = math.max(
      1.0,
      pageHeight -
          _effectiveTopPadding -
          _pageBottomPadding -
          widget.fontSize * widget.lineHeight,
    );
    final firstPageBodyHeight = math.max(
      1.0,
      pageBodyHeight - _titleBlockHeight(contentWidth, textDirection),
    );
    final paragraphs = RegExp(r'[^\n]+').allMatches(widget.content).toList();
    if (paragraphs.isEmpty) return const [];

    // 与渲染端一致：每个段落独立断行，段首带缩进前缀。行盒偏移在度量
    // 文本（缩进 + 段文本）坐标系下产生，这里换算回原文章节坐标。
    const measurer = FlutterTextMeasurer();
    final stopwatch = Stopwatch()..start();
    final allLines = <LineBox>[];

    for (var paragraphIndex = 0;
        paragraphIndex < paragraphs.length;
        paragraphIndex++) {
      if (stopwatch.elapsedMilliseconds > 12) {
        await Future.delayed(Duration.zero);
        if (!mounted || revision != _paginationRevision) return null;
        stopwatch.reset();
      }

      final paragraph = paragraphs[paragraphIndex];
      final paragraphText = paragraph.group(0)!;
      final indentPrefix = paragraphIndentPrefix(
        indentCount: widget.paragraphIndent,
        startsParagraph:
            isLogicalParagraphStart(widget.content, paragraph.start),
        paragraphText: paragraphText,
      );
      final isRich = _indexedRichSpans.isNotEmpty;
      final optimizeCjk = widget.chinesePunctuationOptimization;
      final measureKey = isRich
          ? 'rich:${paragraph.start}:$indentPrefix:$optimizeCjk'
          : '$indentPrefix$paragraphText:$optimizeCjk';
      var paragraphLines = _paragraphLineCache[measureKey];
      if (paragraphLines == null) {
        final rawBodySpans = isRich
            ? _sliceBaseSpans(
                paragraph.start,
                paragraph.end,
                paragraphText,
              )
            : <InlineSpan>[TextSpan(text: paragraphText)];
        final bodySpans = optimizeCjk
            ? ChineseTypography.applyPunctuationCompression(
                rawBodySpans,
                fontSize: widget.fontSize,
                baseLetterSpacing: widget.letterSpacing,
              )
            : rawBodySpans;
        final measured = (isRich || optimizeCjk)
            ? measurer.layoutSpan(
                span: TextSpan(
                  style: _bodyStyle,
                  children: [
                    if (indentPrefix.isNotEmpty) TextSpan(text: indentPrefix),
                    ...bodySpans,
                  ],
                ),
                maxWidth: bodyWidth,
                direction: textDirection,
                applyKinsoku: optimizeCjk,
              )
            : measurer.layout(
                text: '$indentPrefix$paragraphText',
                style: _bodyStyle,
                maxWidth: bodyWidth,
                direction: textDirection,
              );
        final indentLength = indentPrefix.length;
        paragraphLines = [
          for (final line in measured)
            LineBox(
              start: paragraph.start + math.max(0, line.start - indentLength),
              end: paragraph.start + math.max(0, line.end - indentLength),
              height: line.height,
            ),
        ];
        _paragraphLineCache[measureKey] = paragraphLines;
      }
      if (paragraphLines.isEmpty) continue;

      // 段落之间由原文中的 \n 分隔；paginate 依据段末行的 hardBreak
      // 计入段间距。度量文本不含换行符，故末行在此补标。
      final last = paragraphLines.last;
      allLines.addAll(paragraphLines.sublist(0, paragraphLines.length - 1));
      allLines.add(
        LineBox(
          start: last.start,
          end: last.end,
          height: last.height,
          hardBreak: true,
        ),
      );
    }

    final pages = paginate(
      lines: allLines,
      firstPageHeight: firstPageBodyHeight,
      pageHeight: pageBodyHeight,
      paragraphSpacing: widget.paragraphSpacing,
    );
    return revision == _paginationRevision ? pages : null;
  }

  double _titleBlockHeight(double maxWidth, TextDirection textDirection) {
    if (!_hasChapterTitle) return 0;
    return _measureTextHeight(
          widget.chapterTitle!,
          _titleStyle,
          maxWidth,
          textDirection,
        ) +
        _titleBottomSpacing;
  }

  double _measureTextHeight(
    String text,
    TextStyle style,
    double maxWidth,
    TextDirection textDirection,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: textDirection,
      textAlign: widget.textAlign,
    )..layout(maxWidth: maxWidth);
    return painter.height;
  }

  int _pageForPosition(double position) {
    if (_pageOffsets.length <= 1 || widget.content.isEmpty) return 0;
    return _pageForOffset(
      (position.clamp(0.0, 1.0) * widget.content.length).round(),
    );
  }

  int _columnForOffset(int target) {
    if (_pageOffsets.length <= 1) return 0;
    var low = 0;
    var high = _pageOffsets.length - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      if (_pageOffsets[middle] <= target) {
        low = middle + 1;
      } else {
        high = middle - 1;
      }
    }
    return high.clamp(0, _pageOffsets.length - 1);
  }

  int _pageForOffset(int target) => _spreadForColumn(_columnForOffset(target));

  double _positionForPage(int page) {
    if (_pageOffsets.isEmpty || widget.content.isEmpty) return 0.0;
    final col = _firstColumnOfSpread(page);
    return (_pageOffsets[col] / widget.content.length).clamp(0.0, 1.0);
  }

  void _scheduleTtsPageTurn() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _turnToTtsPage();
    });
  }

  /// 翻到正在读的那一页。有句子就跟句子，否则跟段落开头。
  void _turnToTtsPage() {
    final highlight = widget.ttsHighlight;
    if (highlight == null ||
        _pageOffsets.isEmpty ||
        widget.content.isEmpty ||
        !_pageController.hasClients) {
      return;
    }
    final targetPage = _pageForOffset(highlight.focusStart);
    // 引擎逐词报进度时高亮几百毫秒就变一次，正在翻向同一页就别重新起头。
    if (targetPage == _currentPage || targetPage == _ttsTurnTarget) return;
    _ttsTurnTarget = targetPage;
    _pageController
        .animateToPage(
      targetPage,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    )
        .whenComplete(() {
      if (_ttsTurnTarget == targetPage) _ttsTurnTarget = null;
    });
  }

  @override
  void didUpdateWidget(PagedReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(_turnPageBy);
      widget.controller?._attach(_turnPageBy);
    }
    final richChanged = oldWidget.htmlContent != widget.htmlContent ||
        oldWidget.content != widget.content ||
        oldWidget.fontSize != widget.fontSize ||
        (oldWidget.onLinkTap == null) != (widget.onLinkTap == null) ||
        (oldWidget.onImageTap == null) != (widget.onImageTap == null);
    if (richChanged) {
      _rebuildRichSpans();
    }
    final layoutChanged = oldWidget.fontSize != widget.fontSize ||
        oldWidget.lineHeight != widget.lineHeight ||
        oldWidget.margin != widget.margin ||
        oldWidget.fontFamily != widget.fontFamily ||
        oldWidget.paragraphSpacing != widget.paragraphSpacing ||
        oldWidget.letterSpacing != widget.letterSpacing ||
        oldWidget.wordSpacing != widget.wordSpacing ||
        oldWidget.boldText != widget.boldText ||
        oldWidget.textAlign != widget.textAlign ||
        oldWidget.paragraphIndent != widget.paragraphIndent ||
        oldWidget.topContentPadding != widget.topContentPadding ||
        oldWidget.chinesePunctuationOptimization !=
            widget.chinesePunctuationOptimization ||
        oldWidget.twoColumnMode != widget.twoColumnMode ||
        oldWidget.chapterTitle != widget.chapterTitle ||
        oldWidget.content != widget.content ||
        oldWidget.htmlContent != widget.htmlContent;
    if (layoutChanged) {
      _paginationRevision++;
      _pageHeight = 0; // force recompute
      _pageWidth = 0;
      _pages = const [];
      _pageOffsets = [];
      _currentPage = 0;
      _pageTurnOrigin = null;
      _ttsTurnTarget = null;
      _inputTurnTarget = null;
      _wheelDistance = 0;
      _paragraphLineCache.clear();
      _cancelChapterBoundaryRequest();
    } else if (oldWidget.initialPosition != widget.initialPosition &&
        _pageOffsets.isNotEmpty) {
      final targetPage = _pageForPosition(widget.initialPosition);
      if (targetPage != _currentPage) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_pageController.hasClients) return;
          _pageController.jumpToPage(targetPage);
        });
      }
    }
    if (oldWidget.ttsHighlight != widget.ttsHighlight) {
      _scheduleTtsPageTurn();
    }
    syncAnnotationRecognizers(
      _annotationRecognizers,
      widget.annotations,
      widget.onAnnotationTap,
    );
  }

  @override
  void dispose() {
    widget.controller?._detach(_turnPageBy);
    _cancelChapterBoundaryRequest();
    disposeAnnotationRecognizers(_annotationRecognizers);
    for (final recognizer in _linkRecognizers) {
      recognizer.dispose();
    }
    _pageController.dispose();
    super.dispose();
  }

  void _cancelChapterBoundaryRequest() {
    _chapterBoundaryTimer?.cancel();
    _chapterBoundaryTimer = null;
    _chapterBoundaryRequestPending = false;
  }

  bool _scheduleChapterBoundaryRequest(VoidCallback callback) {
    if (_chapterBoundaryRequestPending) {
      return false;
    }
    _chapterBoundaryRequestPending = true;
    _chapterBoundaryTimer?.cancel();
    _chapterBoundaryTimer = Timer(_chapterBoundaryDelay, () {
      _chapterBoundaryTimer = null;
      if (!mounted) return;
      callback();
      _chapterBoundaryRequestPending = false;
    });
    return true;
  }

  bool _requestAdvanceBeyondLast() {
    if (_currentPage < _spreadCount - 1 ||
        widget.onAdvanceBeyondLast == null) {
      return false;
    }
    final now = DateTime.now();
    final last = _lastAdvanceBeyondLastAt;
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 800)) {
      return false;
    }
    _lastAdvanceBeyondLastAt = now;
    return _scheduleChapterBoundaryRequest(widget.onAdvanceBeyondLast!);
  }

  bool _requestRetreatBeforeFirst() {
    if (_currentPage > 0 || widget.onRetreatBeforeFirst == null) {
      return false;
    }
    final now = DateTime.now();
    final last = _lastRetreatBeforeFirstAt;
    if (last != null &&
        now.difference(last) < const Duration(milliseconds: 800)) {
      return false;
    }
    _lastRetreatBeforeFirstAt = now;
    return _scheduleChapterBoundaryRequest(widget.onRetreatBeforeFirst!);
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification) {
      _pageTurnOrigin ??= _currentPage;
    } else if (notification is ScrollUpdateNotification) {
      // 上一页还没停稳就接着翻，一次滚动会跨过整页。origin 还停在已经翻
      // 过去的那页的话，新翻的这页 delta 恒为 0，只平移不卷。越过整页就
      // 把 origin 换成刚翻过的那页。
      final origin = _pageTurnOrigin;
      final page = _pageController.hasClients ? _pageController.page : null;
      if (origin != null && page != null) {
        if (page > origin + 1) {
          _pageTurnOrigin = page.floor();
        } else if (page < origin - 1) {
          _pageTurnOrigin = page.ceil();
        }
      }
    } else if (notification is ScrollEndNotification &&
        _pageTurnOrigin != null) {
      // 手指按住一页还在动的翻页时，hold 也会发 ScrollEnd，但页面停在半路。
      // 这时清掉 origin，接着拖动就会从四舍五入过的 _currentPage 重新起算，
      // 卷页效果跳到另一页。只有停在整页上，这一次翻页才算结束。
      final page = _pageController.hasClients ? _pageController.page : null;
      if (page == null || (page - page.roundToDouble()).abs() < 0.001) {
        // 不用 setState：停稳后当前页不管 origin 是哪页都不变形，重建一遍
        // 画出来的东西完全一样。
        _pageTurnOrigin = null;
      }
    }
    return false;
  }

  void _handlePagePointerDown(PointerDownEvent event) {
    _pagePointerDownLocal = event.localPosition;
  }

  void _handlePagePointerCancel(PointerCancelEvent event) {
    _pagePointerDownLocal = null;
  }

  void _handlePagePointerUp(PointerUpEvent event) {
    final start = _pagePointerDownLocal;
    _pagePointerDownLocal = null;
    if (start == null) return;
    final delta = event.localPosition - start;
    final isForwardDrag =
        delta.dx < -kTouchSlop && delta.dx.abs() > delta.dy.abs();
    final isBackwardDrag =
        delta.dx > kTouchSlop && delta.dx.abs() > delta.dy.abs();

    if (isForwardDrag) {
      _requestAdvanceBeyondLast();
    } else if (isBackwardDrag) {
      _requestRetreatBeforeFirst();
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final delta = event.scrollDelta;
    // 横向滚动（触控板左右滑、横向滚轮）还是交给 PageView。
    if (delta.dy.abs() <= delta.dx.abs()) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (event) {
      final dy = (event as PointerScrollEvent).scrollDelta.dy;
      // 换了方向就从头攒，免得反向滚一下先抵掉之前攒的。
      if (dy.sign != _wheelDistance.sign) _wheelDistance = 0;
      _wheelDistance += dy;
      if (_wheelDistance.abs() < _wheelTurnThreshold) return;
      // 一个事件最多翻一页：高分辨率滚轮一格的距离再大也只翻一页。
      final step = _wheelDistance > 0 ? 1 : -1;
      _wheelDistance = 0;
      _turnPageBy(step);
    });
  }

  /// 鼠标滚轮、键盘翻一页。越过本章两头时交给换章，和手指拖过头一样。
  void _turnPageBy(int step) {
    if (_spreadCount == 0 || !_pageController.hasClients) return;
    final target = (_inputTurnTarget ?? _currentPage) + step;
    if (target < 0) {
      _requestRetreatBeforeFirst();
      return;
    }
    if (target >= _spreadCount) {
      _requestAdvanceBeyondLast();
      return;
    }
    _inputTurnTarget = target;
    _pageController
        .animateToPage(
      target,
      duration: _inputTurnDuration,
      curve: Curves.easeInOut,
    )
        .whenComplete(() {
      if (_inputTurnTarget == target) _inputTurnTarget = null;
    });
  }

  Widget _buildSingleColumn(int columnIndex, int columnCount) {
    final start = _pageOffsets[columnIndex];
    final end = columnIndex < _pages.length
        ? _pages[columnIndex].endOffset.clamp(start, widget.content.length)
        : (columnIndex < columnCount - 1
            ? _pageOffsets[columnIndex + 1]
            : widget.content.length);
    final pageText = widget.content.substring(start, end);

    return columnIndex == 0 && _hasChapterTitle
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: _titleBottomSpacing),
                child: Text(
                  widget.chapterTitle!,
                  style: _titleStyle,
                ),
              ),
              _buildParagraphs(pageText, start),
            ],
          )
        : _buildParagraphs(pageText, start);
  }

  Widget _buildPage(int spreadIndex, int columnCount) {
    if (!_activeTwoColumn) {
      return Padding(
        padding: EdgeInsets.fromLTRB(
          widget.margin,
          _effectiveTopPadding,
          widget.margin,
          _pageBottomPadding,
        ),
        child: _buildSingleColumn(spreadIndex, columnCount),
      );
    }

    final leftColumn = spreadIndex * 2;
    final rightColumn = leftColumn + 1;
    final dividerColor =
        Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.28);

    return Padding(
      padding: EdgeInsets.fromLTRB(
        widget.margin,
        _effectiveTopPadding,
        widget.margin,
        _pageBottomPadding,
      ),
      child: Row(
        key: ValueKey('paged-two-column-spread-$spreadIndex'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: _buildSingleColumn(leftColumn, columnCount),
          ),
          SizedBox(
            width: _twoColumnGutter,
            child: Center(
              child: Container(
                width: 1,
                height: double.infinity,
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      dividerColor.withValues(alpha: 0.0),
                      dividerColor,
                      dividerColor,
                      dividerColor.withValues(alpha: 0.0),
                    ],
                    stops: const [0.0, 0.12, 0.88, 1.0],
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: rightColumn < columnCount
                ? _buildSingleColumn(rightColumn, columnCount)
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _buildParagraphs(String pageText, int pageStart) {
    final matches = RegExp(r'[^\n]+').allMatches(pageText).toList();
    final style = _bodyStyle;
    if (matches.isEmpty) {
      return SelectableText('', style: style);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < matches.length; i++)
          Builder(
            builder: (context) {
              final paragraphStart = pageStart + matches[i].start;
              final indentPrefix = paragraphIndentPrefix(
                indentCount: widget.paragraphIndent,
                startsParagraph: isLogicalParagraphStart(
                  widget.content,
                  paragraphStart,
                ),
                paragraphText: matches[i].group(0)!,
              );
              return Padding(
                padding: EdgeInsets.only(
                  bottom: i == matches.length - 1 ? 0 : widget.paragraphSpacing,
                ),
                child: SelectableText.rich(
                  TextSpan(
                    children: [
                      if (indentPrefix.isNotEmpty) TextSpan(text: indentPrefix),
                      ..._highlightedSpans(
                        matches[i].group(0)!,
                        paragraphStart,
                      ),
                    ],
                  ),
                  textAlign: widget.textAlign,
                  scrollPhysics: const NeverScrollableScrollPhysics(),
                  style: style,
                  contextMenuBuilder: (context, editableTextState) {
                    return AdaptiveTextSelectionToolbar.buttonItems(
                      anchors: editableTextState.contextMenuAnchors,
                      buttonItems: buildReaderContextMenuItems(
                        editableTextState: editableTextState,
                        leadingTextLength: indentPrefix.length,
                        onHighlight: widget.onHighlightAction == null
                            ? null
                            : (t, s, e) => widget.onHighlightAction!(
                                  t,
                                  paragraphStart + s,
                                  paragraphStart + e,
                                ),
                        onNote: widget.onNoteAction == null
                            ? null
                            : (t, s, e) => widget.onNoteAction!(
                                  t,
                                  paragraphStart + s,
                                  paragraphStart + e,
                                ),
                        onReadAloud: widget.onTtsAction == null
                            ? null
                            : (t, s, e) => widget.onTtsAction!(
                                  t,
                                  paragraphStart + s,
                                  paragraphStart + e,
                                ),
                        onVocabulary: widget.onVocabularyAction == null
                            ? null
                            : (t, s, e) => widget.onVocabularyAction!(
                                  t,
                                  paragraphStart + s,
                                  paragraphStart + e,
                                ),
                        onReadPassage: widget.onReadPassageAction == null
                            ? null
                            : (text, start, end) => widget.onReadPassageAction!(
                                  text,
                                  paragraphStart + start,
                                  paragraphStart + end,
                                ),
                        onTranslate: widget.onTranslateAction,
                        onAi: widget.onAiAction,
                      ),
                    );
                  },
                ),
              );
            },
          ),
      ],
    );
  }

  List<InlineSpan> _highlightedSpans(String text, int globalStart) {
    final baseSpans = _indexedRichSpans.isEmpty
        ? <InlineSpan>[TextSpan(text: text)]
        : _sliceBaseSpans(globalStart, globalStart + text.length, text);
    final highlighted = applyHighlightLayers(
      baseSpans,
      globalStart,
      _highlightLayers,
      annotations: _annotationLayers,
    );
    if (!widget.chinesePunctuationOptimization) return highlighted;
    return ChineseTypography.applyPunctuationCompression(
      highlighted,
      fontSize: widget.fontSize,
      baseLetterSpacing: widget.letterSpacing,
    );
  }

  Widget _wrapPageTurnEffect(int index, Widget child) {
    if (widget.pageTurnEffect == 'slide') {
      return AnimatedBuilder(
        animation: _pageController,
        child: child,
        builder: (context, child) {
          var page = _currentPage.toDouble();
          if (_pageController.hasClients && _pageController.page != null) {
            page = _pageController.page!;
          }
          final delta = (page - index).clamp(-1.0, 1.0).toDouble();
          final progress = (1.0 - delta.abs()).clamp(0.0, 1.0);

          return Transform.translate(
            offset: Offset(-delta * 24, 0),
            child: DecoratedBox(
              decoration: BoxDecoration(
                boxShadow: progress <= 0
                    ? null
                    : [
                        BoxShadow(
                          color:
                              Colors.black.withValues(alpha: 0.10 * progress),
                          blurRadius: 10,
                          offset: Offset(delta > 0 ? -4 : 4, 0),
                        ),
                      ],
              ),
              child: child!,
            ),
          );
        },
      );
    }

    if (widget.pageTurnEffect == 'plain') {
      return child;
    }

    if (widget.pageTurnEffect != 'curl') {
      return child;
    }

    return AnimatedBuilder(
      animation: _pageController,
      child: child,
      builder: (context, child) {
        var page = _currentPage.toDouble();
        if (_pageController.hasClients && _pageController.page != null) {
          page = _pageController.page!;
        }
        // 静止页、非 origin 页也套同样的结构，只是变换为单位矩阵。直接
        // return child! 的话，每次翻页开始 / 结束时树的结构一变，整页
        // SelectableText 都会被卸载重建、重新排版，翻页起手容易掉帧。
        final origin = _pageTurnOrigin ?? _currentPage;
        final delta =
            index == origin ? (page - origin).clamp(-1.0, 1.0).toDouble() : 0.0;
        final active = delta.abs() > 0.001;
        final easedProgress =
            active ? Curves.easeInOutCubic.transform(delta.abs()) : 0.0;
        final direction = active ? delta.sign : 1.0;
        final transform = active
            ? (Matrix4.identity()
              ..setEntry(3, 2, 0.0018)
              ..rotateY(-direction * easedProgress * math.pi * 0.46))
            : Matrix4.identity();

        // PageView 会平移整个 item。反向抵消这段平移，让纸张的
        // 书脊边留在原地，再围绕书脊做透视旋转，而不是整页滑走。
        return LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            return Transform.translate(
              offset: Offset(active ? delta * width : 0.0, 0),
              child: Transform(
                key: ValueKey('page_curl_transform-$index'),
                alignment: direction > 0
                    ? Alignment.centerLeft
                    : Alignment.centerRight,
                transform: transform,
                // 静止时不走 ImageFilter，免得整页每帧离屏重采样、字发虚。
                filterQuality: active ? FilterQuality.medium : null,
                child: _PageCurlSurface(
                  progress: easedProgress,
                  direction: direction,
                  child: child!,
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    _highlightLayers = readerHighlightLayers(
      colorScheme,
      tts: widget.ttsHighlight,
      locatorStart: widget.locatorHighlightStart,
      locatorEnd: widget.locatorHighlightEnd,
    );
    _annotationLayers = readerAnnotationLayers(
      colorScheme,
      widget.annotations,
      recognizers: _annotationRecognizers,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final mediaSize = MediaQuery.sizeOf(context);
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : mediaSize.width;
        final height = constraints.maxHeight.isFinite
            ? constraints.maxHeight
            : mediaSize.height;
        final pageHeight = math.max(1.0, height - _pageIndicatorReserve);

        final needsRecompute = _needsPageCompute(width, pageHeight);
        if (needsRecompute) {
          _scheduleComputePages(width, pageHeight);
        }

        if (_pageOffsets.isEmpty ||
            _activeTwoColumn != _shouldUseTwoColumns(width)) {
          return const Center(child: CircularProgressIndicator());
        }

        final pageCount = _pageOffsets.length;
        final spreadCount = _spreadCount;
        final String pageIndicatorText;
        if (_activeTwoColumn) {
          final leftPage = _firstColumnOfSpread(_currentPage) + 1;
          final rightPage = math.min(leftPage + 1, pageCount);
          pageIndicatorText = leftPage == rightPage
              ? '$leftPage / $pageCount'
              : '$leftPage–$rightPage / $pageCount';
        } else {
          pageIndicatorText = '${_currentPage + 1} / $pageCount';
        }
        return Column(
          children: [
            SizedBox(
              height: pageHeight,
              child: CallbackShortcuts(
                bindings: _pageTurnKeys,
                // 没点过正文时焦点就在这里，按键也能翻页。
                child: Focus(
                  autofocus: true,
                  child: Listener(
                    behavior: HitTestBehavior.translucent,
                    onPointerDown: _handlePagePointerDown,
                    onPointerCancel: _handlePagePointerCancel,
                    onPointerUp: _handlePagePointerUp,
                    onPointerSignal: _handlePointerSignal,
                    child: NotificationListener<ScrollNotification>(
                      onNotification: _handleScrollNotification,
                      child: PageView.builder(
                        controller: _pageController,
                        itemCount: spreadCount,
                        scrollDirection: Axis.horizontal,
                        physics: const PageScrollPhysics(),
                        onPageChanged: (page) {
                          if (mounted) {
                            setState(() => _currentPage = page);
                          } else {
                            _currentPage = page;
                          }
                          widget.onPageChanged
                              ?.call(_lastColumnOfSpread(page));
                          widget.onPositionChanged
                              ?.call(_positionForPage(page));
                        },
                        itemBuilder: (context, index) {
                          return _wrapPageTurnEffect(
                            index,
                            _buildPage(index, pageCount),
                          );
                        },
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SizedBox(
              height: _pageIndicatorReserve,
              child: Center(
                child: pageCount > 1
                    ? Text(
                        pageIndicatorText,
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: 0.4),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _PageCurlSurface extends StatelessWidget {
  final double progress;
  final double direction;
  final Widget child;

  const _PageCurlSurface({
    required this.progress,
    required this.direction,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final active = progress > 0.001;

    // 页面本身不铺底色：纸张色和背景装饰由阅读器外层的 AppBackground 画，
    // 这里再铺一层不透明的 surface 就把它们全盖掉了。相邻两页在 PageView
    // 里是并排滑动、不重叠的，透明也不会串页。
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(child: child),
        if (active)
          IgnorePointer(
            child: CustomPaint(
              key: const ValueKey('page_curl_overlay'),
              painter: _PageCurlPainter(
                progress: progress,
                direction: direction,
                surface: colorScheme.surface,
                shadow: colorScheme.shadow,
                highlight: colorScheme.onSurface,
              ),
            ),
          ),
      ],
    );
  }
}

class _PageCurlPainter extends CustomPainter {
  final double progress;
  final double direction;
  final Color surface;
  final Color shadow;
  final Color highlight;

  const _PageCurlPainter({
    required this.progress,
    required this.direction,
    required this.surface,
    required this.shadow,
    required this.highlight,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final p = progress.clamp(0.0, 1.0);
    if (p <= 0) return;

    final rightEdge = direction >= 0;
    final foldWidth = math.max(18.0, size.width * (0.08 + 0.18 * p));
    final edgeX = rightEdge ? size.width : 0.0;
    final innerX = rightEdge ? size.width - foldWidth : foldWidth;
    final foldRect = Rect.fromLTRB(
      rightEdge ? innerX : 0,
      0,
      rightEdge ? size.width : innerX,
      size.height,
    );

    final castShadowRect = Rect.fromLTRB(
      rightEdge ? innerX - foldWidth * 0.34 : innerX - foldWidth * 0.06,
      0,
      rightEdge ? innerX + foldWidth * 0.18 : innerX + foldWidth * 0.34,
      size.height,
    );
    canvas.drawRect(
      castShadowRect,
      Paint()
        ..shader = LinearGradient(
          begin: rightEdge ? Alignment.centerRight : Alignment.centerLeft,
          end: rightEdge ? Alignment.centerLeft : Alignment.centerRight,
          colors: [
            shadow.withValues(alpha: 0.18 * p),
            shadow.withValues(alpha: 0.07 * p),
            Colors.transparent,
          ],
          stops: const [0, 0.48, 1],
        ).createShader(castShadowRect),
    );

    final foldPath = Path();
    if (rightEdge) {
      foldPath
        ..moveTo(edgeX, 0)
        ..cubicTo(
          edgeX - foldWidth * 0.24,
          size.height * 0.22,
          edgeX - foldWidth * 0.10,
          size.height * 0.64,
          innerX,
          size.height,
        )
        ..lineTo(edgeX, size.height)
        ..close();
    } else {
      foldPath
        ..moveTo(edgeX, 0)
        ..cubicTo(
          edgeX + foldWidth * 0.24,
          size.height * 0.22,
          edgeX + foldWidth * 0.10,
          size.height * 0.64,
          innerX,
          size.height,
        )
        ..lineTo(edgeX, size.height)
        ..close();
    }

    canvas.drawPath(
      foldPath,
      Paint()
        ..shader = LinearGradient(
          begin: rightEdge ? Alignment.centerRight : Alignment.centerLeft,
          end: rightEdge ? Alignment.centerLeft : Alignment.centerRight,
          colors: [
            Colors.white.withValues(alpha: 0.18 * p),
            surface.withValues(alpha: 0.10),
            shadow.withValues(alpha: 0.10 * p),
          ],
          stops: const [0, 0.58, 1],
        ).createShader(foldRect),
    );

    final ridgePath = Path();
    if (rightEdge) {
      ridgePath
        ..moveTo(innerX, 0)
        ..cubicTo(
          innerX + foldWidth * 0.34,
          size.height * 0.26,
          innerX + foldWidth * 0.04,
          size.height * 0.68,
          innerX,
          size.height,
        );
    } else {
      ridgePath
        ..moveTo(innerX, 0)
        ..cubicTo(
          innerX - foldWidth * 0.34,
          size.height * 0.26,
          innerX - foldWidth * 0.04,
          size.height * 0.68,
          innerX,
          size.height,
        );
    }
    canvas.drawPath(
      ridgePath,
      Paint()
        ..color = highlight.withValues(alpha: 0.16 * p)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2,
    );

    final edgeRect = Rect.fromLTRB(
      rightEdge ? size.width - 8 : 0,
      0,
      rightEdge ? size.width : 8,
      size.height,
    );
    canvas.drawRect(
      edgeRect,
      Paint()
        ..shader = LinearGradient(
          begin: rightEdge ? Alignment.centerRight : Alignment.centerLeft,
          end: rightEdge ? Alignment.centerLeft : Alignment.centerRight,
          colors: [
            shadow.withValues(alpha: 0.22 * p),
            Colors.transparent,
          ],
        ).createShader(edgeRect),
    );
  }

  @override
  bool shouldRepaint(covariant _PageCurlPainter oldDelegate) {
    return oldDelegate.progress != progress ||
        oldDelegate.direction != direction ||
        oldDelegate.surface != surface ||
        oldDelegate.shadow != shadow ||
        oldDelegate.highlight != highlight;
  }
}
