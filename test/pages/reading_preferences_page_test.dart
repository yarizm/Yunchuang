import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/pages/settings/reading_preferences.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('theme selector stays horizontal on a narrow phone viewport',
      (tester) async {
    tester.view.physicalSize = const Size(393, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: const MaterialApp(
          home: ReadingPreferencesPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('日间'), findsNothing);
    expect(find.text('护眼'), findsNothing);
    expect(find.text('夜间'), findsNothing);
    expect(find.text('跟随系统'), findsNothing);
    expect(find.byTooltip('日间主题'), findsOneWidget);
    expect(find.byTooltip('护眼主题'), findsOneWidget);
    expect(find.byTooltip('夜间主题'), findsOneWidget);
    expect(find.byTooltip('跟随系统'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('updates two-column, tap-zone, punctuation, volume-key, footer, and opens global cleanup sheet',
      (tester) async {
    tester.view.physicalSize = const Size(520, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();

    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(preferences),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: ReadingPreferencesPage()),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = find.byType(Scrollable).first;

    await tester.scrollUntilVisible(
      find.byKey(const Key('reading-prefs-two-column-mode')),
      300,
      scrollable: scrollable,
    );
    await tester.tap(find.text('宽屏双栏'));
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).twoColumnMode, 'auto');

    await tester.tap(find.byKey(const Key('reading-prefs-chinese-punctuation')));
    await tester.pumpAndSettle();
    expect(
      container.read(preferencesProvider).chinesePunctuationOptimization,
      isFalse,
    );

    await tester.scrollUntilVisible(
      find.byKey(const Key('reading-prefs-tap-zone-mode')),
      300,
      scrollable: scrollable,
    );
    await tester.tap(find.text('单手'));
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).tapZoneMode, 'oneHandNext');

    await tester.scrollUntilVisible(
      find.byKey(const Key('reading-prefs-volume-key-turn-page')),
      300,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const Key('reading-prefs-volume-key-turn-page')));
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).volumeKeyTurnPage, isTrue);

    await tester.scrollUntilVisible(
      find.byKey(const Key('reading-prefs-global-cleanup')),
      300,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const Key('reading-prefs-global-cleanup')));
    await tester.pumpAndSettle();
    expect(find.text('文本净化与听书纠音'), findsOneWidget);
  });

  testWidgets('hides Android-only volume-key page-turn switch on Windows',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.physicalSize = const Size(520, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
        ],
        child: const MaterialApp(home: ReadingPreferencesPage()),
      ),
    );
    await tester.pumpAndSettle();

    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.byKey(const Key('reading-prefs-tap-to-turn-page')),
      300,
      scrollable: scrollable,
    );
    expect(
      find.byKey(const Key('reading-prefs-volume-key-turn-page')),
      findsNothing,
    );
  });
}
