import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/pages/reader/auto_scroll_bar.dart';
import 'package:yunchuang/pages/reader/immersive_reader_shell.dart';
import 'package:yunchuang/pages/reader/reader_controller.dart';
import 'package:yunchuang/services/device_status_service.dart';
import 'package:yunchuang/services/screen_brightness_service.dart';

class _FakeBrightness implements ReaderBrightnessController {
  @override
  Future<double> getCurrentBrightness() async => 0.5;
  @override
  Future<void> resetBrightness() async {}
  @override
  Future<void> setBrightness(double value) async {}
}

class _FakeDeviceStatus implements ReaderDeviceStatusProvider {
  final int? level;
  const _FakeDeviceStatus(this.level);

  @override
  Future<int?> getBatteryLevel() async => level;
}

void main() {
  testWidgets('ImmersiveReaderShell 按配置展示时间、电量与本章余量', (tester) async {
    final controller = ReaderController(bookId: 1)
      ..chapterCount = 10
      ..setCurrentChapterIndex(2)
      ..setScrollPosition(0.5);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ImmersiveReaderShell(
            controller: controller,
            brightnessController: _FakeBrightness(),
            deviceStatusProvider: const _FakeDeviceStatus(84),
            clock: () => DateTime(2026, 12, 30, 9, 7, 10),
            footerShowTime: true,
            footerShowBattery: true,
            footerShowRemaining: true,
            footerRemainingLabel: '本章余 3 页',
            toolbarBuilder: () => const SizedBox.shrink(),
            readerBody: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('第 3 / 10 章'), findsOneWidget);
    expect(find.text('本章余 3 页'), findsOneWidget);
    expect(find.text('09:07'), findsOneWidget);
    expect(find.text('84%'), findsOneWidget);
  });

  testWidgets('ImmersiveReaderShell 关闭页脚增强项后只保留章节与进度', (tester) async {
    final controller = ReaderController(bookId: 1)
      ..chapterCount = 5
      ..setCurrentChapterIndex(0);
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ImmersiveReaderShell(
            controller: controller,
            brightnessController: _FakeBrightness(),
            deviceStatusProvider: const _FakeDeviceStatus(75),
            clock: () => DateTime(2026, 12, 30, 21, 15, 0),
            footerShowTime: false,
            footerShowBattery: false,
            footerShowRemaining: false,
            footerRemainingLabel: '本章余 2 页',
            toolbarBuilder: () => const SizedBox.shrink(),
            readerBody: const SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('第 1 / 5 章'), findsOneWidget);
    expect(find.text('本章余 2 页'), findsNothing);
    expect(find.text('21:15'), findsNothing);
    expect(find.text('75%'), findsNothing);
  });

  testWidgets('ReaderAutoScrollBar 支持暂停、加减速与退出', (tester) async {
    var paused = false;
    var speed = 48.0;
    var stopped = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) {
              return ReaderAutoScrollBar(
                isPaused: paused,
                isPagedMode: false,
                speed: speed,
                onTogglePause: () => setState(() => paused = !paused),
                onSpeedChanged: (v) => setState(() => speed = v),
                onStop: () => setState(() => stopped = true),
              );
            },
          ),
        ),
      ),
    );

    expect(find.text('48 px/s'), findsOneWidget);
    await tester.tap(find.byKey(const Key('auto-scroll-faster')));
    await tester.pump();
    expect(find.text('56 px/s'), findsOneWidget);

    await tester.tap(find.byKey(const Key('auto-scroll-toggle-pause')));
    await tester.pump();
    expect(paused, isTrue);

    await tester.tap(find.byKey(const Key('auto-scroll-stop')));
    await tester.pump();
    expect(stopped, isTrue);
  });
}
