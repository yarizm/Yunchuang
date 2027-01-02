import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/text_cleanup_provider.dart';
import '../../providers/ui_provider.dart';
import '../../services/custom_font_service.dart';
import '../../utils/app_orientation.dart';
import '../../theme/reader_theme.dart';
import '../../widgets/glass_container.dart';
import '../../widgets/reader_paper_picker.dart';
import '../../utils/font_utils.dart';
import '../reader/text_cleanup_sheet.dart';

/// 阅读偏好设置：字号、行距、主题、排版、双栏、热区与全局净化纠音
class ReadingPreferencesPage extends ConsumerWidget {
  const ReadingPreferencesPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final prefs = ref.watch(preferencesProvider);
    final notifier = ref.read(preferencesProvider.notifier);
    final globalCleanupCount = ref.watch(
      textCleanupRulesProvider.select(
        (rules) => rules.where((r) => r.bookId == null && r.enabled).length,
      ),
    );
    final theme = Theme.of(context);
    // 一次算好给下面的预览用。这一页有滑块，每帧都会重建。
    final preview = readerPreviewColors(
      themeName: prefs.theme,
      paper: prefs.readerPaper,
      platformBrightness: MediaQuery.platformBrightnessOf(context),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('阅读偏好'),
        leading: Padding(
          padding: const EdgeInsets.all(8.0),
          child: IconButton.filled(
            icon: const Icon(Icons.arrow_back, size: 20),
            onPressed: () => Navigator.pop(context),
          ),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('字号', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Row(
                  children: [
                    const Text('A', style: TextStyle(fontSize: 14)),
                    Expanded(
                      child: Slider(
                        value: prefs.fontSize,
                        min: 12,
                        max: 28,
                        divisions: 16,
                        label: prefs.fontSize.round().toString(),
                        onChanged: (v) => notifier.updateFontSize(v),
                      ),
                    ),
                    const Text('A', style: TextStyle(fontSize: 24)),
                  ],
                ),
                Center(
                  child: Text(
                    '${prefs.fontSize.round()}px',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('顶部留白', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Slider(
                  value: prefs.topContentPadding,
                  min: 0,
                  max: 96,
                  divisions: 24,
                  label: prefs.topContentPadding.round().toString(),
                  onChanged: (v) => notifier.updateTopContentPadding(v),
                ),
                Center(
                  child: Text(
                    '${prefs.topContentPadding.round()}px',
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('行距', style: theme.textTheme.titleSmall),
                const SizedBox(height: 8),
                Slider(
                  value: prefs.lineHeight,
                  min: 1.2,
                  max: 2.5,
                  divisions: 13,
                  label: prefs.lineHeight.toStringAsFixed(1),
                  onChanged: (v) => notifier.updateLineHeight(v),
                ),
                Center(
                  child: Text(
                    prefs.lineHeight.toStringAsFixed(1),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('主题', style: theme.textTheme.titleSmall),
                const SizedBox(height: 16),
                LayoutBuilder(
                  builder: (context, constraints) {
                    final compact = constraints.maxWidth < 380;
                    return SizedBox(
                      width: double.infinity,
                      child: SegmentedButton<String>(
                        key: ValueKey(prefs.theme),
                        showSelectedIcon: false,
                        style: const ButtonStyle(
                          visualDensity: VisualDensity.compact,
                          padding: WidgetStatePropertyAll(
                            EdgeInsets.symmetric(horizontal: 6),
                          ),
                        ),
                        segments: [
                          ButtonSegment(
                            value: 'light',
                            label: compact ? null : const Text('日间'),
                            icon: const Icon(Icons.light_mode),
                            tooltip: '日间主题',
                          ),
                          ButtonSegment(
                            value: 'sepia',
                            label: compact ? null : const Text('护眼'),
                            icon: const Icon(Icons.brightness_5),
                            tooltip: '护眼主题',
                          ),
                          ButtonSegment(
                            value: 'dark',
                            label: compact ? null : const Text('夜间'),
                            icon: const Icon(Icons.dark_mode),
                            tooltip: '夜间主题',
                          ),
                          ButtonSegment(
                            value: 'system',
                            label: compact ? null : const Text('跟随系统'),
                            icon: const Icon(Icons.brightness_auto),
                            tooltip: '跟随系统',
                          ),
                        ],
                        selected: {prefs.theme},
                        onSelectionChanged: (s) =>
                            notifier.updateTheme(s.first),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('正文纸张', style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  '只改阅读页的底色，书架和设置页不受影响',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 16),
                ReaderPaperPicker(
                  selected: prefs.readerPaper,
                  lastCustomColor: prefs.readerPaperColor == null
                      ? null
                      : Color(prefs.readerPaperColor!),
                  onChanged: notifier.updateReaderPaper,
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('预览', style: theme.textTheme.titleSmall),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: preview.background,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: theme.dividerColor),
                  ),
                  child: Text(
                    '这是一段预览文字。通过调整上方的滑块，可以改变阅读时的字号和行距。选择不同的主题可以切换日间、护眼或夜间模式。',
                    style: TextStyle(
                      fontSize: prefs.fontSize,
                      height: prefs.lineHeight,
                      fontFamily: FontUtils.resolveFontFamily(prefs.fontFamily),
                      fontFamilyFallback:
                          FontUtils.resolveFontFamilyFallback(prefs.fontFamily),
                      color: preview.foreground,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          _FontSettingsCard(
            selectedFontFamily: prefs.fontFamily,
            onFontSelected: notifier.updateFontFamily,
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('中文标点挤压与禁则', style: theme.textTheme.titleSmall),
                          const SizedBox(height: 4),
                          Text(
                            '分页排版时压缩连续全角标点并避免行首出现句末标点',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      key: const Key('reading-prefs-chinese-punctuation'),
                      value: prefs.chinesePunctuationOptimization,
                      onChanged: notifier.updateChinesePunctuationOptimization,
                    ),
                  ],
                ),
                const Divider(height: 24),
                Text('双栏分页', style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  '桌面端或平板横屏下可并排显示左右两页',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    key: const Key('reading-prefs-two-column-mode'),
                    showSelectedIcon: false,
                    style: const ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      padding: WidgetStatePropertyAll(
                        EdgeInsets.symmetric(horizontal: 6),
                      ),
                    ),
                    segments: const [
                      ButtonSegment(value: 'off', label: Text('单栏')),
                      ButtonSegment(value: 'auto', label: Text('宽屏双栏')),
                      ButtonSegment(value: 'always', label: Text('始终双栏')),
                    ],
                    selected: {prefs.twoColumnMode},
                    onSelectionChanged: (s) =>
                        notifier.updateTwoColumnMode(s.first),
                  ),
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('点击翻页', style: theme.textTheme.titleSmall),
                          const SizedBox(height: 4),
                          Text(
                            '翻页模式下轻点屏幕边缘翻页，轻点中间呼出工具栏',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Switch(
                      key: const Key('reading-prefs-tap-to-turn-page'),
                      value: prefs.tapToTurnPage,
                      onChanged: (v) => notifier.updateTapToTurnPage(v),
                    ),
                  ],
                ),
                if (prefs.tapToTurnPage) ...[
                  const SizedBox(height: 12),
                  Text('翻页热区', style: theme.textTheme.labelMedium),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: SegmentedButton<String>(
                      key: const Key('reading-prefs-tap-zone-mode'),
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        padding: WidgetStatePropertyAll(
                          EdgeInsets.symmetric(horizontal: 6),
                        ),
                      ),
                      segments: const [
                        ButtonSegment(value: 'standard', label: Text('左右')),
                        ButtonSegment(value: 'oneHandNext', label: Text('单手')),
                        ButtonSegment(value: 'vertical', label: Text('上下')),
                      ],
                      selected: {prefs.tapZoneMode},
                      onSelectionChanged: (s) =>
                          notifier.updateTapZoneMode(s.first),
                    ),
                  ),
                ],
                if (!kIsWeb &&
                    defaultTargetPlatform == TargetPlatform.android) ...[
                  const Divider(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('音量键翻页', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 4),
                            Text(
                              '阅读时用音量加/减键上下翻页（听书播放期间自动交还音量控制）',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        key: const Key('reading-prefs-volume-key-turn-page'),
                        value: prefs.volumeKeyTurnPage,
                        onChanged: notifier.updateVolumeKeyTurnPage,
                      ),
                    ],
                  ),
                ],
                const Divider(height: 24),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('保持亮屏', style: theme.textTheme.titleSmall),
                          const SizedBox(height: 4),
                          Text('阅读时屏幕不自动熄灭', style: theme.textTheme.bodySmall),
                        ],
                      ),
                    ),
                    Switch(
                      value: prefs.keepScreenOn,
                      onChanged: (v) => notifier.updateKeepScreenOn(v),
                    ),
                  ],
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            margin: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('沉浸页脚信息', style: theme.textTheme.titleSmall),
                const SizedBox(height: 4),
                Text(
                  '控制隐藏工具栏时阅读页底部显示的状态项',
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilterChip(
                      key: const Key('reading-prefs-footer-time'),
                      label: const Text('显示时间'),
                      selected: prefs.footerShowTime,
                      onSelected: notifier.updateFooterShowTime,
                    ),
                    FilterChip(
                      key: const Key('reading-prefs-footer-battery'),
                      label: const Text('显示电量'),
                      selected: prefs.footerShowBattery,
                      onSelected: notifier.updateFooterShowBattery,
                    ),
                    FilterChip(
                      key: const Key('reading-prefs-footer-remaining'),
                      label: const Text('显示本章剩余'),
                      selected: prefs.footerShowRemaining,
                      onSelected: notifier.updateFooterShowRemaining,
                    ),
                  ],
                ),
              ],
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
            margin: const EdgeInsets.only(bottom: 16),
            child: Material(
              type: MaterialType.transparency,
              child: ListTile(
                key: const Key('reading-prefs-global-cleanup'),
                leading: const Icon(Icons.cleaning_services_outlined),
                title: const Text('全局文本净化与听书纠音'),
                subtitle: Text(
                  globalCleanupCount == 0
                      ? '配置全局去水印规则与听书多音字纠音词典'
                      : '已启用 $globalCleanupCount 条全局规则',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => const TextCleanupSheet(),
                ),
              ),
            ),
          ),
          GlassContainer.stable(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('方向锁定', style: theme.textTheme.titleSmall),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'auto', label: Text('自动')),
                      ButtonSegment(value: 'portrait', label: Text('竖屏')),
                      ButtonSegment(value: 'landscape', label: Text('横屏')),
                    ],
                    selected: {prefs.preferredOrientation},
                    onSelectionChanged: (s) =>
                        notifier.updatePreferredOrientation(s.first),
                  ),
                ),
                if (supportsReaderLandscape) ...[
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('阅读时横屏', style: theme.textTheme.titleSmall),
                            const SizedBox(height: 4),
                            Text(
                              '进入阅读器自动转成横屏，退出后恢复上面的设置',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: prefs.readerLandscape,
                        onChanged: notifier.updateReaderLandscape,
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _FontSettingsCard extends ConsumerWidget {
  final String? selectedFontFamily;
  final ValueChanged<String?> onFontSelected;

  const _FontSettingsCard({
    required this.selectedFontFamily,
    required this.onFontSelected,
  });

  Future<void> _importFont(BuildContext context, WidgetRef ref) async {
    final service = ref.read(customFontServiceProvider);
    if (service == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('当前环境无法访问字体存储目录')),
      );
      return;
    }
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['ttf', 'otf'],
      );
      final path = picked?.files.firstOrNull?.path;
      if (path == null || path.isEmpty || !context.mounted) return;
      final entry = await service.importFont(File(path));
      ref.invalidate(installedCustomFontsProvider);
      onFontSelected(entry.familyName);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已导入字体：${entry.displayName}')),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('导入字体失败：$error')),
      );
    }
  }

  Future<void> _deleteFont(
    BuildContext context,
    WidgetRef ref,
    CustomFontEntry entry,
  ) async {
    final service = ref.read(customFontServiceProvider);
    if (service == null) return;
    try {
      await service.deleteFont(entry);
      if (selectedFontFamily == entry.familyName) {
        onFontSelected(null);
      }
      ref.invalidate(installedCustomFontsProvider);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已删除字体：${entry.displayName}')),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('删除字体失败：$error')),
      );
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final customFonts =
        ref.watch(installedCustomFontsProvider).valueOrNull ?? const [];
    final canImport = ref.watch(customFontServiceProvider) != null;

    const builtinOptions = <(String?, String)>[
      (null, '系统默认'),
      ('serif', '衬线'),
      ('sans-serif', '无衬线'),
      ('monospace', '等宽'),
    ];

    return GlassContainer.stable(
      padding: const EdgeInsets.all(20),
      margin: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('正文字体', style: theme.textTheme.titleSmall),
                    const SizedBox(height: 2),
                    Text(
                      '支持导入本地 .ttf / .otf 字体文件',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              FilledButton.tonalIcon(
                key: const Key('import-custom-font-button'),
                onPressed: canImport ? () => _importFont(context, ref) : null,
                icon: const Icon(Icons.upload_file_rounded, size: 18),
                label: const Text('导入字体'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final option in builtinOptions)
                ChoiceChip(
                  label: Text(option.$2),
                  selected: selectedFontFamily == option.$1,
                  onSelected: (selected) {
                    if (selected) onFontSelected(option.$1);
                  },
                ),
              for (final font in customFonts)
                InputChip(
                  key: ValueKey('custom-font-chip-${font.fileName}'),
                  label: Text(font.displayName),
                  selected: selectedFontFamily == font.familyName,
                  onSelected: (selected) {
                    if (selected) onFontSelected(font.familyName);
                  },
                  onDeleted: () => _deleteFont(context, ref, font),
                  deleteButtonTooltipMessage: '删除字体',
                ),
            ],
          ),
        ],
      ),
    );
  }
}
