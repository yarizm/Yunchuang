import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../utils/app_version.dart';

/// GitHub Release 中的单个可下载安装包资产。
class AppReleaseAsset {
  final String name;
  final String downloadUrl;
  final int sizeBytes;

  const AppReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
  });

  String get formattedSize {
    if (sizeBytes <= 0) return '';
    final mb = sizeBytes / (1024 * 1024);
    if (mb >= 1) return '${mb.toStringAsFixed(1)} MB';
    final kb = sizeBytes / 1024;
    return '${kb.toStringAsFixed(0)} KB';
  }
}

/// 应用内检查更新的返回结果。
class AppUpdateCheckResult {
  final String currentVersion;
  final String latestVersion;
  final String tagName;
  final String releaseName;
  final String releaseNotes;
  final String htmlUrl;
  final DateTime? publishedAt;
  final List<AppReleaseAsset> assets;
  final AppReleaseAsset? recommendedAsset;
  final bool hasUpdate;

  const AppUpdateCheckResult({
    required this.currentVersion,
    required this.latestVersion,
    required this.tagName,
    required this.releaseName,
    required this.releaseNotes,
    required this.htmlUrl,
    required this.publishedAt,
    required this.assets,
    required this.recommendedAsset,
    required this.hasUpdate,
  });
}

class AppUpdateException implements Exception {
  final String message;

  const AppUpdateException(this.message);

  @override
  String toString() => message;
}

/// 应用内 GitHub Releases 检查更新与安全外链打开服务。
class AppUpdateService {
  static const _deviceStatusChannel = MethodChannel('yunchuang/device_status');

  final Dio _dio;
  final Future<String> Function()? _versionReader;
  final bool? _overrideIsAndroid;
  final bool? _overrideIsWindows;

  AppUpdateService({
    Dio? dio,
    Future<String> Function()? versionReader,
    bool? isAndroid,
    bool? isWindows,
  })  : _dio = dio ??
            Dio(
              BaseOptions(
                connectTimeout: const Duration(seconds: 12),
                receiveTimeout: const Duration(seconds: 15),
                validateStatus: (code) => code != null && code < 500,
              ),
            ),
        _versionReader = versionReader,
        _overrideIsAndroid = isAndroid,
        _overrideIsWindows = isWindows;

  bool get _isAndroid => _overrideIsAndroid ?? Platform.isAndroid;
  bool get _isWindows => _overrideIsWindows ?? Platform.isWindows;

  /// 读取当前安装包版本号（Android 优先从系统 PackageInfo 获取，回退至构建常量）。
  Future<String> getCurrentVersion() async {
    if (_versionReader != null) {
      final value = (await _versionReader()).trim();
      if (value.isNotEmpty) return stripVersionPrefix(value);
    }
    if (_isAndroid) {
      try {
        final raw = await _deviceStatusChannel.invokeMethod<String>(
          'getAppVersion',
        );
        if (raw != null && raw.trim().isNotEmpty) {
          return stripVersionPrefix(raw.trim());
        }
      } catch (_) {
        // 平台通道不可用时回退至编译期常量。
      }
    }
    return kAppVersion;
  }

