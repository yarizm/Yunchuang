import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/pages/reader/immersive_reader_shell.dart';
import 'package:yunchuang/pages/reader/paged_reader.dart';
import 'package:yunchuang/pages/reader/reader_controller.dart';

void main() {
  testWidgets('PagedReader 在宽屏 auto 模式下启用双栏对开页并按对开翻页', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1100, 760);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = PagedReaderController();
    final longText = List.generate(
      40,
      (i) => '这是第 ${i + 1} 段用于验证宽屏双栏分页对开效果的中文正文内容，包含足够多的字符以确保能够分成多栏展示。',
    ).join('\n');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PagedReader(
            controller: controller,
            content: longText,
            chapterTitle: '第一章 宽屏双栏',
            twoColumnMode: 'auto',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('paged-two-column-spread-0')), findsOneWidget);
    expect(find.textContaining('1–2 /'), findsOneWidget);

    // 翻下一页应整组翻过两栏，变为 3–4
    controller.turnNextPage();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('paged-two-column-spread-1')), findsOneWidget);
    expect(find.textContaining('3–4 /'), findsOneWidget);
  });

  testWidgets('PagedReader 在窄屏 auto 模式下自动保持单栏', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 760);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final longText = List.generate(
      25,
      (i) => '窄屏自动回退单栏阅读测试段落 ${i + 1}，保证在手机上不会挤成过窄的两栏。',
    ).join('\n');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PagedReader(
            content: longText,
            twoColumnMode: 'auto',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('paged-two-column-spread-0')), findsNothing);
    expect(find.textContaining('1 /'), findsOneWidget);
  });

  testWidgets('ImmersiveReaderShell 支持单手与上下两种自定义点击热区模式', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var prevCount = 0;
    var nextCount = 0;
    final readerController = ReaderController(bookId: 1)
      ..setToolbarVisible(false);
    addTearDown(readerController.dispose);

    Widget buildShell(String tapZoneMode) {
      return MaterialApp(
        home: Scaffold(
          body: ImmersiveReaderShell(
            controller: readerController,
            tapZoneMode: tapZoneMode,
            onTapLeftZone: () => prevCount++,
            onTapRightZone: () => nextCount++,
            toolbarBuilder: () => const SizedBox.shrink(),
            readerBody: const SizedBox.expand(),
          ),
        ),
      );
    }

    // 1. 单手模式：左侧中下区也触发下一页，顶部区触发上一页，正中呼出工具栏
    await tester.pumpWidget(buildShell('oneHandNext'));
    await tester.tapAt(const Offset(40, 420));
    await tester.pump();
    expect(nextCount, 1);
    expect(prevCount, 0);

    await tester.tapAt(const Offset(200, 120));
    await tester.pump();
    expect(prevCount, 1);

    await tester.tapAt(const Offset(200, 400));
    await tester.pump();
    expect(readerController.toolbarVisible, isTrue);

    // 收起工具栏后测试上下模式
    readerController.setToolbarVisible(false);
    await tester.pump();
    prevCount = 0;
    nextCount = 0;

    await tester.pumpWidget(buildShell('vertical'));
    await tester.tapAt(const Offset(200, 160));
    await tester.pump();
    expect(prevCount, 1);

    await tester.tapAt(const Offset(200, 680));
    await tester.pump();
    expect(nextCount, 1);
  });

  testWidgets('双栏翻页缩窄至单栏时不折半丢失进度，且双栏末页上报最后一栏索引', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1100, 760);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = PagedReaderController();
    final longText = List.generate(
      40,
      (i) => '这是第 ${i + 1} 段用于测试双栏缩窄与末页汇报的中文正文内容，每段保持足够长度以便稳定产生多组对开页。',
    ).join('\n');

    var totalColumns = 0;
    var reportedPageIndex = -1;
    var latestPosition = 0.0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: PagedReader(
            controller: controller,
            content: longText,
            chapterTitle: '第一章 双栏进度',
            twoColumnMode: 'auto',
            onPaginated: (starts) => totalColumns = starts.length,
            onPageChanged: (idx) => reportedPageIndex = idx,
            onPositionChanged: (pos) => latestPosition = pos,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(totalColumns, greaterThanOrEqualTo(4));
    // 翻到第 2 组对开页（3–4 栏）
    controller.turnNextPage();
    await tester.pumpAndSettle();
    final posBeforeResize = latestPosition;
    expect(posBeforeResize, greaterThan(0.25));

    // 缩窄视口自动回退单栏：阅读进度应保持在原锚点附近，不得折半跳回前面
    tester.view.physicalSize = const Size(420, 760);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('paged-two-column-spread-0')), findsNothing);
    expect(
      (latestPosition - posBeforeResize).abs(),
      lessThan(0.18),
    );

    // 再次拉宽至双栏并翻到最后一个对开页，验证 onPageChanged 上报末栏索引 totalColumns - 1
    tester.view.physicalSize = const Size(1100, 760);
    await tester.pumpAndSettle();
    for (var i = 0; i < 20; i++) {
      controller.turnNextPage();
      await tester.pumpAndSettle();
    }
    expect(reportedPageIndex, totalColumns - 1);
  });

  testWidgets('开启左侧亮度滑动区时，轻点最左 32px 区域仍正常触发翻页热区且只触发一次',
      (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var prevCount = 0;
    var nextCount = 0;
    final readerController = ReaderController(bookId: 1)
      ..setToolbarVisible(false);
    addTearDown(readerController.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ImmersiveReaderShell(
            controller: readerController,
            brightnessGestureEnabled: true,
            tapZoneMode: 'oneHandNext',
            onTapLeftZone: () => prevCount++,
            onTapRightZone: () => nextCount++,
            toolbarBuilder: () => const SizedBox.shrink(),
            readerBody: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('brightness-gesture-zone')), findsOneWidget);
    // 轻点 x=12（处于 32px 亮度区内部、单手模式下应翻下一页）
    await tester.tapAt(const Offset(12, 420));
    await tester.pump();
    expect(nextCount, 1);
    expect(prevCount, 0);
  });
}
