import 'package:flutter/services.dart';

/// Android 平台能力（前台保活服务 / 省电设置跳转）。
///
/// 通过 MethodChannel 调用 `platform/android/.../MainActivity.kt`。
/// 非 Android 平台全部安全降级（no-op / false）。
class PlatformBridge {
  PlatformBridge._();

  static const MethodChannel _channel = MethodChannel('quickshare/platform');

  /// 进入房间时开启前台保活（常驻通知 + wakelock + wifilock）。
  /// [screenCapture] 为 true 时（房主共享屏幕）额外声明 mediaProjection 类型，
  /// Android 14+ 采集期间缺少该类型会被系统拒绝。
  static Future<void> startSession(String title, {bool screenCapture = false}) async {
    try {
      await _channel.invokeMethod<void>('startSession', <String, dynamic>{
        'title': title,
        'screenCapture': screenCapture,
      });
    } on PlatformException {
      // 平台未实现时忽略
    } on MissingPluginException {
      // Windows / 其他平台忽略
    }
  }

  static Future<void> stopSession() async {
    try {
      await _channel.invokeMethod<void>('stopSession');
    } on PlatformException {
      // ignore
    } on MissingPluginException {
      // ignore
    }
  }

  /// 是否已豁免电池优化（Android 6+；其他平台视为 true）
  static Future<bool> isIgnoringBatteryOptimizations() async {
    try {
      final result = await _channel.invokeMethod<bool>('isIgnoringBatteryOptimizations');
      return result ?? true;
    } on PlatformException {
      return true;
    } on MissingPluginException {
      return true;
    }
  }

  static Future<void> openBatteryOptimizationSettings() async {
    try {
      await _channel.invokeMethod<void>('openBatteryOptimizationSettings');
    } on PlatformException {
      // ignore
    } on MissingPluginException {
      // ignore
    }
  }
}
