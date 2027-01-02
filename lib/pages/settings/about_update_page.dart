import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../services/app_update_service.dart';
import '../../utils/app_version.dart';
import '../../widgets/glass_container.dart';

/// 关于应用与 GitHub Releases 检查更新页面。
class AboutUpdatePage extends ConsumerStatefulWidget {
  const AboutUpdatePage({super.key});

  @override
  ConsumerState<AboutUpdatePage> createState() => _AboutUpdatePageState();
}

class _AboutUpdatePageState extends ConsumerState<AboutUpdatePage> {
  String _currentVersion = kAppVersion;
  bool _checking = false;
  AppUpdateCheckResult? _result;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_loadCurrentVersion());
  }

  Future<void> _loadCurrentVersion() async {
    final version = await ref.read(appUpdateServiceProvider).getCurrentVersion();
    if (!mounted) return;
    setState(() => _currentVersion = version);
  }

  Future<void> _checkForUpdate() async {
    if (_checking) return;
    setState(() {
      _checking = true;
      _error = null;
    });
    try {
      final result = await ref.read(appUpdateServiceProvider).checkForUpdate();
      if (!mounted) return;
      setState(() {
        _result = result;
        _currentVersion = result.currentVersion;
        _checking = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _checking = false;
      });
    }
  }

  Future<void> _openUrlOrCopy(String url, {required String label}) async {
    final opened =
        await ref.read(appUpdateServiceProvider).openExternalUrl(url);
    if (!mounted) return;
    if (!opened) {
      await Clipboard.setData(ClipboardData(text: url));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('无法直接拉起浏览器，已复制$label链接到剪贴板')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final result = _result;

    return Scaffold(
      appBar: AppBar(title: const Text('关于与检查更新')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(
                        Icons.auto_stories_rounded,
                        color: theme.colorScheme.onPrimaryContainer,
                        size: 26,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '芸窗 Yunchuang',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '当前版本：v$_currentVersion',
                            key: const Key('about-current-version'),
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '离线优先、防剧透的跨平台 AI 阅读器，支持 EPUB / PDF / TXT / Markdown 与多在线书源。',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      key: const Key('check-update-button'),
                      onPressed: _checking ? null : _checkForUpdate,
                      icon: _checking
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.system_update_alt_rounded),
                      label: Text(_checking ? '正在检查…' : '检查更新'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => _openUrlOrCopy(
                        kGitHubReleasesPageUrl,
                        label: '发布页',
                      ),
                      icon: const Icon(Icons.open_in_new_rounded, size: 18),
                      label: const Text('打开 GitHub 发布页'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 12),
            GlassContainer.stable(
              padding: const EdgeInsets.all(16),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline, color: theme.colorScheme.error),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _error!,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (result != null) ...[
            const SizedBox(height: 12),
            GlassContainer.stable(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        result.hasUpdate
                            ? Icons.new_releases_rounded
                            : Icons.check_circle_outline_rounded,
                        color: result.hasUpdate
                            ? theme.colorScheme.primary
                            : theme.colorScheme.secondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          result.hasUpdate
                              ? '发现新版本 ${result.tagName}'
                              : '当前已是最新版本（${result.tagName}）',
                          key: const Key('update-status-title'),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (result.publishedAt != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      '发布日期：${_formatDate(result.publishedAt!)}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (result.releaseNotes.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    const Divider(height: 1),
                    const SizedBox(height: 12),
                    MarkdownBody(
                      data: result.releaseNotes,
                      selectable: true,
                      onTapLink: (_, href, __) {
                        if (href != null && href.trim().isNotEmpty) {
                          unawaited(_openUrlOrCopy(href, label: '链接'));
                        }
                      },
                    ),
                  ],
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      if (result.hasUpdate && result.recommendedAsset != null)
                        FilledButton.icon(
                          key: const Key('download-recommended-asset-button'),
                          onPressed: () => _openUrlOrCopy(
                            result.recommendedAsset!.downloadUrl,
                            label: '安装包下载',
                          ),
                          icon: const Icon(Icons.download_rounded),
                          label: Text(
                            result.recommendedAsset!.formattedSize.isEmpty
                                ? '下载安装包'
                                : '下载安装包（${result.recommendedAsset!.formattedSize}）',
                          ),
                        ),
                      OutlinedButton.icon(
                        onPressed: () => _openUrlOrCopy(
                          result.htmlUrl,
                          label: '更新说明',
                        ),
                        icon: const Icon(Icons.open_in_new_rounded, size: 18),
                        label: const Text('查看完整发布页'),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          final url = result.recommendedAsset?.downloadUrl ??
                              result.htmlUrl;
                          await Clipboard.setData(ClipboardData(text: url));
                          if (!context.mounted) return;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已复制下载链接')),
                          );
                        },
                        icon: const Icon(Icons.copy_rounded, size: 16),
                        label: const Text('复制链接'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _formatDate(DateTime dt) {
    final local = dt.toLocal();
    final y = local.year.toString().padLeft(4, '0');
    final m = local.month.toString().padLeft(2, '0');
    final d = local.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }
}
