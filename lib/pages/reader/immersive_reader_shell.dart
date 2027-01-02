import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../services/device_status_service.dart';
import '../../services/screen_brightness_service.dart';
import 'reader_controller.dart';

class ImmersiveReaderShell extends StatefulWidget {
  final ReaderController controller;
  final Widget Function() toolbarBuilder;
  final Widget readerBody;
  final Widget? ttsMiniPlayer;
  final Widget? autoScrollBar;
  final List<GlobalKey> readerTapExclusionKeys;
  final double readingBrightness;
  final bool brightnessGestureEnabled;
  final ValueChanged<double>? onBrightnessChanged;
  final ReaderBrightnessController brightnessController;
  final ReaderDeviceStatusProvider deviceStatusProvider;
  final DateTime Function()? clock;
  final bool footerShowTime;
  final bool footerShowBattery;
  final bool footerShowRemaining;
  final String? footerRemainingLabel;
  final bool lineFocusEnabled;
  final int lineFocusLineCount;
  final double lineFocusLineHeight;
  final double lineFocusDimAmount;
  final VoidCallback? onTapLeftZone;
  final VoidCallback? onTapRightZone;
  final double tapZoneFraction;
  final String tapZoneMode;

  const ImmersiveReaderShell({
    super.key,
    required this.controller,
    required this.toolbarBuilder,
    required this.readerBody,
    this.ttsMiniPlayer,
    this.autoScrollBar,
    this.readerTapExclusionKeys = const [],
    this.readingBrightness = -1,
    this.brightnessGestureEnabled = false,
    this.onBrightnessChanged,
    this.brightnessController = const ScreenBrightnessService(),
    this.deviceStatusProvider = const DeviceStatusService(),
    this.clock,
    this.footerShowTime = true,
    this.footerShowBattery = true,
    this.footerShowRemaining = true,
    this.footerRemainingLabel,
    this.lineFocusEnabled = false,
    this.lineFocusLineCount = 3,
    this.lineFocusLineHeight = 32,
    this.lineFocusDimAmount = 0.35,
    this.onTapLeftZone,
    this.onTapRightZone,
    this.tapZoneFraction = 0.28,
    this.tapZoneMode = 'standard',
  });

  @override
  State<ImmersiveReaderShell> createState() => _ImmersiveReaderShellState();
}

class _ImmersiveReaderShellState extends State<ImmersiveReaderShell> {
  /// 顶部工具栏浮层点击判定高度（不含系统状态栏）：
  /// 展开态实底内容区 8 + 两行标题(~38.4) + 4 + 副标题(~16) + 10 ≈ 76.4，
  /// 加下沿 16px 淡出带 ≈ 92.4；取 88 另叠加 _topChromeTapSlop 作为容差。
  static const _topChromeHeight = 88.0;

  /// 点击判定在工具栏下方额外放宽的距离，避免贴边点击被当成正文点击。
  static const _topChromeTapSlop = 28.0;

