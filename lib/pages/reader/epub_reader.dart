import 'dart:developer' as developer;
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../models/html_text_document.dart';
import '../../models/reading_defaults.dart';
import '../../models/tts_highlight.dart';
import '../../typography/chinese_typography.dart';
import '../../utils/font_utils.dart';
import '../../utils/html_to_textspan.dart';
import '../../widgets/reader_context_menu.dart';
import 'format_reader.dart';
import 'paragraph_layout.dart';
import 'reader_highlights.dart';
import 'reader_overlays.dart';
import 'reader_scroll_controller.dart';

class EpubReader extends FormatReader {
  final String content;
  final String? chapterTitle;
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
  final TtsHighlight? ttsHighlight;
  final ValueChanged<String>? onAiAction;
  final ValueChanged<String>? onTranslateAction;
  final void Function(String text, int start, int end)? onTtsAction;
  final void Function(String text, int start, int end)? onReadPassageAction;
  final void Function(String text, int start, int end)? onVocabularyAction;
  final void Function(String text, int start, int end)? onHighlightAction;
  final void Function(String text, int start, int end)? onNoteAction;
  final ScrollController? scrollController;
  final int? locatorHighlightStart;
  final int? locatorHighlightEnd;
  final ValueChanged<HtmlTextLink>? onLinkTap;
  final Future<Uint8List?> Function(String imageSrc)? imageLoader;
  final List<ReaderAnnotation> annotations;
  final ValueChanged<int>? onAnnotationTap;

  const EpubReader({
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
    this.ttsHighlight,
    this.onAiAction,
    this.onTranslateAction,
    this.onTtsAction,
    this.onReadPassageAction,
    this.onVocabularyAction,
    this.onHighlightAction,
    this.onNoteAction,
    this.scrollController,
    this.locatorHighlightStart,
    this.locatorHighlightEnd,
    this.onLinkTap,
    this.imageLoader,
    this.annotations = const [],
    this.onAnnotationTap,
  });

  @override
  bool get supportsSelection => true;

  @override
  bool get supportsPagedMode => true;

  @override
  State<EpubReader> createState() => _EpubReaderState();
}

class _EpubReaderState extends State<EpubReader> {
  static const _targetChunkSize = 1200;

  ScrollController? _internalController;

  List<_EpubChunk> _chunks = const [];
  List<ReaderTextRange> _chunkRanges = const [];
  List<TextHighlightLayer> _highlightLayers = const [];
  List<ReaderAnnotationStyleLayer> _annotationLayers = const [];
  final Map<int, TapGestureRecognizer> _annotationRecognizers = {};
  String _plainText = '';
  List<GestureRecognizer> _linkRecognizers = [];

