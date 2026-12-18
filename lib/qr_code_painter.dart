import 'package:flutter/material.dart';
import 'package:qr/qr.dart';

class QrCodePainter extends CustomPainter {
  const QrCodePainter(this.image);
  final QrImage image;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white);
    final module = (size.shortestSide / (image.moduleCount + 8))
        .floorToDouble();
    final start = ((size.shortestSide - image.moduleCount * module) / 2)
        .floorToDouble();
    final paint = Paint()
      ..color = Colors.black
      ..isAntiAlias = false;
    for (var row = 0; row < image.moduleCount; row++) {
      for (var col = 0; col < image.moduleCount; col++) {
        if (image.isDark(row, col)) {
          canvas.drawRect(
            Rect.fromLTWH(
              start + col * module,
              start + row * module,
              module,
              module,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(covariant QrCodePainter oldDelegate) =>
      oldDelegate.image != image;
}
