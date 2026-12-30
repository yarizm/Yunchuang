import 'package:flutter/painting.dart';

import 'line_box.dart';

/// 中文排版标点分类与精修工具（标点挤压 + 避头尾禁则）。
///
/// 标点挤压仅通过为相邻全角标点施加负 `letterSpacing` 实现，**不增删任何字符**，
/// 因此全文字符偏移、选区、四色划线、听书跟读与书签坐标全部 1:1 保持不变。
class ChineseTypography {
  const ChineseTypography._();

  /// 行尾禁则（前括号/前引号，全角字框左半留白）。
  static const String openingPunctuation = '「『（《〈【〔｛“‘';

  /// 行首禁则（后括号/后引号，全角字框右半留白）。
  static const String closingPunctuation = '」』）》〉】〕｝”’';

  /// 行首禁则（句末与停顿标点，全角字框右半留白）。
  static const String endingPunctuation = '，。、；：！？';

  /// 额外行首禁则字符（连续标点如省略号、破折号半截不应单独出现在行首）。
  static const String extraLineStartProhibited = '…—·．';

  static bool isOpening(int codeUnit) =>
      openingPunctuation.contains(String.fromCharCode(codeUnit));

  static bool isClosing(int codeUnit) =>
      closingPunctuation.contains(String.fromCharCode(codeUnit));

  static bool isEnding(int codeUnit) =>
      endingPunctuation.contains(String.fromCharCode(codeUnit));

  static bool isLineStartProhibited(int codeUnit) =>
      isClosing(codeUnit) ||
      isEnding(codeUnit) ||
      extraLineStartProhibited.contains(String.fromCharCode(codeUnit));

  static bool isLineEndProhibited(int codeUnit) => isOpening(codeUnit);

  /// 判断前一个标点 [current] 与紧随其后的 [next] 之间应施加的挤压比例（相对于字号）。
  ///
  /// 返回 0 表示不挤压；返回值大于 0 时会从 `letterSpacing` 中减去 `fontSize * ratio`。
  static double compressionRatio(int current, int next) {
    final currRightEmpty = isClosing(current) || isEnding(current);
    final nextRightEmpty = isClosing(next) || isEnding(next);
    final currOpening = isOpening(current);
    final nextOpening = isOpening(next);

    // 例如：。”  ）、  》：  ，『  。《
    if (currRightEmpty && (nextRightEmpty || nextOpening)) {
      return 0.40;
    }
    // 例如：（「  《“
    if (currOpening && nextOpening) {
      return 0.35;
    }
    return 0.0;
  }

  /// 对平铺 [TextSpan] 列表应用连续中文标点挤压。
  ///
  /// 跨 [TextSpan] 边界（例如划线切分点恰好落在 `。` 与 `”` 之间）同样生效，
  /// 且输出的所有 `TextSpan` 拼接后与输入纯文本完全一致。
  static List<InlineSpan> applyPunctuationCompression(
    List<InlineSpan> spans, {
    required double fontSize,
    double baseLetterSpacing = 0.0,
  }) {
    if (spans.isEmpty || fontSize <= 0) return spans;

    // 预提取各平铺 TextSpan 的首字符，便于跨 span 边界预读下一个字符。
    final nextFirstChar = List<int?>.filled(spans.length, null);
    int? upcoming;
    for (var i = spans.length - 1; i >= 0; i--) {
      nextFirstChar[i] = upcoming;
      final span = spans[i];
      if (span is TextSpan) {
        final text = span.text;
        if (text != null && text.isNotEmpty) {
          upcoming = text.codeUnitAt(0);
        } else {
          upcoming = null;
        }
      } else {
        upcoming = null;
      }
    }

    var changed = false;
    final output = <InlineSpan>[];

    for (var i = 0; i < spans.length; i++) {
      final span = spans[i];
      if (span is! TextSpan ||
          span.text == null ||
          span.text!.isEmpty ||
          (span.children != null && span.children!.isNotEmpty)) {
        output.add(span);
        continue;
      }

      final text = span.text!;
      final spanBaseStyle = span.style;
      final effectiveFontSize = spanBaseStyle?.fontSize ?? fontSize;
      final effectiveLetterSpacing =
          spanBaseStyle?.letterSpacing ?? baseLetterSpacing;

      var segmentStart = 0;
      for (var j = 0; j < text.length; j++) {
        final curr = text.codeUnitAt(j);
        final next =
            (j + 1 < text.length) ? text.codeUnitAt(j + 1) : nextFirstChar[i];
        if (next == null) continue;

        final ratio = compressionRatio(curr, next);
        if (ratio <= 0) continue;

        changed = true;
        if (j > segmentStart) {
          output.add(
            TextSpan(
              text: text.substring(segmentStart, j),
              style: spanBaseStyle,
              recognizer: span.recognizer,
            ),
          );
        }
        final compressedStyle = (spanBaseStyle ?? const TextStyle()).copyWith(
          letterSpacing: effectiveLetterSpacing - effectiveFontSize * ratio,
        );
        output.add(
          TextSpan(
            text: text.substring(j, j + 1),
            style: compressedStyle,
            recognizer: span.recognizer,
          ),
        );
        segmentStart = j + 1;
      }

      if (segmentStart == 0) {
        output.add(span);
      } else if (segmentStart < text.length) {
        output.add(
          TextSpan(
            text: text.substring(segmentStart),
            style: spanBaseStyle,
            recognizer: span.recognizer,
          ),
        );
      }
    }

    return changed ? output : spans;
  }