  List<InlineSpan> _highlightedSpans(_EpubChunk chunk) {
    final highlighted = applyHighlightLayers(
      chunk.spans,
      chunk.startOffset,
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

  @override
  void initState() {
    super.initState();
    _rebuildSpans();
    syncAnnotationRecognizers(
      _annotationRecognizers,
      widget.annotations,
      widget.onAnnotationTap,
    );
  }

  void _rebuildSpans() {
    developer.Timeline.startSync('html_to_spans');
    try {
      final previousRecognizers = _linkRecognizers;
      _linkRecognizers = [];
      final document = parseHtmlTextDocument(widget.content);
      final spans = htmlDocumentToTextSpans(
        document,
        baseFontSize: widget.fontSize,
        paragraphSpacing: 0,
        onLinkTap: widget.onLinkTap == null
            ? null
            : (link) => widget.onLinkTap?.call(link),
        recognizers: _linkRecognizers,
      );
      _plainText = document.plainText;
      _chunks = _splitDocumentIntoChunks(
        document,
        spans,
        enableImageBlocks: widget.imageLoader != null,
      );
      _chunkRanges = [
        for (final chunk in _chunks)
          (start: chunk.startOffset, end: chunk.endOffset),
      ];
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final recognizer in previousRecognizers) {
          recognizer.dispose();
        }
      });
    } finally {
      developer.Timeline.finishSync();
    }
  }

  List<_EpubChunk> _splitDocumentIntoChunks(
    HtmlTextDocument document,
    List<InlineSpan> spans, {
    required bool enableImageBlocks,
  }) {
    final pieces = <_StyledTextPiece>[];
    final count = document.segments.length < spans.length
        ? document.segments.length
        : spans.length;
    for (var i = 0; i < count; i++) {
      final segment = document.segments[i];
      final span = spans[i];
      if (span is! TextSpan) continue;
      final text = span.text ?? '';
      if (text.isEmpty) continue;
      pieces.add(
        _StyledTextPiece(
          text,
          span.style,
          span.recognizer,
          imageSrc: enableImageBlocks ? segment.imageSrc : null,
          imageAlt: enableImageBlocks ? segment.imageAlt : null,
        ),
      );
    }

    if (pieces.isEmpty) {
      return const [
        _EpubChunk(0, [TextSpan(text: '')], ''),
      ];
    }

    final chunks = <_EpubChunk>[];
    final chunkSpans = <InlineSpan>[];
    final chunkText = StringBuffer();
    var chunkStartOffset = 0;
    var offset = 0;
    var chunkStarted = false;
    var chunkStartsParagraph = false;
    var nextChunkStartsParagraph = true;

    void ensureChunkStarted() {
      if (chunkStarted) return;
      chunkStartOffset = offset;
      chunkStartsParagraph = nextChunkStartsParagraph;
      nextChunkStartsParagraph = false;
      chunkStarted = true;
    }

    void flush({bool paragraphBreakAfter = false}) {
      if (!chunkStarted) {
        if (paragraphBreakAfter) {
          if (chunks.isNotEmpty &&
              chunks.last.imageSrc != null &&
              !chunks.last.paragraphBreakAfter) {
            chunks[chunks.length - 1] = chunks.last.withParagraphBreakAfter();
          }
          nextChunkStartsParagraph = true;
        }
        return;
      }
      if (chunkSpans.isNotEmpty || chunkText.isNotEmpty) {
        chunks.add(
          _EpubChunk(
            chunkStartOffset,
            List<InlineSpan>.unmodifiable(chunkSpans),
            chunkText.toString(),
            startsParagraph: chunkStartsParagraph,
            paragraphBreakAfter: paragraphBreakAfter,
          ),
        );
      }
      chunkSpans.clear();
      chunkText.clear();
      chunkStarted = false;
      if (paragraphBreakAfter) nextChunkStartsParagraph = true;
    }

    void addText(
      String text,
      TextStyle? style,
      GestureRecognizer? recognizer,
    ) {
      var remaining = text;
      while (remaining.isNotEmpty) {
        if (chunkText.length >= _targetChunkSize) {
          flush();
        }
        ensureChunkStarted();
        final available = _targetChunkSize - chunkText.length;
        final take = available <= 0
            ? remaining.length
            : (remaining.length < available ? remaining.length : available);
        final part = remaining.substring(0, take);
        chunkSpans.add(
          TextSpan(text: part, style: style, recognizer: recognizer),
        );
        chunkText.write(part);
        offset += part.length;
        remaining = remaining.substring(take);

        if (chunkText.length >= _targetChunkSize && remaining.isNotEmpty) {
          flush();
        }
      }
    }

    for (final piece in pieces) {
      if (piece.imageSrc != null) {
        flush();
        chunks.add(
          _EpubChunk(
            offset,
            List<InlineSpan>.unmodifiable([
              TextSpan(
                text: piece.text,
                style: piece.style,
                recognizer: piece.recognizer,
              ),
            ]),
            piece.text,
            startsParagraph: false,
            paragraphBreakAfter: false,
            imageSrc: piece.imageSrc,
            imageAlt: piece.imageAlt,
          ),
        );
        offset += piece.text.length;
        nextChunkStartsParagraph = false;
        continue;
      }

      var segmentStart = 0;
      for (var index = 0; index < piece.text.length; index++) {
        if (piece.text.codeUnitAt(index) != 0x0A) continue;
        if (index > segmentStart) {
          addText(
            piece.text.substring(segmentStart, index),
            piece.style,
            piece.recognizer,
          );
        }
        flush(paragraphBreakAfter: true);
        offset += 1;
        segmentStart = index + 1;
      }
      if (segmentStart < piece.text.length) {
        addText(
          piece.text.substring(segmentStart),
          piece.style,
          piece.recognizer,
        );
      }
    }
    flush();
    return chunks.isEmpty
        ? const [
            _EpubChunk(0, [TextSpan(text: '')], ''),
          ]
        : chunks;
  }

  @override
  void didUpdateWidget(EpubReader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content ||
        oldWidget.fontSize != widget.fontSize ||
        (oldWidget.onLinkTap == null) != (widget.onLinkTap == null) ||
        (oldWidget.imageLoader == null) != (widget.imageLoader == null)) {
      _rebuildSpans();
    }
    syncAnnotationRecognizers(
      _annotationRecognizers,
      widget.annotations,
      widget.onAnnotationTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final controller =
        widget.scrollController ?? (_internalController ??= ScrollController());
    final showTitle = widget.chapterTitle != null &&
        widget.chapterTitle!.isNotEmpty &&
        widget.chapterTitle != '全文';
    final baseStyle = TextStyle(
      fontSize: widget.fontSize,
      height: widget.lineHeight,
      fontFamily: FontUtils.resolveFontFamily(widget.fontFamily),
      fontFamilyFallback:
          FontUtils.resolveFontFamilyFallback(widget.fontFamily),
      letterSpacing: widget.letterSpacing,
      wordSpacing: widget.wordSpacing,
      fontWeight: widget.boldText ? FontWeight.w600 : FontWeight.normal,
      color: theme.colorScheme.onSurface,
    );
    final topPadding =
        MediaQuery.paddingOf(context).top + widget.topContentPadding;
    _highlightLayers = readerHighlightLayers(
      theme.colorScheme,
      tts: widget.ttsHighlight,
      locatorStart: widget.locatorHighlightStart,
      locatorEnd: widget.locatorHighlightEnd,
    );
    _annotationLayers = readerAnnotationLayers(
      theme.colorScheme,
      widget.annotations,
      recognizers: _annotationRecognizers,
    );
    if (controller is ReaderScrollController) {
      controller.updateLayout(
        textLength: _plainText.length,
        ranges: _chunkRanges,
        leadingItemCount: showTitle ? 1 : 0,
        topInset: topPadding,
      );
    }

    final list = ListView.builder(
      controller: controller,
      padding:
          EdgeInsets.fromLTRB(widget.margin, topPadding, widget.margin, 80),
      itemCount: _chunks.length + (showTitle ? 1 : 0),
      itemBuilder: (context, index) {
        if (showTitle && index == 0) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 32),
            child: Text(
              widget.chapterTitle!,
              style: TextStyle(
                fontSize: widget.fontSize * 1.6,
                fontWeight: FontWeight.bold,
                height: 1.3,
                letterSpacing: 1.0,
                fontFamily: FontUtils.resolveFontFamily(widget.fontFamily),
                fontFamilyFallback:
                    FontUtils.resolveFontFamilyFallback(widget.fontFamily),
                color: theme.colorScheme.onSurface,
              ),
            ),
          );
        }

        final chunk = _chunks[index - (showTitle ? 1 : 0)];
        if (chunk.imageSrc != null && widget.imageLoader != null) {
          return RepaintBoundary(
            child: _EpubInlineImage(
              imageSrc: chunk.imageSrc!,
              altText: chunk.imageAlt,
              loader: widget.imageLoader!,
              fallbackStyle: baseStyle,
              bottomSpacing:
                  chunk.paragraphBreakAfter ? widget.paragraphSpacing : 12,
            ),
          );
        }

        final indentPrefix = paragraphIndentPrefix(
          indentCount: widget.paragraphIndent,
          startsParagraph: chunk.startsParagraph,
          paragraphText: chunk.plainText,
        );
        return RepaintBoundary(
          child: Padding(
            padding: EdgeInsets.only(
              bottom: chunk.paragraphBreakAfter ? widget.paragraphSpacing : 0,
            ),
            child: SelectableText.rich(
              TextSpan(
                style: baseStyle,
                children: [
                  if (indentPrefix.isNotEmpty) TextSpan(text: indentPrefix),
                  ..._highlightedSpans(chunk),
                ],
              ),
              textAlign: widget.textAlign,
              contextMenuBuilder: (context, editableTextState) {
                return AdaptiveTextSelectionToolbar.buttonItems(
                  anchors: editableTextState.contextMenuAnchors,
                  buttonItems: buildReaderContextMenuItems(
                    editableTextState: editableTextState,
                    leadingTextLength: indentPrefix.length,
                    onHighlight: widget.onHighlightAction == null
                        ? null
                        : (text, start, end) => widget.onHighlightAction!(
                              text,
                              chunk.startOffset + start,
                              chunk.startOffset + end,
                            ),
                    onNote: widget.onNoteAction == null
                        ? null
                        : (text, start, end) => widget.onNoteAction!(
                              text,
                              chunk.startOffset + start,
                              chunk.startOffset + end,
                            ),
                    onReadAloud: widget.onTtsAction == null
                        ? null
                        : (text, start, end) => widget.onTtsAction!(
                              text,
                              chunk.startOffset + start,
                              chunk.startOffset + end,
                            ),
                    onVocabulary: widget.onVocabularyAction == null
                        ? null
                        : (text, start, end) => widget.onVocabularyAction!(
                              text,
                              chunk.startOffset + start,
                              chunk.startOffset + end,
                            ),
                    onReadPassage: widget.onReadPassageAction == null
                        ? null
                        : (text, start, end) => widget.onReadPassageAction!(
                              text,
                              chunk.startOffset + start,
                              chunk.startOffset + end,
                            ),
                    onTranslate: widget.onTranslateAction,
                    onAi: widget.onAiAction,
                  ),
                );
              },
            ),
          ),
        );
      },
    );
    return controller is ReaderScrollController
        ? HiddenWhileRestoring(controller: controller, child: list)
        : list;
  }

  @override
  void dispose() {
    _internalController?.dispose();
    for (final recognizer in _linkRecognizers) {
      recognizer.dispose();
    }
    disposeAnnotationRecognizers(_annotationRecognizers);
    super.dispose();
  }
}

