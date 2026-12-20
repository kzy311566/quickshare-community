import 'dart:math' as math;

import 'models.dart';

/// 画质决策（docs/PROTOCOL.md §6）。
///
/// 规则：
///  1. `budgetKbps = uplinkMbps * 1000 * 0.70`（留 30% 余量）；
///  2. 从高档到低档选第一个 `bitrateKbps <= budget` 且 `height <= 屏幕高度` 的档位；
///  3. 都超预算 → sd 并提示；
///  4. fps = min(屏幕刷新率, 档位 maxFps, 自定义上限, 120)；
///  5. **只发布选中档及以下**（房主上行不被三档同时占满）。
class QualityAdvisor {
  QualityAdvisor._();

  static const double budgetRatio = 0.70;
  static const int hardMaxFps = 120;

  static QualityRecommendation recommend({
    required ScreenInfo screen,
    required double uplinkMbps,
    List<LayerSpec> layers = LayerSpec.defaults,
    QualityCaps caps = QualityCaps.none,
    QsLayer ceiling = QsLayer.q,
  }) {
    final budget = math.max(0.0, uplinkMbps * 1000 * budgetRatio);
    final ordered = <LayerSpec>[...layers]..sort((a, b) => b.bitrateKbps.compareTo(a.bitrateKbps));
    final effective = ordered.map((l) => _applyCaps(l, caps)).toList(growable: false);

    LayerSpec? chosen;
    var reason = '';
    for (final layer in effective) {
      if (layer.id.order > ceiling.order) continue;
      // 高檔位在低分辨率屏幕上会被裁到屏幕高度（不是升采样），因此不因 maxHeight 大于屏幕而跳过；
      // 例如 2K240 + 100Mbps 上行应选「原画」（PROTOCOL §6 示例）。
      if (layer.bitrateKbps <= budget) {
        chosen = layer;
        reason = '上行 ${uplinkMbps.toStringAsFixed(1)} Mbps，预算 ${budget.round()} kbps';
        break;
      }
    }
    if (chosen == null) {
      chosen = effective.last; // sd
      reason = '上行不足，已降到最低档（${uplinkMbps.toStringAsFixed(1)} Mbps）';
    }

    final fps = _clampFps(screen.refreshRate.round(), chosen.maxFps, caps.maxFps);
    final size = _targetSize(screen, chosen.maxHeight);
    return QualityRecommendation(
      layer: chosen.id,
      width: size.$1,
      height: size.$2,
      fps: fps,
      bitrateKbps: chosen.bitrateKbps,
      uplinkMbps: uplinkMbps,
      budgetKbps: budget.round(),
      reason: reason,
    );
  }

  /// 实际要发布的 simulcast 层：选中档 + 更低档（去重、保序、应用自定义上限）
  static List<LayerSpec> publishLayers({
    required QualityRecommendation recommendation,
    required ScreenInfo screen,
    List<LayerSpec> layers = LayerSpec.defaults,
    QualityCaps caps = QualityCaps.none,
  }) {
    final byId = <QsLayer, LayerSpec>{
      for (final layer in layers) layer.id: _applyCaps(layer, caps),
    };
    final result = <LayerSpec>[];
    for (final id in QsLayer.publishable) {
      if (id.order <= recommendation.layer.order) {
        final layer = byId[id];
        if (layer == null) continue;
        if (result.any((e) => e.id == id)) continue;
        result.add(layer.copyWith(
          maxHeight: math.min(layer.maxHeight, screen.height),
          maxFps: _clampFps(screen.refreshRate.round(), layer.maxFps, caps.maxFps),
        ));
      }
    }
    if (result.isEmpty) {
      result.add(_applyCaps(LayerSpec.defaults.last, caps));
    }
    return result;
  }

  static QsLayer clampLayer(QsLayer layer, QsLayer ceiling, List<QsLayer> available) {
    if (layer == QsLayer.auto) {
      return available.isEmpty ? QsLayer.sd : available.first;
    }
    final capped = layer.order > ceiling.order ? ceiling : layer;
    if (available.isEmpty || available.contains(capped)) return capped;
    final allowed = available.where((e) => e.order <= capped.order).toList()..sort((a, b) => b.order.compareTo(a.order));
    return allowed.isEmpty ? available.first : allowed.first;
  }

  static LayerSpec _applyCaps(LayerSpec layer, QualityCaps caps) {
    var maxHeight = layer.maxHeight;
    var maxFps = layer.maxFps;
    var bitrate = layer.bitrateKbps;
    final capHeight = caps.maxHeight;
    final capFps = caps.maxFps;
    final capBitrate = caps.maxBitrateKbps;
    if (capHeight != null && capHeight > 0) maxHeight = math.min(maxHeight, capHeight);
    if (capFps != null && capFps > 0) maxFps = math.min(maxFps, capFps);
    if (capBitrate != null && capBitrate > 0) bitrate = math.min(bitrate, capBitrate);
    return layer.copyWith(maxHeight: maxHeight, maxFps: maxFps, bitrateKbps: bitrate);
  }

  static int _clampFps(int refresh, int layerMax, int? capFps) {
    var fps = math.min(refresh <= 0 ? 60 : refresh, layerMax);
    if (capFps != null && capFps > 0) fps = math.min(fps, capFps);
    return math.max(1, math.min(fps, hardMaxFps));
  }

  /// 按屏幕宽高比与目标高度算出偶数宽高（编码器要求）
  static (int, int) _targetSize(ScreenInfo screen, int maxHeight) {
    final screenHeight = math.max(1, screen.height);
    final screenWidth = math.max(1, screen.width);
    final height = math.min(screenHeight, maxHeight <= 0 ? screenHeight : maxHeight);
    var width = (screenWidth * height / screenHeight).round();
    return (width - (width % 2), height - (height % 2));
  }
}
