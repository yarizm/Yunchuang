import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:yunchuang/pages/settings/silverbullet_source_page.dart';
import 'package:yunchuang/providers/preferences_provider.dart';
import 'package:yunchuang/providers/silverbullet_provider.dart';
import 'package:yunchuang/services/silverbullet_service.dart';
import 'package:yunchuang/services/silverbullet_sync_service.dart';
import 'package:yunchuang/theme/app_theme.dart';

class _FakeSilverBulletSyncService implements SilverBulletSyncService {
  final Object? failWith;
  List<SilverBulletBookOverview> overviews;
  SilverBulletConfig? lastConfig;
  Completer<void>? syncGate;
  int syncAllCalls = 0;
  int syncBookCalls = 0;

  _FakeSilverBulletSyncService({
    this.failWith,
    this.overviews = const [],
    this.syncGate,
  });

  @override
  Future<List<SilverBulletBookOverview>> inspectRemoteBooks(
    SilverBulletConfig config,
  ) async {
    lastConfig = config;
    if (failWith != null) throw failWith!;
    return overviews;
  }

  @override
  Future<SilverBulletBookSyncReport> syncBookByFolder(
    SilverBulletConfig config,
    String folderName, {
    bool allowReimportDeleted = true,
    void Function(int completedChapters, int totalChapters)? onChapterProgress,
  }) {
    final target = overviews
        .firstWhere((item) => item.remoteBook.folderName == folderName)
        .remoteBook;
    return syncBook(
      config,
      target,
      allowReimportDeleted: allowReimportDeleted,
      onChapterProgress: onChapterProgress,
    );
  }

  @override
  Future<SilverBulletBookSyncReport> syncBook(
    SilverBulletConfig config,
    SilverBulletRemoteBook remoteBook, {
    bool allowReimportDeleted = true,
    void Function(int completedChapters, int totalChapters)? onChapterProgress,
  }) async {
    lastConfig = config;
    syncBookCalls++;
    if (syncGate != null) await syncGate!.future;
    if (failWith != null) throw failWith!;
    onChapterProgress?.call(
      remoteBook.chapters.length,
      remoteBook.chapters.length,
    );
    overviews = [
      for (final item in overviews)
        item.remoteBook.folderName == remoteBook.folderName
            ? SilverBulletBookOverview(
                remoteBook: item.remoteBook,
                status: SilverBulletBookStatus.upToDate,
                localBookId: 1,
                localChapterCount: item.remoteBook.chapters.length,
              )
            : item,
    ];
    return SilverBulletBookSyncReport(
      outcome: SilverBulletBookSyncOutcome.imported,
      totalChapters: remoteBook.chapters.length,
      downloadedChapters: remoteBook.chapters.length,
    );
  }

  @override
  Future<SilverBulletSyncResult> syncAll(
    SilverBulletConfig config, {
    bool autoMode = false,
    void Function(SilverBulletSyncProgress progress)? onProgress,
  }) async {
    lastConfig = config;
    syncAllCalls++;
    if (syncGate != null) await syncGate!.future;
    if (failWith != null) throw failWith!;
    var imported = 0;
    var downloaded = 0;
    final next = <SilverBulletBookOverview>[];
    for (final item in overviews) {
      if (item.status != SilverBulletBookStatus.upToDate) {
        imported++;
        downloaded += item.remoteBook.chapters.length;
      }
      next.add(
        SilverBulletBookOverview(
          remoteBook: item.remoteBook,
          status: SilverBulletBookStatus.upToDate,
          localBookId: 1,
          localChapterCount: item.remoteBook.chapters.length,
        ),
      );
    }
    overviews = next;
    return SilverBulletSyncResult(
      remoteBookCount: overviews.length,
      importedCount: imported,
      downloadedChapters: downloaded,
    );
  }
}

