import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/widgets/quote_card_sheet.dart';

void main() {
  testWidgets('QuoteCardSheet 正确渲染书摘卡片并支持切换风格与显隐批注/章节', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: QuoteCardSheet(
            quote: '月色落在旧书页上，像一层薄薄的雪。',
            commentary: '这一句的留白节奏非常克制。',
            bookTitle: '藏书塔',
            author: '墨客',
            chapterTitle: '第一章 长桌',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('月色落在旧书页上，像一层薄薄的雪。'), findsOneWidget);
    expect(find.text('这一句的留白节奏非常克制。'), findsOneWidget);
    expect(find.text('《藏书塔》'), findsOneWidget);
    expect(find.text('墨客 · 第一章 长桌'), findsOneWidget);

    // 切换纸张风格
    await tester.tap(find.byKey(const ValueKey('quote-theme-inkNight')));
    await tester.pumpAndSettle();

    // 隐藏批注与章节名
    await tester.tap(find.byKey(const Key('quote-toggle-commentary')));
    await tester.tap(find.byKey(const Key('quote-toggle-chapter')));
    await tester.pumpAndSettle();

    expect(find.text('这一句的留白节奏非常克制。'), findsNothing);
    expect(find.text('墨客'), findsOneWidget);
    expect(find.text('墨客 · 第一章 长桌'), findsNothing);
  });
}
