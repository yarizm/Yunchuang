import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yunchuang/pages/settings/about_update_page.dart';
import 'package:yunchuang/services/app_update_service.dart';
import 'package:yunchuang/utils/app_version.dart';

class _StubHttpAdapter implements HttpClientAdapter {
  final int statusCode;
  final Map<String, dynamic> payload;

  _StubHttpAdapter({required this.statusCode, required this.payload});

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode(payload),
      statusCode,
      headers: {
        Headers.contentTypeHeader: ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  group('AppUpdateService', () {
    test('kAppVersion 与 pubspec.yaml 版本号保持一致', () {
      final pubspec = File('pubspec.yaml').readAsStringSync();
      final match = RegExp(
        r'^version:\s*([^+\r\n]+)\+(\d+)',
        multiLine: true,
      ).firstMatch(pubspec);
      expect(match, isNotNull);
      expect(kAppVersion, match!.group(1)!.trim());
      expect(kAppBuildNumber, match.group(2)!.trim());
    });

    test('SemVer 比较支持 v 前缀、构建号与预发布版本顺序', () {
      expect(AppUpdateService.compareSemVer('v1.4.0', '1.3.0'), greaterThan(0));
      expect(AppUpdateService.compareSemVer('1.3.1', '1.3.0'), greaterThan(0));
      expect(AppUpdateService.compareSemVer('1.3.0+99', '1.3.0+1'), 0);
      expect(
        AppUpdateService.compareSemVer('1.3.0', '1.3.0-beta.2'),
        greaterThan(0),
      );
      expect(
        AppUpdateService.compareSemVer('1.3.0-beta.10', '1.3.0-beta.2'),
        greaterThan(0),
      );
      expect(AppUpdateService.compareSemVer('1.2.9', '1.3.0'), lessThan(0));
    });

    test('按平台推荐正确安装包资产并过滤非 HTTPS 链接', () async {
      final dio = Dio(BaseOptions(validateStatus: (c) => c != null && c < 500))
        ..httpClientAdapter = _StubHttpAdapter(
          statusCode: 200,
          payload: {
            'tag_name': 'v1.4.0',
            'name': '芸窗 v1.4.0',
            'body': '- 新增双栏分页\n- 新增听书纠音',
            'html_url': 'https://github.com/yarizm/Yunchuang/releases/tag/v1.4.0',
            'published_at': '2027-01-05T08:00:00Z',
            'assets': [
              {
                'name': 'yunchuang-v1.4.0-android-arm64-v8a.apk',
                'browser_download_url':
                    'https://github.com/yarizm/Yunchuang/releases/download/v1.4.0/yunchuang-v1.4.0-android-arm64-v8a.apk',
                'size': 25 * 1024 * 1024,
              },
              {
                'name': 'yunchuang-v1.4.0-windows-x64.zip',
                'browser_download_url':
                    'https://github.com/yarizm/Yunchuang/releases/download/v1.4.0/yunchuang-v1.4.0-windows-x64.zip',
                'size': 18 * 1024 * 1024,
              },
              {
                'name': 'insecure.apk',
                'browser_download_url': 'http://evil.example/insecure.apk',
                'size': 1024,
              },
            ],
          },
        );

      final androidService = AppUpdateService(
        dio: dio,
        versionReader: () async => '1.3.0',
        isAndroid: true,
        isWindows: false,
      );
      final androidRes = await androidService.checkForUpdate();
      expect(androidRes.hasUpdate, isTrue);
      expect(androidRes.latestVersion, '1.4.0');
      expect(
        androidRes.recommendedAsset?.name,
        'yunchuang-v1.4.0-android-arm64-v8a.apk',
      );
      expect(androidRes.assets.length, 2);

      final winService = AppUpdateService(
        dio: dio,
        versionReader: () async => '1.4.0',
        isAndroid: false,
        isWindows: true,
      );
      final winRes = await winService.checkForUpdate();
      expect(winRes.hasUpdate, isFalse);
      expect(
        winRes.recommendedAsset?.name,
        'yunchuang-v1.4.0-windows-x64.zip',
      );
    });

    test('openExternalUrl 拒绝非 HTTPS 协议', () async {
      final service = AppUpdateService(isAndroid: false, isWindows: false);
      expect(await service.openExternalUrl('http://example.com'), isFalse);
      expect(await service.openExternalUrl('file:///etc/passwd'), isFalse);
      expect(await service.openExternalUrl('javascript:alert(1)'), isFalse);
    });
  });

  group('AboutUpdatePage', () {
    testWidgets('展示当前版本并在点击检查更新后展示新版下载按钮', (tester) async {
      final dio = Dio(BaseOptions(validateStatus: (c) => c != null && c < 500))
        ..httpClientAdapter = _StubHttpAdapter(
          statusCode: 200,
          payload: {
            'tag_name': 'v1.4.0',
            'name': 'v1.4.0',
            'body': '新增书摘卡片与听书纠音。',
            'html_url': 'https://github.com/yarizm/Yunchuang/releases/tag/v1.4.0',
            'published_at': '2027-01-05T08:00:00Z',
            'assets': [
              {
                'name': 'yunchuang-v1.4.0-windows-x64.zip',
                'browser_download_url':
                    'https://github.com/yarizm/Yunchuang/releases/download/v1.4.0/yunchuang-v1.4.0-windows-x64.zip',
                'size': 20 * 1024 * 1024,
              },
            ],
          },
        );
      final service = AppUpdateService(
        dio: dio,
        versionReader: () async => '1.3.0',
        isAndroid: false,
        isWindows: true,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [appUpdateServiceProvider.overrideWithValue(service)],
          child: const MaterialApp(home: AboutUpdatePage()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('当前版本：v1.3.0'), findsOneWidget);

      await tester.tap(find.byKey(const Key('check-update-button')));
      await tester.pumpAndSettle();

      expect(find.text('发现新版本 v1.4.0'), findsOneWidget);
      expect(
        find.byKey(const Key('download-recommended-asset-button')),
        findsOneWidget,
      );
    });
  });
}
