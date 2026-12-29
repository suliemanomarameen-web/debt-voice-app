import 'package:flutter/material.dart';

/// أيقونة تحويل بين حسابين بسهمين متعاكسين باللونين الأحمر والأخضر.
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
    const red = Color(0xFFE53935);
    const green = Color(0xFF20A44A);
    final redPath = Path()
      ..moveTo(8, 19)
      ..lineTo(8, 15)
      ..quadraticBezierTo(8, 8, 15, 8)
      ..lineTo(35, 8);
    final greenPath = Path()
      ..moveTo(40, 29)
      ..lineTo(40, 33)
      ..quadraticBezierTo(40, 40, 33, 40)
      ..lineTo(13, 40);
    final outline = Paint()
      ..color = Colors.white.withOpacity(0.95)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(redPath, outline);
    canvas.drawPath(greenPath, outline);
    final redPaint = Paint()
      ..color = red
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final greenPaint = Paint()
      ..color = green
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(redPath, redPaint);
    canvas.drawPath(greenPath, greenPaint);
    canvas.drawPath(
      Path()..moveTo(34, 1)..lineTo(46, 8)..lineTo(34, 15)..close(),
      Paint()..color = red,
    );
    canvas.drawPath(
      Path()..moveTo(14, 33)..lineTo(2, 40)..lineTo(14, 47)..close(),
      Paint()..color = green,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