class _EpubInlineImage extends StatefulWidget {
  final String imageSrc;
  final String? altText;
  final Future<Uint8List?> Function(String imageSrc) loader;
  final TextStyle fallbackStyle;
  final double bottomSpacing;

  const _EpubInlineImage({
    required this.imageSrc,
    required this.altText,
    required this.loader,
    required this.fallbackStyle,
    required this.bottomSpacing,
  });

  @override
  State<_EpubInlineImage> createState() => _EpubInlineImageState();
}

class _EpubInlineImageState extends State<_EpubInlineImage> {
  late Future<Uint8List?> _future;

  @override
  void initState() {
    super.initState();
    _future = widget.loader(widget.imageSrc);
  }

  @override
  void didUpdateWidget(_EpubInlineImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageSrc != widget.imageSrc) {
      _future = widget.loader(widget.imageSrc);
    }
  }

  Widget _buildFallback() {
    final label = widget.altText != null && widget.altText!.isNotEmpty
        ? '[图片：${widget.altText}]'
        : '[图片]';
    return SelectableText(
      label,
      style: widget.fallbackStyle.copyWith(fontStyle: FontStyle.italic),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: widget.bottomSpacing),
      child: FutureBuilder<Uint8List?>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const SizedBox(
              height: 120,
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            );
          }
          final bytes = snapshot.data;
          if (bytes == null || bytes.isEmpty) {
            return _buildFallback();
          }
          return Center(
            child: GestureDetector(
              key: ValueKey('epub-inline-image-${widget.imageSrc}'),
              behavior: HitTestBehavior.opaque,
              onTap: () => ReaderOverlays.showImagePreview(
                context,
                bytes: bytes,
                caption: widget.altText,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                    maxHeight: MediaQuery.sizeOf(context).height * 0.62,
                  ),
                  child: Image.memory(
                    bytes,
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    semanticLabel: widget.altText ?? '插图',
                    errorBuilder: (context, _, __) => _buildFallback(),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _EpubChunk {
  final int startOffset;
  final List<InlineSpan> spans;
  final String plainText;
  final bool startsParagraph;
  final bool paragraphBreakAfter;
  final String? imageSrc;
  final String? imageAlt;

  const _EpubChunk(
    this.startOffset,
    this.spans,
    this.plainText, {
    this.startsParagraph = false,
    this.paragraphBreakAfter = false,
    this.imageSrc,
    this.imageAlt,
  });

  int get endOffset => startOffset + plainText.length;

  _EpubChunk withParagraphBreakAfter() => _EpubChunk(
        startOffset,
        spans,
        plainText,
        startsParagraph: startsParagraph,
        paragraphBreakAfter: true,
        imageSrc: imageSrc,
        imageAlt: imageAlt,
      );
}

class _StyledTextPiece {
  final String text;
  final TextStyle? style;
  final GestureRecognizer? recognizer;
  final String? imageSrc;
  final String? imageAlt;

  const _StyledTextPiece(
    this.text,
    this.style,
    this.recognizer, {
    this.imageSrc,
    this.imageAlt,
  });
}