  /// 对排版产生的行盒序列执行中文避头尾禁则修正。
  ///
  /// - 行首禁则：若某行以禁止出现在行首的标点开头，且上一行不是硬换行且长度 > 1，
  ///   将上一行末尾字符「推出」到本行开头，避免句号/逗号/后引号孤悬行首。
  /// - 行尾禁则：若某行以禁止出现在行尾的前括号/前引号结尾，且非硬换行、长度 > 1，
  ///   将该标点推入下一行开头。
  ///
  /// 所有行盒区间仍保持单调且不重叠，总字符覆盖与原序列完全一致。
  static List<LineBox> applyKinsokuLineRules(String text, List<LineBox> lines) {
    if (lines.length < 2 || text.isEmpty) return lines;

    final mutable = List<LineBox>.of(lines);

    for (var i = 0; i < mutable.length - 1; i++) {
      final curr = mutable[i];
      final next = mutable[i + 1];
      if (curr.hardBreak) continue;
      if (curr.end != next.start) continue;
      if (curr.start < 0 ||
          curr.end > text.length ||
          next.start < 0 ||
          next.end > text.length) {
        continue;
      }
      if (curr.length <= 1 || next.length <= 0) continue;

      final currLast = text.codeUnitAt(curr.end - 1);
      final nextFirst = text.codeUnitAt(next.start);

      // 1. 行尾禁则：前括号/前引号不应悬在行尾
      if (isLineEndProhibited(currLast)) {
        mutable[i] = LineBox(
          start: curr.start,
          end: curr.end - 1,
          height: curr.height,
          hardBreak: curr.hardBreak,
        );
        mutable[i + 1] = LineBox(
          start: next.start - 1,
          end: next.end,
          height: next.height,
          hardBreak: next.hardBreak,
        );
        continue;
      }

      // 2. 行首禁则：句读/后括号/后引号不应落在行首
      if (isLineStartProhibited(nextFirst)) {
        // 避免把行尾禁则标点又暴露在上一行末尾，最多回退 2 个字符。
        var shift = 1;
        if (curr.length > 2 &&
            isLineEndProhibited(text.codeUnitAt(curr.end - 2))) {
          shift = 2;
        }
        if (curr.length > shift) {
          mutable[i] = LineBox(
            start: curr.start,
            end: curr.end - shift,
            height: curr.height,
            hardBreak: curr.hardBreak,
          );
          mutable[i + 1] = LineBox(
            start: next.start - shift,
            end: next.end,
            height: next.height,
            hardBreak: next.hardBreak,
          );
        }
      }
    }

    return mutable;
  }
}