Future<SharedPreferences> _pump(
  WidgetTester tester, {
  required _FakeSilverBulletSyncService syncService,
  Map<String, Object> prefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final instance = await SharedPreferences.getInstance();

  tester.view.physicalSize = const Size(500, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(instance),
        silverBulletSyncServiceProvider.overrideWithValue(syncService),
      ],
      child: MaterialApp(
        theme: AppTheme.lightTheme,
        home: const SilverBulletSourcePage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return instance;
}

void main() {
  const sampleBook = SilverBulletRemoteBook(
    title: '夏莉尔番外',
    folderName: '夏莉尔番外',
    chapters: [
      SilverBulletFileEntry(
        name: '夏莉尔番外/01 第一章 两个影子.md',
        lastModified: 1000,
        size: 80,
      ),
    ],
  );

  testWidgets('已保存的站点与令牌回填到表单，且令牌默认遮蔽', (tester) async {
    await _pump(
      tester,
      syncService: _FakeSilverBulletSyncService(),
      prefs: const {
        'silverBulletBaseUrl': 'https://notes.example.com',
        'silverBulletToken': 'secret-token',
      },
    );

    expect(
      tester
          .widget<TextField>(find.byKey(const Key('silverbullet-url')))
          .controller!
          .text,
      'https://notes.example.com',
    );
    final tokenField = tester.widget<TextField>(
      find.byKey(const Key('silverbullet-token')),
    );
    expect(tokenField.controller!.text, 'secret-token');
    expect(tokenField.obscureText, isTrue);
  });

  testWidgets('输入站点和令牌后可测试连接、立即同步并支持清除配置', (tester) async {
    final syncService = _FakeSilverBulletSyncService(
      overviews: const [
        SilverBulletBookOverview(
          remoteBook: sampleBook,
          status: SilverBulletBookStatus.notImported,
        ),
      ],
    );
    final prefs = await _pump(tester, syncService: syncService);

    await tester.enterText(
      find.byKey(const Key('silverbullet-url')),
      'https://notes.example.com',
    );
    await tester.enterText(
      find.byKey(const Key('silverbullet-token')),
      'tok-abc',
    );

    await tester.tap(find.byKey(const Key('silverbullet-test')));
    await tester.pumpAndSettle();

    expect(syncService.lastConfig?.baseUrl, 'https://notes.example.com');
    expect(syncService.lastConfig?.token, 'tok-abc');
    expect(prefs.getString('silverBulletBaseUrl'), 'https://notes.example.com');
    expect(prefs.getString('silverBulletToken'), 'tok-abc');
    expect(find.text('夏莉尔番外'), findsOneWidget);
    expect(find.text('1 章 · 未导入'), findsOneWidget);

    await tester.tap(find.byKey(const Key('silverbullet-sync-all')));
    await tester.pumpAndSettle();

    expect(syncService.syncAllCalls, 1);
    expect(find.text('1 章 · 已同步 · 最新'), findsOneWidget);

    await tester.tap(find.byKey(const Key('silverbullet-clear')));
    await tester.pumpAndSettle();
    expect(prefs.getString('silverBulletBaseUrl'), isNull);
    expect(prefs.getString('silverBulletToken'), isNull);
    expect(find.text('夏莉尔番外'), findsNothing);
  });

  testWidgets('认证失败时不覆盖已有可用配置，且支持切换自动更新开关', (tester) async {
    final prefs = await _pump(
      tester,
      syncService: _FakeSilverBulletSyncService(
        failWith: const SilverBulletException('认证失败，请检查访问令牌'),
      ),
      prefs: const {
        'silverBulletBaseUrl': 'https://good.example.com',
        'silverBulletToken': 'good-token',
      },
    );

    await tester.enterText(
      find.byKey(const Key('silverbullet-token')),
      'bad-token',
    );
    await tester.tap(find.byKey(const Key('silverbullet-test')));
    await tester.pumpAndSettle();
    expect(find.text('认证失败，请检查访问令牌'), findsWidgets);
    expect(prefs.getString('silverBulletToken'), 'good-token');

    await tester.tap(find.byKey(const Key('silverbullet-auto-sync')));
    await tester.pumpAndSettle();
    expect(prefs.getBool('silverBulletAutoSync'), isFalse);
  });

  testWidgets('同步中途退出页面不抛出 StateError', (tester) async {
    final gate = Completer<void>();
    final syncService = _FakeSilverBulletSyncService(
      syncGate: gate,
      overviews: const [
        SilverBulletBookOverview(
          remoteBook: sampleBook,
          status: SilverBulletBookStatus.notImported,
        ),
      ],
    );
    SharedPreferences.setMockInitialValues(const {
      'silverBulletBaseUrl': 'https://notes.example.com',
      'silverBulletToken': 'tok-abc',
    });
    final instance = await SharedPreferences.getInstance();

    tester.view.physicalSize = const Size(500, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(instance),
          silverBulletSyncServiceProvider.overrideWithValue(syncService),
        ],
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const SilverBulletSourcePage(),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('silverbullet-sync-all')));
    await tester.pump();
    // 同步未结束时立刻返回上一页
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();

    gate.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