  /// 查询 GitHub Releases 最新正式版并与当前版本做 SemVer 比对。
  Future<AppUpdateCheckResult> checkForUpdate({
    String repo = kGitHubRepo,
  }) async {
    final currentVersion = await getCurrentVersion();
    final Response<dynamic> response;
    try {
      response = await _dio.get<dynamic>(
        'https://api.github.com/repos/$repo/releases/latest',
        options: Options(
          headers: {
            'Accept': 'application/vnd.github+json',
            'User-Agent': 'Yunchuang-Reader/$currentVersion',
            'X-GitHub-Api-Version': '2022-11-28',
          },
        ),
      );
    } on DioException catch (error) {
      if (error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.type == DioExceptionType.sendTimeout) {
        throw const AppUpdateException('连接 GitHub 超时，请稍后重试');
      }
      if (error.type == DioExceptionType.connectionError) {
        throw const AppUpdateException('无法连接 GitHub，请检查当前网络环境');
      }
      throw AppUpdateException('检查更新失败：${error.message ?? error}');
    }

    final status = response.statusCode ?? 0;
    if (status == 404) {
      throw const AppUpdateException('仓库暂未发布正式版本');
    }
    if (status == 403) {
      throw const AppUpdateException('GitHub API 请求频率受限，请稍后再试');
    }
    if (status < 200 || status >= 300 || response.data is! Map) {
      throw AppUpdateException('检查更新失败（HTTP $status）');
    }

    final data = Map<String, dynamic>.from(response.data as Map);
    final tagName = (data['tag_name'] as String? ?? '').trim();
    if (tagName.isEmpty) {
      throw const AppUpdateException('发布数据缺少版本标签');
    }
    final latestVersion = stripVersionPrefix(tagName);
    final releaseName = (data['name'] as String? ?? '').trim();
    final releaseNotes = (data['body'] as String? ?? '').trim();
    final rawHtmlUrl = (data['html_url'] as String? ?? '').trim();
    final htmlUrl = isValidHttpsUrl(rawHtmlUrl)
        ? rawHtmlUrl
        : kGitHubReleasesPageUrl;
    final publishedAt = DateTime.tryParse(
      (data['published_at'] as String? ?? '').trim(),
    );

    final assets = <AppReleaseAsset>[];
    final rawAssets = data['assets'];
    if (rawAssets is List) {
      for (final item in rawAssets) {
        if (item is! Map) continue;
        final name = (item['name'] as String? ?? '').trim();
        final url = (item['browser_download_url'] as String? ?? '').trim();
        final rawSize = item['size'];
        final size = rawSize is int
            ? rawSize
            : (rawSize is num ? rawSize.toInt() : 0);
        if (name.isEmpty || !isValidHttpsUrl(url)) continue;
        assets.add(
          AppReleaseAsset(name: name, downloadUrl: url, sizeBytes: size),
        );
      }
    }

    final recommended = pickRecommendedAsset(
      assets,
      isAndroid: _isAndroid,
      isWindows: _isWindows,
    );
    final hasUpdate = compareSemVer(latestVersion, currentVersion) > 0;

    return AppUpdateCheckResult(
      currentVersion: currentVersion,
      latestVersion: latestVersion,
      tagName: tagName,
      releaseName: releaseName.isEmpty ? tagName : releaseName,
      releaseNotes: releaseNotes,
      htmlUrl: htmlUrl,
      publishedAt: publishedAt,
      assets: List.unmodifiable(assets),
      recommendedAsset: recommended,
      hasUpdate: hasUpdate,
    );
  }

