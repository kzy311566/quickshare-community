import 'dart:ui' as ui;

import 'models.dart';

/// 读取本机屏幕分辨率与刷新率（房主画质决策用）。
///
/// 单独成文件的原因：`dart:ui` 只有 Flutter 引擎提供，把它隔离在这里可以让
/// `core/` 其余纯逻辑在无 Flutter 的环境下做静态检查/单测。
Future<ScreenInfo> detectScreenInfo() async {
  try {
    final view = ui.PlatformDispatcher.instance.views.first;
    final size = view.physicalSize;
    final refresh = view.display.refreshRate;
    return ScreenInfo(
      width: size.width.round().clamp(320, 7680).toInt(),
      height: size.height.round().clamp(240, 4320).toInt(),
      refreshRate: refresh > 0 ? refresh : 60,
    );
  } catch (_) {
    return const ScreenInfo(width: 1920, height: 1080, refreshRate: 60);
  }
}
