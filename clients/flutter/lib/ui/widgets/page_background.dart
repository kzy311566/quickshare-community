import 'package:flutter/material.dart';

/// 浅色纸面背景：墙面色 + 很淡的蓝/橙光晕，作为全部页面的统一底。
class PageBackground extends StatelessWidget {
  const PageBackground({super.key, required this.child, this.rich = true});

  final Widget child;
  final bool rich;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFFF5F8FD), Color(0xFFEAF0F9)],
        ),
      ),
      child: Stack(
        fit: StackFit.passthrough,
        children: <Widget>[
          if (rich)
            Positioned.fill(
              child: IgnorePointer(child: CustomPaint(painter: _BackdropPainter())),
            ),
          child,
        ],
      ),
    );
  }
}

class _BackdropPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    _blob(
      canvas,
      Offset(size.width * 0.92, -size.height * 0.05),
      size.width * 0.62,
      const Color(0xFF2F6DE4).withValues(alpha: 0.13),
    );
    _blob(
      canvas,
      Offset(-size.width * 0.08, size.height * 0.48),
      size.width * 0.55,
      const Color(0xFFE77D38).withValues(alpha: 0.06),
    );
    _blob(
      canvas,
      Offset(size.width * 0.78, size.height * 1.02),
      size.width * 0.55,
      const Color(0xFF5E8BF0).withValues(alpha: 0.08),
    );
  }

  void _blob(Canvas canvas, Offset center, double radius, Color color) {
    final rect = Rect.fromCircle(center: center, radius: radius);
    final paint = Paint()
      ..shader = RadialGradient(
        colors: <Color>[color, color.withValues(alpha: 0)],
      ).createShader(rect);
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant _BackdropPainter oldDelegate) => false;
}