  /// 仅允许打开经校验的 `https://` 链接；成功返回 `true`，失败返回 `false` 供上层回退复制。
  Future<bool> openExternalUrl(String rawUrl) async {
    final trimmed = rawUrl.trim();
    if (!isValidHttpsUrl(trimmed)) return false;
    try {
      if (_isAndroid) {
        final opened = await _deviceStatusChannel.invokeMethod<bool>(
          'openUrl',
          {'url': trimmed},
        );
        return opened == true;
      }
      if (_isWindows) {
        final result = await Process.run(
          'powershell',
          const [
            '-NoProfile',
            '-NonInteractive',
            '-WindowStyle',
            'Hidden',
            '-Command',
            r'Start-Process -FilePath $env:YUNCHUANG_OPEN_URL',
          ],
          environment: {'YUNCHUANG_OPEN_URL': trimmed},
        ).timeout(const Duration(seconds: 10));
        return result.exitCode == 0;
      }
      if (Platform.isMacOS) {
        return await _launchDesktopUrlCommand('open', trimmed);
      }
      if (Platform.isLinux) {
        return await _launchDesktopUrlCommand('xdg-open', trimmed);
      }
      return false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> _launchDesktopUrlCommand(String executable, String url) async {
    final process = await Process.start(executable, [url]);
    unawaited(process.stdin.close());
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    try {
      final code = await process.exitCode.timeout(
        const Duration(milliseconds: 600),
      );
      return code == 0;
    } on TimeoutException {
      // 外部打开命令仍在拉起浏览器进程，视为已交由系统处理。
      return true;
    }
  }

  static bool isValidHttpsUrl(String raw) {
    final uri = Uri.tryParse(raw.trim());
    return uri != null &&
        uri.scheme.toLowerCase() == 'https' &&
        uri.host.isNotEmpty;
  }

  static String stripVersionPrefix(String raw) {
    var v = raw.trim();
    if (v.startsWith('v') || v.startsWith('V')) {
      v = v.substring(1);
    }
    final plus = v.indexOf('+');
    if (plus >= 0) {
      v = v.substring(0, plus);
    }
    return v.trim();
  }

  /// 按当前平台挑出最合适的安装包资产。
  static AppReleaseAsset? pickRecommendedAsset(
    List<AppReleaseAsset> assets, {
    required bool isAndroid,
    required bool isWindows,
  }) {
    if (assets.isEmpty) return null;
    if (isAndroid) {
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower.endsWith('.apk') && lower.contains('arm64')) {
          return asset;
        }
      }
      for (final asset in assets) {
        if (asset.name.toLowerCase().endsWith('.apk')) return asset;
      }
      return null;
    }
    if (isWindows) {
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower.contains('windows') && lower.endsWith('.zip')) {
          return asset;
        }
      }
      for (final asset in assets) {
        final lower = asset.name.toLowerCase();
        if (lower.endsWith('.zip') ||
            lower.endsWith('.msix') ||
            lower.endsWith('.exe')) {
          return asset;
        }
      }
      return null;
    }
    return null;
  }

  /// 语义化版本比较（支持 `v` 前缀、忽略 `+build`、正确区分预发布与正式版）。
  /// 返回值 >0 表示 [a] 新于 [b]，0 表示相等，<0 表示 [a] 旧于 [b]。
  static int compareSemVer(String a, String b) {
    final parsedA = _parseSemVer(a);
    final parsedB = _parseSemVer(b);
    for (var i = 0; i < 3; i++) {
      final diff = parsedA.core[i].compareTo(parsedB.core[i]);
      if (diff != 0) return diff;
    }
    final preA = parsedA.prerelease;
    final preB = parsedB.prerelease;
    if (preA == null && preB == null) return 0;
    if (preA == null) return 1; // 正式版 > 预发布版
    if (preB == null) return -1;

    final partsA = preA.split('.');
    final partsB = preB.split('.');
    final len = partsA.length < partsB.length ? partsA.length : partsB.length;
    for (var i = 0; i < len; i++) {
      final pa = partsA[i];
      final pb = partsB[i];
      if (pa == pb) continue;
      final na = int.tryParse(pa);
      final nb = int.tryParse(pb);
      if (na != null && nb != null) {
        final diff = na.compareTo(nb);
        if (diff != 0) return diff;
      } else if (na != null) {
        return -1;
      } else if (nb != null) {
        return 1;
      } else {
        final diff = pa.compareTo(pb);
        if (diff != 0) return diff;
      }
    }
    return partsA.length.compareTo(partsB.length);
  }

  static ({List<int> core, String? prerelease}) _parseSemVer(String raw) {
    final clean = stripVersionPrefix(raw);
    final dash = clean.indexOf('-');
    final coreStr = dash >= 0 ? clean.substring(0, dash) : clean;
    final pre = dash >= 0 && dash + 1 < clean.length
        ? clean.substring(dash + 1)
        : null;
    final rawParts = coreStr.split('.');
    final core = [
      rawParts.isNotEmpty ? (int.tryParse(rawParts[0]) ?? 0) : 0,
      rawParts.length > 1 ? (int.tryParse(rawParts[1]) ?? 0) : 0,
      rawParts.length > 2 ? (int.tryParse(rawParts[2]) ?? 0) : 0,
    ];
    return (core: core, prerelease: pre);
  }
}

final appUpdateServiceProvider = Provider<AppUpdateService>((ref) {
  return AppUpdateService();
});
