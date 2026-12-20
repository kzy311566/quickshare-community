import 'package:flutter/material.dart';

import '../../core/models.dart';
import '../theme.dart';
import 'squircle_card.dart';

/// 画质选择（自动/原画/高清/流畅），以 2×2 卡片呈现，附档位说明。
class QualityPicker extends StatelessWidget {
  const QualityPicker({
    super.key,
    required this.value,
    required this.onChanged,
    this.available = const <QsLayer>[QsLayer.q, QsLayer.hd, QsLayer.sd],
    this.compact = false,
  });

  final QsLayer value;
  final ValueChanged<QsLayer> onChanged;
  final List<QsLayer> available;
  final bool compact;

  static const Map<QsLayer, String> labels = <QsLayer, String>{
    QsLayer.auto: '自动',
    QsLayer.q: '原画',
    QsLayer.hd: '高清',
    QsLayer.sd: '流畅',
  };

  static const Map<QsLayer, String> descriptions = <QsLayer, String>{
    QsLayer.auto: '跟随网络自动切换',
    QsLayer.q: '原始分辨率，最高画质',
    QsLayer.hd: '1080p，清晰又流畅',
    QsLayer.sd: '720p，最省流量',
  };

  static const Map<QsLayer, IconData> icons = <QsLayer, IconData>{
    QsLayer.auto: Icons.auto_awesome_rounded,
    QsLayer.q: Icons.hd_rounded,
    QsLayer.hd: Icons.high_quality_rounded,
    QsLayer.sd: Icons.speed_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final List<QsLayer> layers = <QsLayer>[
      QsLayer.auto,
      ...available.where((QsLayer l) => l != QsLayer.auto),
    ];
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int columns = compact ? 4 : (constraints.maxWidth >= 430 ? 4 : 2);
        const double gap = 10;
        final double itemWidth =
            ((constraints.maxWidth - gap * (columns - 1)) / columns).floorToDouble();
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final QsLayer layer in layers)
              SizedBox(
                width: itemWidth,
                child: _QualityOption(
                  layer: layer,
                  selected: value == layer,
                  compact: compact,
                  onTap: () => onChanged(layer),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _QualityOption extends StatelessWidget {
  const _QualityOption({
    required this.layer,
    required this.selected,
    required this.compact,
    required this.onTap,
  });

  final QsLayer layer;
  final bool selected;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return SquircleCard(
      onTap: onTap,
      padding: EdgeInsets.all(compact ? 12 : 14),
      radius: 18,
      shadow: false,
      color: selected ? AppColors.paperBlue : AppColors.paper,
      borderColor: selected ? AppColors.primary : AppColors.line,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: selected ? AppColors.primary : AppColors.paperHi,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  QualityPicker.icons[layer] ?? Icons.hd_rounded,
                  size: 18,
                  color: selected ? Colors.white : AppColors.inkSoft,
                ),
              ),
              const Spacer(),
              if (selected)
                const Icon(Icons.check_circle_rounded, color: AppColors.primary, size: 20),
            ],
          ),
          const SizedBox(height: 10),
          Text(
            QualityPicker.labels[layer] ?? layer.wire,
            style: TextStyle(
              fontSize: compact ? 13 : 15,
              fontWeight: FontWeight.w700,
              color: selected ? AppColors.primary : AppColors.ink,
            ),
          ),
          if (!compact) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              QualityPicker.descriptions[layer] ?? '',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: AppColors.inkSoft, height: 1.4),
            ),
          ],
        ],
      ),
    );
  }
}
