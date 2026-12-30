import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/typography/chinese_typography.dart';
import 'package:yunchuang/typography/line_box.dart';

String _joinPlainText(List<InlineSpan> spans) =>
    TextSpan(children: spans).toPlainText();

void main() {
  group('ChineseTypography.applyPunctuationCompression', () {
    test('压缩连续中文标点且保持纯文本长度 1:1 不变', () {
      const text = '他说：“你好。”然后走进了《藏书塔》。';
      final compressed = ChineseTypography.applyPunctuationCompression(
        const [TextSpan(text: text)],
        fontSize: 20,
      );

      expect(_joinPlainText(compressed), text);
      // ：“  。”  》。（以及 ： 后跟 “）应被施加负 letterSpacing
      final compressedChars = [
        for (final span in compressed)
          if (span is TextSpan && (span.style?.letterSpacing ?? 0) < 0)
            span.text,
      ];
      expect(compressedChars, containsAll(['：', '。', '》']));
    });

    test('跨 TextSpan 边界的相邻标点同样生效且保留原样式', () {
      const firstStyle = TextStyle(color: Color(0xFF112233), fontSize: 18);
      const secondStyle = TextStyle(color: Color(0xFF445566), fontSize: 18);
      const spans = [
        TextSpan(text: '你好。', style: firstStyle),
        TextSpan(text: '”他说', style: secondStyle),
      ];

      final compressed = ChineseTypography.applyPunctuationCompression(
        spans,
        fontSize: 18,
      );

      expect(_joinPlainText(compressed), '你好。”他说');
      final periodSpan = compressed
          .whereType<TextSpan>()
          .firstWhere((s) => s.text == '。');
      expect(periodSpan.style?.color, const Color(0xFF112233));
      expect(periodSpan.style?.letterSpacing, lessThan(0));
    });

    test('无连续标点时直接返回原 span 列表', () {
      const input = [TextSpan(text: '今天天气真好，适合读书。')];
      final result = ChineseTypography.applyPunctuationCompression(
        input,
        fontSize: 18,
      );
      expect(identical(result, input), isTrue);
    });
  });

  group('ChineseTypography.applyKinsokuLineRules', () {
    test('修正行首禁则：将上一行末字推出到行首标点前', () {
      const text = '窗外下着细雨。她推开门';
      // 模拟第 0 行在「雨」后断行，导致「。」落在第 1 行行首
      const raw = [
        LineBox(start: 0, end: 6, height: 24),
        LineBox(start: 6, end: text.length, height: 24, hardBreak: true),
      ];

      final fixed = ChineseTypography.applyKinsokuLineRules(text, raw);
      expect(text.substring(fixed[0].start, fixed[0].end), '窗外下着细');
      expect(text.substring(fixed[1].start, fixed[1].end), '雨。她推开门');
    });

    test('修正行尾禁则：将行尾前引号推入下一行开头', () {
      const text = '她低声说：「天快亮了」';
      // 模拟「「」落在第 0 行行尾
      const raw = [
        LineBox(start: 0, end: 6, height: 24),
        LineBox(start: 6, end: text.length, height: 24, hardBreak: true),
      ];

      final fixed = ChineseTypography.applyKinsokuLineRules(text, raw);
      expect(text.substring(fixed[0].start, fixed[0].end), '她低声说：');
      expect(text.substring(fixed[1].start, fixed[1].end), '「天快亮了」');
    });

    test('遇到硬换行时不跨段借字', () {
      const text = '第一段「\n。第二段';
      const raw = [
        LineBox(start: 0, end: 4, height: 24, hardBreak: true),
        LineBox(start: 5, end: text.length, height: 24, hardBreak: true),
      ];
      final fixed = ChineseTypography.applyKinsokuLineRules(text, raw);
      expect(fixed, raw);
    });
  });
}
