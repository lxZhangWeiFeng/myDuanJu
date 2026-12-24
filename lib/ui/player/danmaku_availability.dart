import 'package:flutter/material.dart';

class DanmakuAvailabilityPainter extends CustomPainter {
  const DanmakuAvailabilityPainter(this.values);

  final List<double> values;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.isEmpty || size.width <= 0 || size.height <= 0) return;
    final paint = Paint()
      ..color = Colors.white.withValues(alpha: .34)
      ..style = PaintingStyle.fill;
    final width = size.width / values.length;
    for (var index = 0; index < values.length; index++) {
      final amount = values[index].clamp(0.0, 1.0);
      final height = 2 + size.height * .32 * amount;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(
            index * width,
            size.height - height,
            (width - .75).clamp(.5, width),
            height,
          ),
          const Radius.circular(1),
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant DanmakuAvailabilityPainter oldDelegate) =>
      oldDelegate.values != values;
}
