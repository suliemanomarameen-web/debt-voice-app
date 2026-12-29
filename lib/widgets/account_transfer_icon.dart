import 'package:flutter/material.dart';

/// أيقونة تحويل دائرية بسهم أخضر وسهم أحمر متعاكسين.
class AccountTransferIcon extends StatelessWidget {
  final double size;
  const AccountTransferIcon({super.key, this.size = 30});

  @override
  Widget build(BuildContext context) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(painter: _AccountTransferPainter()),
      );
}

class _AccountTransferPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 48, size.height / 48);

    final greenPath = Path()
      ..moveTo(10, 22)
      ..cubicTo(10, 13, 17, 7, 26, 7)
      ..cubicTo(31, 7, 35, 9, 38, 13);
    final redPath = Path()
      ..moveTo(38, 26)
      ..cubicTo(38, 35, 31, 41, 22, 41)
      ..cubicTo(17, 41, 13, 39, 10, 35);

    final outline = Paint()
      ..color = Colors.white.withOpacity(0.95)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 9
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(greenPath, outline);
    canvas.drawPath(redPath, outline);

    final green = Paint()
      ..color = const Color(0xFF16D65A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final red = Paint()
      ..color = const Color(0xFFFF4545)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(greenPath, green);
    canvas.drawPath(redPath, red);

    final greenHead = Path()
      ..moveTo(29, 4)
      ..lineTo(42, 13)
      ..lineTo(27, 17)
      ..close();
    final redHead = Path()
      ..moveTo(19, 44)
      ..lineTo(6, 35)
      ..lineTo(21, 31)
      ..close();
    canvas.drawPath(greenHead, Paint()..color = const Color(0xFF16D65A));
    canvas.drawPath(redHead, Paint()..color = const Color(0xFFFF4545));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
