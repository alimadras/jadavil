import 'package:flutter/material.dart';

import 'package:jadavil/theme.dart';

/// Wraps [child] with a subtle diagonal micro-hatch drawn behind it. Two
/// overlapping line families (+45° and −45°) at low opacity give a "linen
/// weave" feel without needing an image asset.
class LinenBackground extends StatelessWidget {
  const LinenBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const Positioned.fill(
          child: RepaintBoundary(
            child: CustomPaint(painter: _LinenPainter()),
          ),
        ),
        child,
      ],
    );
  }
}

class _LinenPainter extends CustomPainter {
  const _LinenPainter();

  static const double _stride = 6.0;
  static const double _strokeWidth = 0.6;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = AppColors.primary.withValues(alpha: 0.055)
      ..strokeWidth = _strokeWidth
      ..style = PaintingStyle.stroke;

    final diag = size.width + size.height;
    // Down-right hatch (+45°).
    for (double d = -size.height; d < diag; d += _stride) {
      canvas.drawLine(Offset(d, 0), Offset(d + size.height, size.height), paint);
    }
    // Down-left hatch (−45°).
    for (double d = 0; d < diag; d += _stride) {
      canvas.drawLine(Offset(d, 0), Offset(d - size.height, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _LinenPainter oldDelegate) => false;
}
