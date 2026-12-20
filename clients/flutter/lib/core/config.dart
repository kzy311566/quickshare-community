import 'dart:io' show Platform;

/// 自托管服务地址。没有构建参数时由用户首次启动填写。
///
/// 构建示例：
/// ```bash
/// flutter build apk --release --flavor phone \
///   --dart-define=QS_HOST=share.example.com \
///   --dart-define=QS_API_PORT=8080
/// ```
///
class AppConfig {
  AppConfig._();

  static const String host = String.fromEnvironment('QS_HOST', defaultValue: '');
  static const int apiPort = int.fromEnvironment('QS_API_PORT', defaultValue: 8080);
  static const bool isTv = bool.fromEnvironment('QS_IS_TV', defaultValue: false);
  static const bool useTls = bool.fromEnvironment('QS_TLS', defaultValue: false);
  static const String appVersion = '1.0.0';

  static String? endpoint;
  static bool get isConfigured => endpoint != null || host.isNotEmpty;

  static String? parseOrigin(String input) {
    final uri = Uri.tryParse(input.trim());
    if (uri == null || !['https', 'http'].contains(uri.scheme) ||
        uri.host.isEmpty || uri.userInfo.isNotEmpty || uri.hasQuery ||
        uri.hasFragment || (uri.path.isNotEmpty && uri.path != '/') ||
        uri.port < 1 || uri.port > 65535) {
      return null;
    }
    return uri.origin;
  }

  static bool get isAndroid => Platform.isAndroid;
  static bool get isWindows => Platform.isWindows;

  /// 协议里的 device 字段：android / androidtv / windows
  static String get deviceKind {
    if (isTv) return 'androidtv';
    if (Platform.isAndroid) return 'android';
    if (Platform.isWindows) return 'windows';
    return 'web';
  }

  static String get httpBase => endpoint ?? '${useTls ? 'https' : 'http'}://$host:$apiPort';
  static String get wsBase => '${httpBase.replaceFirst('http', 'ws')}/ws';

  /// 仅用于本地调试日志（不得进入 UI 文案）。
  static String get debugTarget => '$host:$apiPort';
}