  Offset? _shortTapStartLocal;
  Timer? _shortTapTimer;
  bool _shortTapEligible = false;
  bool _shortTapSuppressed = false;
  double _currentBrightness = 0.5;
  double? _pendingBrightness;
  bool _brightnessWriteInFlight = false;
  bool _resetBrightnessAfterWrite = false;
  bool _showBrightnessHud = false;
  Timer? _brightnessHudTimer;
  int _brightnessSyncRevision = 0;
  Timer? _clockTimer;
  Timer? _batteryTimer;
  String _timeLabel = '';
  int? _batteryLevel;

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    _refreshTimeLabel();
    _scheduleNextClockTick();
    if (widget.footerShowBattery) {
      unawaited(_refreshBatteryLevel());
      _startBatteryPolling();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_syncBrightnessPreference());
    });
  }

  @override
  void didUpdateWidget(ImmersiveReaderShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.brightnessController != widget.brightnessController) {
      unawaited(oldWidget.brightnessController.resetBrightness());
    }
    if (oldWidget.readingBrightness != widget.readingBrightness ||
        oldWidget.brightnessController != widget.brightnessController) {
      unawaited(_syncBrightnessPreference());
    }
    if (oldWidget.footerShowBattery != widget.footerShowBattery ||
        oldWidget.deviceStatusProvider != widget.deviceStatusProvider) {
      _batteryTimer?.cancel();
      _batteryTimer = null;
      if (widget.footerShowBattery) {
        unawaited(_refreshBatteryLevel());
        _startBatteryPolling();
      }
    }
    if (oldWidget.clock != widget.clock) {
      _refreshTimeLabel();
    }
  }

  DateTime _now() => widget.clock?.call() ?? DateTime.now();

  void _refreshTimeLabel() {
    final now = _now();
    final hour = now.hour.toString().padLeft(2, '0');
    final minute = now.minute.toString().padLeft(2, '0');
    _timeLabel = '$hour:$minute';
  }

  void _scheduleNextClockTick() {
    _clockTimer?.cancel();
    final now = _now();
    final secondsLeft = 60 - now.second;
    _clockTimer = Timer(Duration(seconds: secondsLeft.clamp(1, 60)), () {
      if (!mounted) return;
      setState(_refreshTimeLabel);
      _scheduleNextClockTick();
    });
  }

  void _startBatteryPolling() {
    _batteryTimer?.cancel();
    _batteryTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      if (mounted && widget.footerShowBattery) {
        unawaited(_refreshBatteryLevel());
      }
    });
  }

  Future<void> _refreshBatteryLevel() async {
    final level = await widget.deviceStatusProvider.getBatteryLevel();
    if (!mounted || level == _batteryLevel) return;
    setState(() => _batteryLevel = level);
  }

  void _hideToolbar() {
    widget.controller.setToolbarVisible(false);
  }

  void _showToolbar() {
    widget.controller.setToolbarVisible(true);
  }

  Offset? _globalToLocal(Offset globalPosition) {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return null;
    }
    return renderObject.globalToLocal(globalPosition);
  }

  void _handleReaderPointerDown(PointerDownEvent event) {
    if (_isExcludedReaderTap(event.position)) {
      _shortTapTimer?.cancel();
      _shortTapTimer = null;
      _shortTapStartLocal = null;
      _shortTapEligible = false;
      _shortTapSuppressed = true;
      return;
    }
    _shortTapStartLocal = _globalToLocal(event.position);
    _shortTapEligible = true;
    _shortTapSuppressed = false;
    _shortTapTimer?.cancel();
    _shortTapTimer = Timer(kLongPressTimeout, () {
      _shortTapEligible = false;
    });
  }

  void _handleReaderPointerCancel(PointerCancelEvent event) {
    _shortTapTimer?.cancel();
    _shortTapTimer = null;
    _shortTapStartLocal = null;
    _shortTapEligible = false;
    _shortTapSuppressed = false;
  }

  void _handleReaderPointerUp(PointerUpEvent event) {
    final start = _shortTapStartLocal;
    final eligible = _shortTapEligible;
    final suppressed =
        _shortTapSuppressed || _isExcludedReaderTap(event.position);
    _shortTapTimer?.cancel();
    _shortTapTimer = null;
    _shortTapStartLocal = null;
    _shortTapEligible = false;
    _shortTapSuppressed = false;
    final end = _globalToLocal(event.position);
    if (suppressed) return;
    if (!eligible || start == null || end == null) return;
    if ((end - start).distance > kTouchSlop) return;
    if (_isReaderBodyPosition(end)) {
      if (widget.controller.toolbarVisible) {
        _hideToolbar();
      } else {
        final renderObject = context.findRenderObject();
        final size = renderObject is RenderBox && renderObject.hasSize
            ? renderObject.size
            : Size.zero;
        _dispatchTapAtLocalPosition(end, size);
      }
    }
  }

  void _dispatchTapAtLocalPosition(Offset localPos, Size size) {
    final action = _resolveTapZoneAction(localPos, size);
    switch (action) {
      case _TapZoneAction.previous:
        scheduleMicrotask(() {
          if (mounted && !widget.controller.toolbarVisible) {
            widget.onTapLeftZone?.call();
          }
        });
      case _TapZoneAction.next:
        scheduleMicrotask(() {
          if (mounted && !widget.controller.toolbarVisible) {
            widget.onTapRightZone?.call();
          }
        });
      case _TapZoneAction.toolbar:
        _showToolbar();
    }
  }

  void _handleBrightnessZoneTapUp(TapUpDetails details) {
    if (widget.controller.toolbarVisible) return;
    if (_isExcludedReaderTap(details.globalPosition)) return;
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) return;
    final localPos = renderObject.globalToLocal(details.globalPosition);
    _dispatchTapAtLocalPosition(localPos, renderObject.size);
  }

  _TapZoneAction _resolveTapZoneAction(Offset localPos, Size size) {
    final hasPrev = widget.onTapLeftZone != null;
    final hasNext = widget.onTapRightZone != null;
    if ((!hasPrev && !hasNext) || size.width <= 0 || size.height <= 0) {
      return _TapZoneAction.toolbar;
    }
    final zoneFraction = widget.tapZoneFraction.clamp(0.1, 0.45);
    switch (widget.tapZoneMode) {
      case 'oneHandNext':
        // 顶部窄区上一页，中部中心呼出工具栏，其余左/右/下均下一页（单手握持友好）。
        if (hasPrev && localPos.dy < size.height * 0.22) {
          return _TapZoneAction.previous;
        }
        final inCenterX = localPos.dx >= size.width * zoneFraction &&
            localPos.dx <= size.width * (1 - zoneFraction);
        final inCenterY = localPos.dy >= size.height * 0.22 &&
            localPos.dy <= size.height * 0.72;
        if (inCenterX && inCenterY) {
          return _TapZoneAction.toolbar;
        }
        return hasNext ? _TapZoneAction.next : _TapZoneAction.toolbar;
      case 'vertical':
        // 上 30% 上一页，下 30% 下一页，中间 40% 呼出工具栏。
        if (hasPrev && localPos.dy < size.height * 0.30) {
          return _TapZoneAction.previous;
        }
        if (hasNext && localPos.dy > size.height * 0.70) {
          return _TapZoneAction.next;
        }
        return _TapZoneAction.toolbar;
      case 'standard':
      default:
        if (hasPrev && localPos.dx < size.width * zoneFraction) {
          return _TapZoneAction.previous;
        }
        if (hasNext && localPos.dx > size.width * (1 - zoneFraction)) {
          return _TapZoneAction.next;
        }
        return _TapZoneAction.toolbar;
    }
  }

  bool _isExcludedReaderTap(Offset globalPosition) {
    for (final key in widget.readerTapExclusionKeys) {
      final context = key.currentContext;
      final renderObject = context?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) {
        continue;
      }
      final topLeft = renderObject.localToGlobal(Offset.zero);
      final rect = topLeft & renderObject.size;
      if (rect.contains(globalPosition)) {
        return true;
      }
    }
    return false;
  }

  bool _isReaderBodyPosition(Offset localPosition) {
    final renderObject = context.findRenderObject();
    if (renderObject is! RenderBox || !renderObject.hasSize) {
      return false;
    }

    final size = renderObject.size;
    final mediaPadding = MediaQuery.paddingOf(context);
    final toolbarVisible = widget.controller.toolbarVisible;
    const sideNavWidth = 52.0;
    const topChromeHeight = _topChromeHeight + _topChromeTapSlop;
    final bottomChromeHeight = mediaPadding.bottom +
        (widget.controller.toolbarExpanded ? 156.0 : 116.0);
    final topBoundary =
        toolbarVisible ? mediaPadding.top + topChromeHeight : mediaPadding.top;
    final bottomBoundary = size.height -
        (toolbarVisible ? bottomChromeHeight : mediaPadding.bottom + 32.0);
    final inTopChrome = localPosition.dy <= topBoundary;
    final inBottomChrome = localPosition.dy >= bottomBoundary;
    final inLeftNav = toolbarVisible &&
        widget.controller.currentChapterIndex > 0 &&
        localPosition.dx <= sideNavWidth &&
        localPosition.dy > topBoundary &&
        localPosition.dy < bottomBoundary;
    final inRightNav = toolbarVisible &&
        widget.controller.currentChapterIndex <
            widget.controller.chapterCount - 1 &&
        localPosition.dx >= size.width - sideNavWidth &&
        localPosition.dy > topBoundary &&
        localPosition.dy < bottomBoundary;

    return !inTopChrome && !inBottomChrome && !inLeftNav && !inRightNav;
  }

  Future<void> _syncBrightnessPreference() async {
    final revision = ++_brightnessSyncRevision;
    final configured = widget.readingBrightness;
    if (configured >= 0) {
      _currentBrightness = configured.clamp(0.05, 1.0);
      _queueBrightnessWrite(_currentBrightness);
      return;
    }

    await widget.brightnessController.resetBrightness();
    final current = await widget.brightnessController.getCurrentBrightness();
    if (!mounted || revision != _brightnessSyncRevision) return;
    _currentBrightness = current.clamp(0.05, 1.0);
  }

  void _queueBrightnessWrite(double value) {
    _pendingBrightness = value.clamp(0.05, 1.0);
    if (!_brightnessWriteInFlight) {
      unawaited(_drainBrightnessWrites());
    }
  }

  Future<void> _drainBrightnessWrites() async {
    _brightnessWriteInFlight = true;
    final controller = widget.brightnessController;
    while (_pendingBrightness != null) {
      final value = _pendingBrightness!;
      _pendingBrightness = null;
      await controller.setBrightness(value);
    }
    _brightnessWriteInFlight = false;
    if (_resetBrightnessAfterWrite) {
      _resetBrightnessAfterWrite = false;
      await controller.resetBrightness();
    }
  }

  void _handleBrightnessDragStart(DragStartDetails details) {
    _brightnessHudTimer?.cancel();
    setState(() => _showBrightnessHud = true);
  }

  void _handleBrightnessDragUpdate(DragUpdateDetails details) {
    final height = context.size?.height ?? 1;
    final delta = -(details.primaryDelta ?? 0) / height;
    final next = (_currentBrightness + delta).clamp(0.05, 1.0);
    if (next == _currentBrightness) return;
    setState(() {
      _currentBrightness = next;
      _showBrightnessHud = true;
    });
    _queueBrightnessWrite(next);
  }

  void _handleBrightnessDragEnd(DragEndDetails details) {
    widget.onBrightnessChanged?.call(_currentBrightness);
    _scheduleBrightnessHudHide();
  }

  void _handleBrightnessDragCancel() {
    widget.onBrightnessChanged?.call(_currentBrightness);
    _scheduleBrightnessHudHide();
  }

  void _scheduleBrightnessHudHide() {
    _brightnessHudTimer?.cancel();
    _brightnessHudTimer = Timer(const Duration(milliseconds: 500), () {
      if (mounted) setState(() => _showBrightnessHud = false);
    });
  }

  Widget _buildLineFocusOverlay(BuildContext context) {
    final theme = Theme.of(context);
    final dimColor = theme.colorScheme.surface.withValues(
      alpha: widget.lineFocusDimAmount.clamp(0.1, 0.65),
    );
    final boundaryColor = theme.colorScheme.onSurface.withValues(alpha: 0.08);

    return Positioned.fill(
      key: const Key('line-focus-overlay'),
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final lineCount =
                const {1, 3, 5}.contains(widget.lineFocusLineCount)
                    ? widget.lineFocusLineCount
                    : 3;
            final lineHeight = widget.lineFocusLineHeight.clamp(16.0, 96.0);
            final focusHeight = (lineHeight * lineCount + 12)
                .clamp(32.0, constraints.maxHeight * 0.8);
            final dimHeight = (constraints.maxHeight - focusHeight) / 2;

            return Stack(
              children: [
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: dimHeight,
                  child: ColoredBox(
                    key: const Key('line-focus-top-dim'),
                    color: dimColor,
                  ),
                ),
                Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  height: dimHeight,
                  child: ColoredBox(
                    key: const Key('line-focus-bottom-dim'),
                    color: dimColor,
                  ),
                ),
                Positioned(
                  top: dimHeight,
                  left: 0,
                  right: 0,
                  height: focusHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      border: Border.symmetric(
                        horizontal: BorderSide(color: boundaryColor),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  @override
  void dispose() {
    _shortTapTimer?.cancel();
    _brightnessHudTimer?.cancel();
    _clockTimer?.cancel();
    _batteryTimer?.cancel();
    _brightnessSyncRevision++;
    _pendingBrightness = null;
    if (_brightnessWriteInFlight) {
      _resetBrightnessAfterWrite = true;
    } else {
      unawaited(widget.brightnessController.resetBrightness());
    }
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      child: widget.readerBody,
      builder: (context, readerBody) {
        final mediaPadding = MediaQuery.paddingOf(context);
        final toolbarVisible = widget.controller.toolbarVisible;
        final toolbarExpanded = widget.controller.toolbarExpanded;
        final ttsBottomOffset =
            toolbarVisible ? (toolbarExpanded ? 152.0 : 108.0) : 44.0;

        return Stack(
          children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerDown: _handleReaderPointerDown,
                onPointerCancel: _handleReaderPointerCancel,
                onPointerUp: _handleReaderPointerUp,
                // 正文部件自己把系统安全区和“顶部留白”相加。这里不能再把
                // 整个顶栏高度塞进 MediaQuery，否则设置为 0 时仍会凭空多出
                // 84 px；顶栏本来就是可收起的半透明浮层，允许正文从其下方
                // 延伸才符合沉浸阅读的预期。
                child: readerBody!,
              ),
            ),
            if (widget.lineFocusEnabled) _buildLineFocusOverlay(context),
            Positioned.fill(
              child: AnimatedSlide(
                offset: toolbarVisible ? Offset.zero : const Offset(0, -0.06),
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: AnimatedOpacity(
                  opacity: toolbarVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  child: IgnorePointer(
                    ignoring: !toolbarVisible,
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: _handleReaderPointerDown,
                      onPointerCancel: _handleReaderPointerCancel,
                      onPointerUp: _handleReaderPointerUp,
                      child: widget.toolbarBuilder(),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: IgnorePointer(
                // 工具栏可见时淡出页脚：工具栏已展示章节号与进度条，
                // 两层实底叠在一起会削平底部圆角胶囊下沿。
                child: AnimatedOpacity(
                  key: const Key('reader-footer-opacity'),
                  opacity: toolbarVisible ? 0 : 1,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  child: ValueListenableBuilder<double>(
                    valueListenable: widget.controller.scrollPositionListenable,
                    builder: (context, _, __) {
                      final theme = Theme.of(context);
                      final progress = widget.controller.bookProgress;
                      final chapterCount = widget.controller.chapterCount;
                      final currentChapter = chapterCount > 0
                          ? widget.controller.currentChapterIndex + 1
                          : 0;

                      // 滚动模式下正文会一直滚到屏幕底边，这行字没有实底就会
                      // 压在最后一行正文上。上方用固定高度淡出带，下方文字、
                      // 进度条与安全区整块铺不透明纸色，不随底部安全区漂移。
                      final surface = theme.colorScheme.surface;
                      return Column(
                        key: const Key('reader-footer-bar'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox(
                            height: 18,
                            width: double.infinity,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    surface.withValues(alpha: 0),
                                    surface,
                                  ],
                                ),
                              ),
                            ),
                          ),
                          ColoredBox(
                            key: const Key('reader-footer-surface'),
                            color: surface,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                SafeArea(
                                  top: false,
                                  bottom: false,
                                  minimum: const EdgeInsets.symmetric(
                                      horizontal: 24),
                                  child: Padding(
                                    padding: const EdgeInsets.only(
                                        top: 6, bottom: 6),
                                    child: Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Flexible(
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                '第 $currentChapter / $chapterCount 章',
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: theme.colorScheme
                                                      .onSurfaceVariant,
                                                ),
                                              ),
                                              if (widget.footerShowRemaining &&
                                                  widget.footerRemainingLabel !=
                                                      null &&
                                                  widget.footerRemainingLabel!
                                                      .isNotEmpty) ...[
                                                Text(
                                                  ' · ',
                                                  style: theme
                                                      .textTheme.labelSmall
                                                      ?.copyWith(
                                                    color: theme.colorScheme
                                                        .onSurfaceVariant
                                                        .withValues(alpha: 0.6),
                                                  ),
                                                ),
                                                Flexible(
                                                  child: Text(
                                                    widget
                                                        .footerRemainingLabel!,
                                                    key: const Key(
                                                      'reader-footer-remaining',
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: theme
                                                        .textTheme.labelSmall
                                                        ?.copyWith(
                                                      color: theme.colorScheme
                                                          .onSurfaceVariant,
                                                      fontFeatures: const [
                                                        FontFeature
                                                            .tabularFigures(),
                                                      ],
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 12),
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (widget.footerShowTime &&
                                                _timeLabel.isNotEmpty) ...[
                                              Text(
                                                _timeLabel,
                                                key: const Key(
                                                  'reader-footer-time',
                                                ),
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: theme.colorScheme
                                                      .onSurfaceVariant,
                                                  fontFeatures: const [
                                                    FontFeature
                                                        .tabularFigures(),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                            ],
                                            if (widget.footerShowBattery &&
                                                _batteryLevel != null) ...[
                                              Icon(
                                                _batteryLevel! <= 15
                                                    ? Icons
                                                        .battery_alert_rounded
                                                    : _batteryLevel! <= 45
                                                        ? Icons
                                                            .battery_3_bar_rounded
                                                        : _batteryLevel! <= 80
                                                            ? Icons
                                                                .battery_5_bar_rounded
                                                            : Icons
                                                                .battery_full_rounded,
                                                size: 13,
                                                color: _batteryLevel! <= 15
                                                    ? theme.colorScheme.error
                                                    : theme.colorScheme
                                                        .onSurfaceVariant,
                                              ),
                                              const SizedBox(width: 2),
                                              Text(
                                                '$_batteryLevel%',
                                                key: const Key(
                                                  'reader-footer-battery',
                                                ),
                                                style: theme
                                                    .textTheme.labelSmall
                                                    ?.copyWith(
                                                  color: theme.colorScheme
                                                      .onSurfaceVariant,
                                                  fontFeatures: const [
                                                    FontFeature
                                                        .tabularFigures(),
                                                  ],
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                            ],
                                            Text(
                                              '${(progress * 100).round()}%',
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                color: theme.colorScheme
                                                    .onSurfaceVariant,
                                                fontWeight: FontWeight.w600,
                                                fontFeatures: const [
                                                  FontFeature.tabularFigures(),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: EdgeInsets.only(
                                      bottom: mediaPadding.bottom),
                                  child: LinearProgressIndicator(
                                    value: progress,
                                    minHeight: 2,
                                    backgroundColor: theme.colorScheme.onSurface
                                        .withValues(alpha: 0.08),
                                    valueColor: AlwaysStoppedAnimation(
                                      theme.colorScheme.primary
                                          .withValues(alpha: 0.7),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
            if (widget.autoScrollBar != null)
              Positioned(
                bottom: mediaPadding.bottom +
                    (toolbarVisible
                        ? (toolbarExpanded ? 160.0 : 116.0)
                        : 40.0),
                left: 16,
                right: 16,
                child: Center(child: widget.autoScrollBar!),
              ),
            if (widget.ttsMiniPlayer != null)
              Positioned(
                bottom: mediaPadding.bottom + ttsBottomOffset,
                left: 24,
                right: 24,
                child: AnimatedOpacity(
                  opacity: toolbarVisible ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutCubic,
                  child: IgnorePointer(
                    ignoring: !toolbarVisible,
                    child: widget.ttsMiniPlayer!,
                  ),
                ),
              ),
            if (widget.brightnessGestureEnabled && !toolbarVisible)
              Positioned(
                key: const Key('brightness-gesture-zone'),
                left: 0,
                top: mediaPadding.top,
                bottom: mediaPadding.bottom,
                width: 32,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: _handleBrightnessZoneTapUp,
                  onVerticalDragStart: _handleBrightnessDragStart,
                  onVerticalDragUpdate: _handleBrightnessDragUpdate,
                  onVerticalDragEnd: _handleBrightnessDragEnd,
                  onVerticalDragCancel: _handleBrightnessDragCancel,
                ),
              ),
            Positioned.fill(
              child: IgnorePointer(
                child: AnimatedOpacity(
                  opacity: _showBrightnessHud ? 1 : 0,
                  duration: const Duration(milliseconds: 120),
                  child: Center(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .inverseSurface
                            .withValues(alpha: 0.9),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 12,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.brightness_6,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onInverseSurface,
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '${(_currentBrightness * 100).round()}%',
                              style: TextStyle(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onInverseSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

enum _TapZoneAction { previous, next, toolbar }
