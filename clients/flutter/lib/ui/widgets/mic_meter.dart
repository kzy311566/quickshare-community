import 'package:flutter/material.dart';

import '../theme.dart';

/// 5 根波形：由音频电平驱动（0..1）。
class MicMeter extends StatelessWidget {
  const MicMeter({
    super.key,
    required this.level,
    this.enabled = true,
    this.bars = 5,
    this.height = 24,
    this.width = 4,
  });

  final double level;
  final bool enabled;
  final int bars;
  final double height;
  final double width;

  @override
  Widget build(BuildContext context) {
    final double value = enabled ? level.clamp(0.0, 1.0) : 0.0;
    final Color color = value > 0.82 ? AppColors.accent : AppColors.mint;
    return Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        for (int i = 0; i < bars; i++) ...<Widget>[
          AnimatedContainer(
            duration: const Duration(milliseconds: 90),
            width: width,
            height: _barHeight(i, value),
            decoration: BoxDecoration(
              color: enabled ? color : AppColors.line,
              borderRadius: BorderRadius.circular(999),
            ),
          ),
          if (i != bars - 1) const SizedBox(width: 3),
        ],
      ],
    );
  }

  double _barHeight(int index, double value) {
    final double center = (bars - 1) / 2;
    final double distance = (index - center).abs() / (center == 0 ? 1 : center);
    final double factor = (1 - distance * 0.55) * (0.25 + value * 0.75);
    return (height * factor).clamp(4.0, height);
  }
}
