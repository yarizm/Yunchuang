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
  int syncAllCalls = 0;
  int syncBookCalls = 0;

  _FakeSilverBulletSyncService({
    this.failWith,
    this.overviews = const [],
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
  Future<SilverBulletBookSyncReport> syncBook(
    SilverBulletConfig config,
    SilverBulletRemoteBook remoteBook, {
    bool allowReimportDeleted = true,
    void Function(int completedChapters, int totalChapters)? onChapterProgress,
  }) async {
    lastConfig = config;
    syncBookCalls++;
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

  testWidgets('输入站点和令牌后可测试连接并立即同步章节', (tester) async {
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
  });

  testWidgets('认证失败时展示明确提示，并支持切换启动自动更新开关', (tester) async {
    final prefs = await _pump(
      tester,
      syncService: _FakeSilverBulletSyncService(
        failWith: const SilverBulletException('认证失败，请检查访问令牌'),
      ),
    );

    await tester.tap(find.byKey(const Key('silverbullet-test')));
    await tester.pumpAndSettle();
    expect(find.text('认证失败，请检查访问令牌'), findsWidgets);

    await tester.tap(find.byKey(const Key('silverbullet-auto-sync')));
    await tester.pumpAndSettle();
    expect(prefs.getBool('silverBulletAutoSync'), isFalse);
  });
}
