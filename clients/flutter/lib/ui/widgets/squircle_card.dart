import 'package:flutter/material.dart';

import '../theme.dart';

/// 纸面卡片：大圆角、细描边、柔和投影；可点击时带键盘焦点环与 Ink 水波。
class SquircleCard extends StatelessWidget {
  const SquircleCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(20),
    this.color = AppColors.paper,
    this.radius = AppTheme.radius,
    this.border,
    this.borderColor,
    this.gradient,
    this.shadow = true,
    this.expand = false,
    this.autofocus = false,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final Color color;
  final double radius;
  final Border? border;
  final Color? borderColor;
  final Gradient? gradient;
  final bool shadow;
  final bool expand;
  final bool autofocus;

  BoxDecoration _decoration(BuildContext context, {Color? forcedBorder, bool focused = false}) {
    final Color edge = forcedBorder ?? borderColor ?? AppColors.line;
    return BoxDecoration(
      color: gradient == null ? color : null,
      gradient: gradient,
      borderRadius: BorderRadius.circular(radius),
      border: border ?? Border.all(color: focused ? AppColors.primary : edge, width: focused ? 1.8 : 1),
      boxShadow: <BoxShadow>[
        if (shadow) ...AppTheme.softShadow,
        if (focused) BoxShadow(color: AppColors.primary.withValues(alpha: 0.24), blurRadius: 0, spreadRadius: 3),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (onTap == null) {
      return Container(
        width: expand ? double.infinity : null,
        padding: padding,
        decoration: _decoration(context),
        child: child,
      );
    }
    return _TappableCard(
      onTap: onTap!,
      padding: padding,
      radius: radius,
      expand: expand,
      autofocus: autofocus,
      decorationBuilder: (bool focused) => _decoration(context, focused: focused),
      child: child,
    );
  }
}

class _TappableCard extends StatefulWidget {
  const _TappableCard({
    required this.onTap,
    required this.padding,
    required this.radius,
    required this.expand,
    required this.autofocus,
    required this.decorationBuilder,
    required this.child,
  });

  final VoidCallback onTap;
  final EdgeInsetsGeometry padding;
  final double radius;
  final bool expand;
  final bool autofocus;
  final BoxDecoration Function(bool focused) decorationBuilder;
  final Widget child;

  @override
  State<_TappableCard> createState() => _TappableCardState();
}

class _TappableCardState extends State<_TappableCard> {
  final FocusNode _focusNode = FocusNode(debugLabel: 'SquircleCard');
  bool _focused = false;

  @override
  void initState() {
    super.initState();
    _focusNode.addListener(_onFocus);
  }

  void _onFocus() {
    if (_focused == _focusNode.hasFocus) return;
    setState(() => _focused = _focusNode.hasFocus);
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocus);
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final BorderRadius borderRadius = BorderRadius.circular(widget.radius);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      width: widget.expand ? double.infinity : null,
      decoration: widget.decorationBuilder(_focused),
      child: Material(
        color: Colors.transparent,
        borderRadius: borderRadius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          focusNode: _focusNode,
          autofocus: widget.autofocus,
          borderRadius: borderRadius,
          onTap: widget.onTap,
          focusColor: Colors.transparent,
          hoverColor: AppColors.primary.withValues(alpha: 0.035),
          splashColor: AppColors.primary.withValues(alpha: 0.12),
          highlightColor: AppColors.primary.withValues(alpha: 0.05),
          child: Padding(padding: widget.padding, child: widget.child),
        ),
      ),
    );
  }
}

/// 主/次按钮：主按钮为品牌蓝渐变、白色文字；带加载态。
class PillButton extends StatelessWidget {
  const PillButton({
    super.key,
    required this.label,
    this.onPressed,
    this.icon,
    this.filled = true,
    this.busy = false,
    this.expand = false,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool filled;
  final bool busy;
  final bool expand;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    final Color foreground = filled ? Colors.white : AppColors.ink;

    final Widget content = AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      child: busy
          ? SizedBox(
              key: const ValueKey<String>('busy'),
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                strokeWidth: 2.4,
                color: filled ? Colors.white : AppColors.primary,
              ),
            )
          : Row(
              key: ValueKey<String>(label),
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                if (icon != null) ...<Widget>[
                  Icon(icon, size: 20),
                  const SizedBox(width: 8),
                ],
                Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
              ],
            ),
    );

    if (filled) {
      final Widget button = AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        decoration: BoxDecoration(
          gradient: enabled ? AppColors.brandVivid : null,
          color: enabled ? null : AppColors.lineSoft,
          borderRadius: BorderRadius.circular(AppTheme.radiusS),
          boxShadow: enabled ? AppTheme.blueShadow : null,
        ),
        child: FilledButton(
          onPressed: busy ? null : onPressed,
          autofocus: autofocus,
          style: FilledButton.styleFrom(
            backgroundColor: Colors.transparent,
            disabledBackgroundColor: Colors.transparent,
            foregroundColor: foreground,
            disabledForegroundColor: enabled ? foreground : AppColors.inkFaint,
            shadowColor: Colors.transparent,
            minimumSize: const Size(0, 54),
            padding: const EdgeInsets.symmetric(horizontal: 22),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppTheme.radiusS),
            ),
          ),
          child: content,
        ),
      );
      return expand ? SizedBox(width: double.infinity, child: button) : button;
    }

    final Widget button = OutlinedButton(
      onPressed: busy ? null : onPressed,
      autofocus: autofocus,
      style: OutlinedButton.styleFrom(
        foregroundColor: foreground,
        backgroundColor: AppColors.paper,
        side: const BorderSide(color: AppColors.line),
        minimumSize: const Size(0, 54),
        padding: const EdgeInsets.symmetric(horizontal: 22),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppTheme.radiusS),
        ),
      ),
      child: content,
    );
    return expand ? SizedBox(width: double.infinity, child: button) : button;
  }
}

/// 小号状态胶囊（连接状态/画质等）。
class StatusChip extends StatelessWidget {
  const StatusChip({
    super.key,
    required this.label,
    this.color = AppColors.primary,
    this.icon,
    this.dot = false,
    this.onTap,
  });

  final String label;
  final Color color;
  final IconData? icon;
  final bool dot;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final Widget chip = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (dot) ...<Widget>[
            Container(
              width: 7,
              height: 7,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          if (icon != null) ...<Widget>[
            Icon(icon, size: 14, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(color: color, fontSize: 12, fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
    if (onTap == null) return chip;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(999),
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: chip,
      ),
    );
  }
}
