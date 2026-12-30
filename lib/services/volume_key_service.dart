import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

enum VolumeKeyDirection { up, down }

abstract interface class ReaderVolumeKeyController {
  Stream<VolumeKeyDirection> get events;

  Future<void> setEnabled(bool enabled);
}

/// Android 硬件音量键翻页通道。
///
/// 仅在阅读页显式开启拦截且当前未在听书时接管音量键，
/// 避免在普通页面或朗读期间影响系统音量调节。
class VolumeKeyService implements ReaderVolumeKeyController {
  static const _channel = MethodChannel('yunchuang/volume_key');

  static final VolumeKeyService instance = VolumeKeyService._();

  final StreamController<VolumeKeyDirection> _controller =
      StreamController<VolumeKeyDirection>.broadcast();
  bool _handlerBound = false;

  VolumeKeyService._();

  bool get _isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  void _ensureHandlerBound() {
    if (_handlerBound || !_isSupported) return;
    _handlerBound = true;
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'onVolumeKey') return;
      final direction = call.arguments as String?;
      if (direction == 'up') {
        _controller.add(VolumeKeyDirection.up);
      } else if (direction == 'down') {
        _controller.add(VolumeKeyDirection.down);
      }
    });
  }

  @override
  Stream<VolumeKeyDirection> get events {
    _ensureHandlerBound();
    return _controller.stream;
  }

  @override
  Future<void> setEnabled(bool enabled) async {
    if (!_isSupported) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<void>('setEnabled', {'enabled': enabled});
    } on PlatformException {
      // 设备拒绝拦截时静默退回系统默认行为。
    } on MissingPluginException {
      // 测试环境或非 Android 宿主页无原生通道。
    }
  }
}
