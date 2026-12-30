import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

abstract interface class ReaderDeviceStatusProvider {
  /// 返回 0–100 的设备电量百分比；当前平台不支持或无法读取时返回 null。
  Future<int?> getBatteryLevel();
}

/// 轻量设备状态服务（当前用于阅读页沉浸页脚展示 Android 电量，无需额外插件依赖）。
class DeviceStatusService implements ReaderDeviceStatusProvider {
  static const _channel = MethodChannel('yunchuang/device_status');

  const DeviceStatusService();

  bool get _isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<int?> getBatteryLevel() async {
    if (!_isSupported) return null;
    try {
      final level = await _channel.invokeMethod<int>('getBatteryLevel');
      if (level == null || level < 0 || level > 100) return null;
      return level;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }
}
