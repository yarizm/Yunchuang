import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/pages/reader/immersive_reader_shell.dart';
import 'package:yunchuang/pages/reader/reader_controller.dart';
import 'package:yunchuang/pages/reader/reader_toolbar.dart';
import 'package:yunchuang/services/screen_brightness_service.dart';

void main() {
  testWidgets('reader toolbar hide button hides navigation chrome',
      (tester) async {
    final controller = ReaderController(bookId: 42)
      ..chapterCount = 3
      ..setCurrentChapterIndex(1);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            padding: EdgeInsets.fromLTRB(12, 24, 16, 20),
          ),
          child: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              toolbarBuilder: () => ReaderToolbar(
                chapterTitle: 'Chapter 2',
                currentChapter: 1,
                totalChapters: 3,
                onHide: () => controller.setToolbarVisible(false),
              ),
              readerBody: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );

    expect(controller.toolbarVisible, isTrue);
    expect(find.byTooltip('收起导航栏'), findsOneWidget);

    await tester.tap(find.byTooltip('收起导航栏'));
    await tester.pumpAndSettle();

    expect(controller.toolbarVisible, isFalse);
  });

  testWidgets('reader content inset stays stable across toolbar toggles',
      (tester) async {
    final controller = ReaderController(bookId: 48)..chapterCount = 1;
    addTearDown(controller.dispose);
    var observedTopPadding = -1.0;
    var readerBodyBuilds = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            padding: EdgeInsets.only(top: 24),
          ),
          child: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              toolbarBuilder: () => const ReaderToolbar(
                chapterTitle: 'Chapter 1',
                currentChapter: 0,
                totalChapters: 1,
              ),
              readerBody: Builder(
                builder: (context) {
                  readerBodyBuilds++;
                  observedTopPadding = MediaQuery.paddingOf(context).top;
                  return const SizedBox.expand();
                },
              ),
            ),
          ),
        ),
      ),
    );

    // 正文只保留系统安全区；顶部工具栏是悬浮层，不再强制占 84px。
    expect(observedTopPadding, 24);
    final buildsAfterFirstFrame = readerBodyBuilds;

    // 隐藏工具栏不得改变正文的顶部预留：padding 抖动会让滚动模式瞬间跳位，
    // 并触发分页模式重排整章。
    controller.setToolbarVisible(false);
    await tester.pump();

    expect(observedTopPadding, 24);
    expect(readerBodyBuilds, buildsAfterFirstFrame);

    controller.setToolbarVisible(true);
    await tester.pump();

    expect(observedTopPadding, 24);
    expect(readerBodyBuilds, buildsAfterFirstFrame);
  });

  testWidgets('tapping reader body outside chrome hides navigation chrome',
      (tester) async {
    final controller = ReaderController(bookId: 43)
      ..chapterCount = 3
      ..setCurrentChapterIndex(1);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            padding: EdgeInsets.fromLTRB(12, 24, 16, 20),
          ),
          child: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              toolbarBuilder: () => ReaderToolbar(
                chapterTitle: 'Chapter 2',
                currentChapter: 1,
                totalChapters: 3,
                onHide: () => controller.setToolbarVisible(false),
              ),
              readerBody: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );

    expect(controller.toolbarVisible, isTrue);

    await tester.tapAt(const Offset(200, 400));
    await tester.pumpAndSettle();

    expect(controller.toolbarVisible, isFalse);
  });

  testWidgets('short tapping reader body restores hidden navigation chrome',
      (tester) async {
    final controller = ReaderController(bookId: 44)
      ..chapterCount = 3
      ..setCurrentChapterIndex(1)
      ..setToolbarVisible(false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            padding: EdgeInsets.fromLTRB(12, 24, 16, 20),
          ),
          child: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              toolbarBuilder: () => const ReaderToolbar(
                chapterTitle: 'Chapter 2',
                currentChapter: 1,
                totalChapters: 3,
              ),
              readerBody: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );

    expect(controller.toolbarVisible, isFalse);

    final longPress = await tester.startGesture(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 600));
    await longPress.up();
    await tester.pumpAndSettle();

    expect(controller.toolbarVisible, isFalse);

    await tester.tapAt(const Offset(200, 400));
    await tester.pumpAndSettle();

    expect(controller.toolbarVisible, isTrue);
  });

  testWidgets('reader tap exclusion does not restore hidden navigation chrome',
      (tester) async {
    final controller = ReaderController(bookId: 45)
      ..chapterCount = 3
      ..setCurrentChapterIndex(1)
      ..setToolbarVisible(false);
    final excludedKey = GlobalKey();
    var buttonTaps = 0;
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(
            size: Size(400, 800),
            padding: EdgeInsets.fromLTRB(12, 24, 16, 20),
          ),
          child: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              readerTapExclusionKeys: [excludedKey],
              toolbarBuilder: () => const ReaderToolbar(
                chapterTitle: 'Chapter 2',
                currentChapter: 1,
                totalChapters: 3,
              ),
              readerBody: Stack(
                children: [
                  const SizedBox.expand(),
                  Center(
                    child: ElevatedButton(
                      key: excludedKey,
                      onPressed: () => buttonTaps++,
                      child: const Text('excluded'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );

    expect(controller.toolbarVisible, isFalse);

    await tester.tap(find.text('excluded'));
    await tester.pumpAndSettle();

    expect(buttonTaps, 1);
    expect(controller.toolbarVisible, isFalse);

    await tester.tapAt(const Offset(200, 320));
    await tester.pumpAndSettle();

    expect(controller.toolbarVisible, isTrue);
  });

  testWidgets('left edge gesture adjusts and restores reading brightness',
      (tester) async {
    final controller = ReaderController(bookId: 46)
      ..chapterCount = 3
      ..setCurrentChapterIndex(1)
      ..setToolbarVisible(false);
    final brightness = _FakeBrightnessController(current: 0.4);
    double? savedBrightness;
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 800)),
          child: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              readingBrightness: 0.4,
              brightnessGestureEnabled: true,
              brightnessController: brightness,
              onBrightnessChanged: (value) => savedBrightness = value,
              toolbarBuilder: () => const ReaderToolbar(
                chapterTitle: 'Chapter 2',
                currentChapter: 1,
                totalChapters: 3,
              ),
              readerBody: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('brightness-gesture-zone')), findsOneWidget);
    expect(brightness.values, contains(0.4));

    await tester.drag(
      find.byKey(const Key('brightness-gesture-zone')),
      const Offset(0, -240),
    );
    await tester.pump();

    expect(savedBrightness, isNotNull);
    expect(savedBrightness!, greaterThan(0.4));
    expect(brightness.values.last, closeTo(savedBrightness!, 0.001));
    expect(controller.toolbarVisible, isFalse);

    await tester.pumpWidget(const MaterialApp(home: SizedBox()));
    await tester.pump();
    expect(brightness.resetCount, greaterThan(0));
  });

  testWidgets('line focus dims surrounding text without blocking reader taps',
      (tester) async {
    final controller = ReaderController(bookId: 47)
      ..chapterCount = 3
      ..setCurrentChapterIndex(1)
      ..setToolbarVisible(false);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 800)),
          child: Scaffold(
            body: ImmersiveReaderShell(
              controller: controller,
              lineFocusEnabled: true,
              lineFocusLineCount: 3,
              lineFocusLineHeight: 30,
              lineFocusDimAmount: 0.4,
              toolbarBuilder: () => const ReaderToolbar(
                chapterTitle: 'Chapter 2',
                currentChapter: 1,
                totalChapters: 3,
              ),
              readerBody: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('line-focus-overlay')), findsOneWidget);
    expect(find.byKey(const Key('line-focus-top-dim')), findsOneWidget);
    expect(find.byKey(const Key('line-focus-bottom-dim')), findsOneWidget);

    await tester.tapAt(const Offset(200, 400));
    await tester.pumpAndSettle();
    expect(controller.toolbarVisible, isTrue);
  });

  testWidgets('expanded reader toolbar exposes location history actions',
      (tester) async {
    var backCount = 0;
    var forwardCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 800)),
          child: Scaffold(
            body: ReaderToolbar(
              chapterTitle: 'Chapter 2',
              currentChapter: 1,
              totalChapters: 3,
              isExpanded: true,
              onHistoryBack: () => backCount++,
              onHistoryForward: () => forwardCount++,
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('返回上一位置'));
    await tester.tap(find.byTooltip('前进到下一位置'));
    await tester.pump();

    expect(backCount, 1);
    expect(forwardCount, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('expanded toolbar shows enabled translation in a 2 by 4 layout',
      (tester) async {
    tester.view.physicalSize = const Size(393, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    var translationTaps = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ReaderToolbar(
            chapterTitle: '章节标题',
            currentChapter: 0,
            totalChapters: 2,
            isExpanded: true,
            translationEnabled: true,
            onTranslation: () => translationTaps++,
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('reader-translation-tool')), findsOneWidget);
    expect(find.byTooltip('翻译（已启用）'), findsOneWidget);
    expect(find.text('后退'), findsOneWidget);
    expect(find.text('前进'), findsOneWidget);
    expect(find.text('目录'), findsOneWidget);
    expect(find.text('AI'), findsOneWidget);
    expect(find.text('翻译'), findsOneWidget);
    expect(find.text('朗读'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);

    await tester.tap(find.byKey(const Key('reader-translation-tool')));
    await tester.pump();

    expect(translationTaps, 1);
    expect(tester.takeException(), isNull);
  });

  for (final scenario in const [
    (
      name: 'desktop expanded long title',
      padding: EdgeInsets.zero,
      expanded: true,
    ),
    (
      name: 'mobile inset compact title',
      padding: EdgeInsets.only(top: 44, bottom: 34),
      expanded: false,
    ),
    (
      name: 'mobile inset expanded long title',
      padding: EdgeInsets.only(top: 44, bottom: 34),
      expanded: true,
    ),
  ]) {
    testWidgets('opaque chrome surfaces contain labels (${scenario.name})',
        (tester) async {
      final controller = ReaderController(bookId: 49)
        ..chapterCount = 30
        ..setCurrentChapterIndex(23)
        ..setToolbarVisible(true)
        ..setToolbarExpanded(scenario.expanded);
      addTearDown(controller.dispose);
      const longTitle = '第二十四回 醉金刚轻财尚义侠 痴女儿遗帕惹相思';

      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(
              size: const Size(440, 940),
              padding: scenario.padding,
            ),
            child: Scaffold(
              body: ImmersiveReaderShell(
                controller: controller,
                toolbarBuilder: () => ReaderToolbar(
                  chapterTitle: longTitle,
                  currentChapter: 23,
                  totalChapters: 30,
                  isExpanded: scenario.expanded,
                ),
                readerBody: const SizedBox.expand(),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final titleRect = tester.getRect(find.text(longTitle));
      final subtitleRect = tester.getRect(find.text('第 24 章 / 共 30 章'));
      expect(subtitleRect.top, greaterThanOrEqualTo(titleRect.bottom));

      final topSurfaceFinder =
          find.byKey(const Key('reader-top-chrome-surface'));
      final topSurface = tester.widget<ColoredBox>(topSurfaceFinder);
      expect(topSurface.color.a, 1.0);
      final topSurfaceRect = tester.getRect(topSurfaceFinder);
      expect(titleRect.top, greaterThanOrEqualTo(topSurfaceRect.top));
      expect(subtitleRect.bottom, lessThanOrEqualTo(topSurfaceRect.bottom));

      final bottomSurfaceFinder =
          find.byKey(const Key('reader-bottom-chrome-surface'));
      final bottomSurface = tester.widget<ColoredBox>(bottomSurfaceFinder);
      expect(bottomSurface.color.a, 1.0);
      final bottomSurfaceRect = tester.getRect(bottomSurfaceFinder);
      final settingsRect = tester.getRect(find.text('设置'));
      expect(settingsRect.top, greaterThanOrEqualTo(bottomSurfaceRect.top));
      expect(settingsRect.bottom, lessThanOrEqualTo(bottomSurfaceRect.bottom));

      final footerOpacityFinder =
          find.byKey(const Key('reader-footer-opacity'));
      expect(
        tester.widget<AnimatedOpacity>(footerOpacityFinder).opacity,
        0.0,
      );

      // 收起工具栏后页脚显示，且实底容器完整包含文字与进度条。
      controller.setToolbarVisible(false);
      await tester.pumpAndSettle();
      expect(
        tester.widget<AnimatedOpacity>(footerOpacityFinder).opacity,
        1.0,
      );

      final footerSurfaceFinder =
          find.byKey(const Key('reader-footer-surface'));
      final footerSurface = tester.widget<ColoredBox>(footerSurfaceFinder);
      expect(footerSurface.color.a, 1.0);
      final footerSurfaceRect = tester.getRect(footerSurfaceFinder);
      final footerLabelRect = tester.getRect(find.text('第 24 / 30 章'));
      expect(footerLabelRect.top, greaterThanOrEqualTo(footerSurfaceRect.top));
      expect(
          footerLabelRect.bottom, lessThanOrEqualTo(footerSurfaceRect.bottom));
      final progressRect = tester.getRect(
        find.descendant(
          of: footerSurfaceFinder,
          matching: find.byType(LinearProgressIndicator),
        ),
      );
      expect(progressRect.bottom, lessThanOrEqualTo(footerSurfaceRect.bottom));
    });
  }
}

class _FakeBrightnessController implements ReaderBrightnessController {
  double current;
  int resetCount = 0;
  final List<double> values = [];

  _FakeBrightnessController({required this.current});

  @override
  Future<double> getCurrentBrightness() async => current;

  @override
  Future<void> resetBrightness() async {
    resetCount++;
  }

  @override
  Future<void> setBrightness(double value) async {
    current = value;
    values.add(value);
  }
}
