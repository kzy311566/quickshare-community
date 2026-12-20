import 'package:flutter_test/flutter_test.dart';
import 'package:quickshare_app/core/models.dart';
import 'package:quickshare_app/core/quality.dart';

void main() {
  group('QualityAdvisor.recommend', () {
    test('2K240 + 100Mbps → 原画（PROTOCOL §6 示例，码率优先）', () {
      final rec = QualityAdvisor.recommend(
        screen: const ScreenInfo(width: 2560, height: 1440, refreshRate: 240),
        uplinkMbps: 100,
      );
      expect(rec.layer, QsLayer.q);
      expect(rec.budgetKbps, 70000);
      expect(rec.fps, 120); // min(240, q.maxFps=120, 120)
      expect(rec.height, 1440); // 被屏幕高度裁剪，不升采样
      expect(rec.width, 2560);
    });

    test('1080p + 20Mbps → 高清（预算 14Mbps，原画 30Mbps 超预算）', () {
      final rec = QualityAdvisor.recommend(
        screen: const ScreenInfo(width: 1920, height: 1080, refreshRate: 60),
        uplinkMbps: 20,
      );
      expect(rec.layer, QsLayer.hd);
      expect(rec.budgetKbps, 14000);
      expect(rec.fps, 60);
    });

    test('1080p + 8Mbps → 流畅（高清 8Mbps > 5.6Mbps 预算）', () {
      final rec = QualityAdvisor.recommend(
        screen: const ScreenInfo(width: 1920, height: 1080, refreshRate: 60),
        uplinkMbps: 8,
      );
      expect(rec.layer, QsLayer.sd);
      expect(rec.budgetKbps, 5600);
    });

    test('自定义上限生效（maxHeight/maxFps/maxBitrate）', () {
      final rec = QualityAdvisor.recommend(
        screen: const ScreenInfo(width: 2560, height: 1440, refreshRate: 240),
        uplinkMbps: 100,
        caps: const QualityCaps(maxHeight: 720, maxFps: 30, maxBitrateKbps: 2500),
      );
      expect(rec.height, 720);
      expect(rec.fps, 30);
      expect(rec.bitrateKbps, 2500);
    });
  });

  group('QualityAdvisor.publishLayers（只发布选中档及以下）', () {
    const screen = ScreenInfo(width: 2560, height: 1440, refreshRate: 240);

    test('原画 → q + hd + sd（按档位降序、无重复）', () {
      final rec = QualityAdvisor.recommend(screen: screen, uplinkMbps: 100);
      final layers = QualityAdvisor.publishLayers(recommendation: rec, screen: screen);
      expect(layers.map((e) => e.id).toList(), <QsLayer>[QsLayer.q, QsLayer.hd, QsLayer.sd]);
      expect(layers.map((e) => e.id).toSet().length, layers.length);
    });

    test('高清 → 只发 hd + sd', () {
      final rec = QualityAdvisor.recommend(screen: screen, uplinkMbps: 20);
      expect(rec.layer, QsLayer.hd);
      final layers = QualityAdvisor.publishLayers(recommendation: rec, screen: screen);
      expect(layers.map((e) => e.id).toList(), <QsLayer>[QsLayer.hd, QsLayer.sd]);
    });

    test('自定义上限会裁剪每一层的分辨率与帧率', () {
      final rec = QualityAdvisor.recommend(screen: screen, uplinkMbps: 100);
      final layers = QualityAdvisor.publishLayers(
        recommendation: rec,
        screen: screen,
        caps: const QualityCaps(maxHeight: 720, maxFps: 30),
      );
      for (final layer in layers) {
        expect(layer.maxHeight <= 720, isTrue);
        expect(layer.maxFps <= 30, isTrue);
      }
    });
  });

  group('QualityAdvisor.clampLayer', () {
    const available = <QsLayer>[QsLayer.q, QsLayer.hd, QsLayer.sd];

    test('auto 取最高可用层', () {
      expect(QualityAdvisor.clampLayer(QsLayer.auto, QsLayer.hd, available), QsLayer.q);
    });

    test('超过上限被裁剪', () {
      expect(QualityAdvisor.clampLayer(QsLayer.q, QsLayer.hd, available), QsLayer.hd);
    });

    test('不可用层回落到最高的可用低档', () {
      expect(
        QualityAdvisor.clampLayer(QsLayer.hd, QsLayer.q, <QsLayer>[QsLayer.sd]),
        QsLayer.sd,
      );
    });
  });
}
