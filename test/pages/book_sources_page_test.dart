import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/models/book_source.dart';
import 'package:yunchuang/pages/settings/book_sources_page.dart';
import 'package:yunchuang/providers/book_source_provider.dart';
import 'package:yunchuang/providers/preferences_provider.dart';

void main() {
  testWidgets('BookSourcesPage 支持展示多种书源并添加新书源', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
        ],
        child: const MaterialApp(home: BookSourcesPage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('还没有配置在线书源'), findsOneWidget);

    await tester.tap(find.byKey(const Key('book-sources-add-button')));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('source-editor-url')),
      'https://notes.example.com',
    );
    await tester.enterText(
      find.byKey(const Key('source-editor-token')),
      'demo-token',
    );
    await tester.tap(find.byKey(const Key('source-editor-save')));
    await tester.pumpAndSettle();

    expect(find.text('https://notes.example.com'), findsOneWidget);
    expect(find.text('SilverBullet'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(BookSourcesPage)),
    );
    final saved = container.read(bookSourceConfigsProvider);
    expect(saved, hasLength(1));
    expect(saved.first.type, BookSourceType.silverbullet);
    expect(saved.first.url, 'https://notes.example.com');
  });
}
