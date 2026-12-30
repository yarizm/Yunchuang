import 'package:flutter/material.dart';

import '../../widgets/glass_container.dart';

/// 阅读页自动滚动悬浮控制条（暂停/继续、调速、退出）。
class ReaderAutoScrollBar extends StatelessWidget {
  final bool isPaused;
  final bool isPagedMode;
  final double speed;
  final VoidCallback onTogglePause;
  final ValueChanged<double> onSpeedChanged;
  final VoidCallback onStop;

  const ReaderAutoScrollBar({
    super.key,
    required this.isPaused,
    required this.isPagedMode,
    required this.speed,
    required this.onTogglePause,
    required this.onSpeedChanged,
    required this.onStop,
  });

  /// 翻页模式下按速度换算的每页停留秒数（速度越快，停留越短）。
  static int pagedIntervalSeconds(double speed) {
    final normalized = speed.clamp(15.0, 200.0);
    return (580.0 / normalized).round().clamp(3, 30);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final label = isPagedMode
        ? '${pagedIntervalSeconds(speed)}秒/页'
        : '${speed.round()} px/s';

    return GlassContainer.stable(
      key: const Key('reader-auto-scroll-bar'),
      borderRadius: 999,
      color: theme.colorScheme.surfaceContainerHigh.withValues(alpha: 0.94),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            key: const Key('auto-scroll-toggle-pause'),
            visualDensity: VisualDensity.compact,
            tooltip: isPaused ? '继续自动滚动' : '暂停自动滚动',
            icon: Icon(
              isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
              size: 20,
            ),
            onPressed: onTogglePause,
          ),
          IconButton(
            key: const Key('auto-scroll-slower'),
            visualDensity: VisualDensity.compact,
            tooltip: '减速',
            icon: const Icon(Icons.remove_rounded, size: 18),
            onPressed: speed <= 15
                ? null
                : () => onSpeedChanged((speed - 8).clamp(15.0, 200.0)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: Text(
              label,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          IconButton(
            key: const Key('auto-scroll-faster'),
            visualDensity: VisualDensity.compact,
            tooltip: '加速',
            icon: const Icon(Icons.add_rounded, size: 18),
            onPressed: speed >= 200
                ? null
                : () => onSpeedChanged((speed + 8).clamp(15.0, 200.0)),
          ),
          const SizedBox(width: 2),
          IconButton(
            key: const Key('auto-scroll-stop'),
            visualDensity: VisualDensity.compact,
            tooltip: '退出自动滚动',
            icon: const Icon(Icons.close_rounded, size: 18),
            onPressed: onStop,
          ),
        ],
      ),
    );
  }
}
