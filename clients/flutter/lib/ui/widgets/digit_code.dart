import 'package:flutter/material.dart';

import '../theme.dart';

/// 6 位数字码的方块展示（房主邀请 / 房间信息）。
class DigitCode extends StatelessWidget {
  const DigitCode({
    super.key,
    required this.code,
    this.slot = 44,
    this.gap = 8,
    this.accent = AppColors.primary,
  });

  final String code;
  final double slot;
  final double gap;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final List<String> chars = code.padRight(6, ' ').substring(0, 6).split('');
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          for (int i = 0; i < chars.length; i++) ...<Widget>[
            Container(
              width: slot,
              height: slot * 1.28,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: AppColors.paperHi,
                borderRadius: BorderRadius.circular(slot * 0.3),
                border: Border.all(color: AppColors.line),
              ),
              child: Text(
                chars[i].trim(),
                style: TextStyle(
                  fontSize: slot * 0.56,
                  fontWeight: FontWeight.w800,
                  color: accent,
                  height: 1.0,
                  fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                ),
              ),
            ),
            if (i != chars.length - 1) SizedBox(width: gap),
          ],
        ],
      ),
    );
  }
}
