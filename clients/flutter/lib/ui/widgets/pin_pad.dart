import 'package:flutter/material.dart';

import '../theme.dart';
import 'squircle_card.dart';

/// 电视遥控器友好的大号数字键盘（D-pad 焦点移动 + OK 输入）。
class PinPad extends StatelessWidget {
  const PinPad({
    super.key,
    required this.onDigit,
    required this.onBackspace,
    required this.onClear,
  });

  final ValueChanged<String> onDigit;
  final VoidCallback onBackspace;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    const List<List<String>> rows = <List<String>>[
      <String>['1', '2', '3'],
      <String>['4', '5', '6'],
      <String>['7', '8', '9'],
    ];
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final List<String> row in rows) ...<Widget>[
          Row(
            children: <Widget>[
              for (int i = 0; i < row.length; i++) ...<Widget>[
                Expanded(
                  child: _PinKey(
                    key: ValueKey<String>('pin-${row[i]}'),
                    label: row[i],
                    autofocus: row[i] == '1',
                    onTap: () => onDigit(row[i]),
                  ),
                ),
                if (i != row.length - 1) const SizedBox(width: 12),
              ],
            ],
          ),
          const SizedBox(height: 12),
        ],
        Row(
          children: <Widget>[
            Expanded(
              child: _PinKey(
                key: const ValueKey<String>('pin-clear'),
                label: '清空',
                onTap: onClear,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _PinKey(
                key: const ValueKey<String>('pin-0'),
                label: '0',
                onTap: () => onDigit('0'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _PinKey(
                key: const ValueKey<String>('pin-backspace'),
                icon: Icons.backspace_outlined,
                onTap: onBackspace,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PinKey extends StatelessWidget {
  const _PinKey({
    super.key,
    this.label,
    this.icon,
    required this.onTap,
    this.autofocus = false,
  });

  final String? label;
  final IconData? icon;
  final VoidCallback onTap;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 60,
      child: SquircleCard(
        onTap: onTap,
        autofocus: autofocus,
        padding: EdgeInsets.zero,
        radius: 16,
        shadow: false,
        child: Center(
          child: icon != null
              ? Icon(icon, size: 24, color: AppColors.inkSoft)
              : Text(
                  label ?? '',
                  style: TextStyle(
                    fontSize: (label?.length ?? 0) > 1 ? 16 : 24,
                    fontWeight: FontWeight.w700,
                    color: AppColors.ink,
                  ),
                ),
        ),
      ),
    );
  }
}
