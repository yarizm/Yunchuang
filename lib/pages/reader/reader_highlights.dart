import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../../database/app_database.dart';
import '../../models/tts_highlight.dart';

/// 正文上叠的一层底色，字符坐标是整章正文的。
typedef TextHighlightLayer = ({int start, int end, Color color});

/// 章节内持久化的用户划线或笔记，字符坐标与章节可读纯文本一致。
class ReaderAnnotation {
  final int noteId;
  final int start;
  final int end;
  final bool hasNote;

  const ReaderAnnotation({
    required this.noteId,
    required this.start,
    required this.end,
    this.hasNote = false,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderAnnotation &&
          other.noteId == noteId &&
          other.start == start &&
          other.end == end &&
          other.hasNote == hasNote;

  @override
  int get hashCode => Object.hash(noteId, start, end, hasNote);
}

typedef ReaderAnnotationStyleLayer = ({
  int start,
  int end,
  Color backgroundColor,
  Color? underlineColor,
  GestureRecognizer? recognizer,
});

/// 阅读器正文的几层底色，后面的盖住前面的：听书正在读的段落、其中正在
/// 读的句子、定位跳转的目标。三种阅读器共用，颜色只在这里定。
List<TextHighlightLayer> readerHighlightLayers(
  ColorScheme colors, {
  TtsHighlight? tts,
  int? locatorStart,
  int? locatorEnd,
}) {
  final sentenceStart = tts?.sentenceStart;
  final sentenceEnd = tts?.sentenceEnd;
  return [
    if (tts != null)
      (
        start: tts.start,
        end: tts.end,
        color: colors.primary.withValues(alpha: 0.12),
      ),
    if (sentenceStart != null && sentenceEnd != null)
      (
        start: sentenceStart,
        end: sentenceEnd,
        color: colors.primary.withValues(alpha: 0.24),
      ),
    if (locatorStart != null && locatorEnd != null)
      (
        start: locatorStart,
        end: locatorEnd,
        color: colors.primary.withValues(alpha: 0.22),
      ),
  ];
}

/// 将章节划线与笔记转成正文样式层：纯划线使用暖色底纹，带批注的笔记额外叠加下划线。
List<ReaderAnnotationStyleLayer> readerAnnotationLayers(
  ColorScheme colors,
  List<ReaderAnnotation> annotations, {
  Map<int, GestureRecognizer> recognizers = const {},
}) {
  if (annotations.isEmpty) return const [];
  final isDark = colors.brightness == Brightness.dark;
  final highlightBg =
      const Color(0xFFF6C445).withValues(alpha: isDark ? 0.24 : 0.34);
  final noteBg =
      const Color(0xFFF6C445).withValues(alpha: isDark ? 0.30 : 0.40);
  final underlineColor =
      isDark ? const Color(0xFFF6C445) : const Color(0xFFC98A00);
  return [
    for (final item in annotations)
      if (item.start < item.end)
        (
          start: item.start,
          end: item.end,
          backgroundColor: item.hasNote ? noteBg : highlightBg,
          underlineColor: item.hasNote ? underlineColor : null,
          recognizer: recognizers[item.noteId],
        ),
  ];
}

/// 从整本书的 [notes] 中提取属于 [chapterId] 且能在 [plainText] 上定位的划线与笔记。
List<ReaderAnnotation> resolveChapterAnnotations(
  List<Note> notes,
  int chapterId,
  String plainText,
) {
  if (notes.isEmpty || plainText.isEmpty) return const [];
  final chapterNotes = [
    for (final note in notes)
      if (note.chapterId == chapterId && note.type != 'bookmark') note,
  ];
  if (chapterNotes.isEmpty) return const [];
  chapterNotes.sort((a, b) {
    final createdCompare = a.createdAt.compareTo(b.createdAt);
    return createdCompare != 0 ? createdCompare : a.id.compareTo(b.id);
  });

  final resolved = <ReaderAnnotation>[];
  for (final note in chapterNotes) {
    final range = _resolveNoteRange(note, plainText);
    if (range == null) continue;
    final hasCommentary = note.content?.trim().isNotEmpty ?? false;
    resolved.add(
      ReaderAnnotation(
        noteId: note.id,
        start: range.$1,
        end: range.$2,
        hasNote: hasCommentary || note.type != 'highlight',
      ),
    );
  }
  return resolved;
}

(int, int)? _resolveNoteRange(Note note, String plainText) {
  final rawStart = note.positionStart;
  final rawEnd = note.positionEnd;
  final quote = note.selectedText?.trim();

  if (rawStart != null &&
      rawEnd != null &&
      rawStart >= 0 &&
      rawEnd > rawStart &&
      rawStart < plainText.length) {
    final clampedEnd = rawEnd > plainText.length ? plainText.length : rawEnd;
    if (quote != null &&
        quote.isNotEmpty &&
        plainText.substring(rawStart, clampedEnd) != quote) {
      final windowStart = (rawStart - 48).clamp(0, plainText.length).toInt();
      final nearby = plainText.indexOf(quote, windowStart);
      if (nearby >= 0 && (nearby - rawStart).abs() <= 48) {
        return (nearby, nearby + quote.length);
      }
    }
    return (rawStart, clampedEnd);
  }

  if (quote != null && quote.isNotEmpty) {
    final found = plainText.indexOf(quote);
    if (found >= 0) {
      return (found, found + quote.length);
    }
  }
  return null;
}

/// 复用并清理划线/笔记的手势识别器，避免每帧重新分配或遗漏释放。
void syncAnnotationRecognizers(
  Map<int, TapGestureRecognizer> cache,
  List<ReaderAnnotation> annotations,
  ValueChanged<int>? onAnnotationTap,
) {
  if (onAnnotationTap == null || annotations.isEmpty) {
    disposeAnnotationRecognizers(cache);
    return;
  }
  final activeIds = {for (final item in annotations) item.noteId};
  final staleIds = [
    for (final id in cache.keys)
      if (!activeIds.contains(id)) id,
  ];
  for (final id in staleIds) {
    cache.remove(id)?.dispose();
  }
  for (final item in annotations) {
    final recognizer = cache.putIfAbsent(item.noteId, TapGestureRecognizer.new);
    recognizer.onTap = () => onAnnotationTap(item.noteId);
  }
}

void disposeAnnotationRecognizers(Map<int, TapGestureRecognizer> cache) {
  for (final recognizer in cache.values) {
    recognizer.dispose();
  }
  cache.clear();
}

/// 把从全文偏移 [start] 开始的一串 [spans] 按 [annotations] 与 [layers] 切开、染上底色与下划线。
///
/// [spans] 必须是平铺的 [TextSpan]（不带 children），阅读器的正文块都是
/// 这样拼的。原有的样式和链接点击识别器保留优先；[layers]（听书/定位）盖在
/// [annotations]（用户划线/笔记）之上。
List<InlineSpan> applyHighlightLayers(
  List<InlineSpan> spans,
  int start,
  List<TextHighlightLayer> layers, {
  List<ReaderAnnotationStyleLayer> annotations = const [],
}) {
  if (layers.isEmpty && annotations.isEmpty) return spans;
  var length = 0;
  for (final span in spans) {
    if (span is TextSpan) length += span.text?.length ?? 0;
  }
  final end = start + length;
  final relevantLayers = [
    for (final layer in layers)
      if (layer.start < layer.end && layer.start < end && layer.end > start)
        layer,
  ];
  final relevantAnnotations = [
    for (final ann in annotations)
      if (ann.start < ann.end && ann.start < end && ann.end > start) ann,
  ];
  if (relevantLayers.isEmpty && relevantAnnotations.isEmpty) return spans;

  final cuts = <int>{start, end};
  for (final ann in relevantAnnotations) {
    cuts
      ..add(ann.start.clamp(start, end).toInt())
      ..add(ann.end.clamp(start, end).toInt());
  }
  for (final layer in relevantLayers) {
    cuts
      ..add(layer.start.clamp(start, end).toInt())
      ..add(layer.end.clamp(start, end).toInt());
  }
  final sortedCuts = cuts.toList()..sort();

  ({
    Color? backgroundColor,
    Color? underlineColor,
    GestureRecognizer? recognizer,
  }) overlayAt(int offset) {
    Color? backgroundColor;
    Color? underlineColor;
    GestureRecognizer? recognizer;
    for (final ann in relevantAnnotations) {
      if (ann.start <= offset && offset < ann.end) {
        backgroundColor = ann.backgroundColor;
        underlineColor = ann.underlineColor;
        recognizer = ann.recognizer;
      }
    }
    for (final layer in relevantLayers) {
      if (layer.start <= offset && offset < layer.end) {
        backgroundColor = layer.color;
      }
    }
    return (
      backgroundColor: backgroundColor,
      underlineColor: underlineColor,
      recognizer: recognizer,
    );
  }

  final result = <InlineSpan>[];
  var spanStart = start;
  var cutIndex = 0;
  for (final span in spans) {
    final text = span is TextSpan ? span.text ?? '' : '';
    if (span is! TextSpan || text.isEmpty) {
      result.add(span);
      continue;
    }
    final spanEnd = spanStart + text.length;
    var cursor = spanStart;
    while (cursor < spanEnd) {
      while (sortedCuts[cutIndex] <= cursor) {
        cutIndex++;
      }
      final next =
          sortedCuts[cutIndex] < spanEnd ? sortedCuts[cutIndex] : spanEnd;
      final overlay = overlayAt(cursor);
      final hasOverlay = overlay.backgroundColor != null ||
          overlay.underlineColor != null ||
          overlay.recognizer != null;
      if (!hasOverlay && cursor == spanStart && next == spanEnd) {
        result.add(span);
      } else {
        var style = span.style;
        final applyNoteUnderline =
            overlay.underlineColor != null && span.recognizer == null;
        if (overlay.backgroundColor != null || applyNoteUnderline) {
          final base = style ?? const TextStyle();
          style = base.copyWith(
            backgroundColor: overlay.backgroundColor ?? base.backgroundColor,
            decoration:
                applyNoteUnderline ? TextDecoration.underline : base.decoration,
            decorationColor: applyNoteUnderline
                ? overlay.underlineColor
                : base.decorationColor,
            decorationThickness:
                applyNoteUnderline ? 1.6 : base.decorationThickness,
          );
        }
        result.add(
          TextSpan(
            text: text.substring(cursor - spanStart, next - spanStart),
            style: style,
            recognizer: span.recognizer ?? overlay.recognizer,
          ),
        );
      }
      cursor = next;
    }
    spanStart = spanEnd;
  }
  return result;
}
