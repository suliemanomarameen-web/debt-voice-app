import 'package:flutter/material.dart';

/// أيقونة التحويل بين حسابين: شخصان وسهمان متعاكسان بلوني الاتجاه.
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
    canvas.scale(size.width / 48, size.height / 40);

    final person = Paint()..color = const Color(0xFF512DA8);
    canvas.drawCircle(const Offset(8, 10), 5.8, person);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(1, 18, 14, 20),
        const Radius.circular(6),
      ),
      person,
    );
    canvas.drawCircle(const Offset(40, 10), 5.8, person);
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        const Rect.fromLTWH(33, 18, 14, 20),
        const Radius.circular(6),
      ),
      person,
    );

    final outline = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final top = Path()
      ..moveTo(17, 7)
      ..cubicTo(21, 1, 28, 1, 32, 7);
    final bottom = Path()
      ..moveTo(31, 32)
      ..cubicTo(27, 38, 20, 38, 16, 32);
    canvas.drawPath(top, outline);
    canvas.drawPath(bottom, outline);

    final green = Paint()
      ..color = const Color(0xFF00A152)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(top, green);
    canvas.drawPath(
      Path()
        ..moveTo(26, 3)
        ..lineTo(33, 7)
        ..lineTo(25, 10),
      Paint()..color = const Color(0xFF00A152),
    );

    final red = Paint()
      ..color = const Color(0xFFE53935)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 4.6
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas.drawPath(bottom, red);
    canvas.drawPath(
      Path()
        ..moveTo(22, 29)
        ..lineTo(15, 32)
        ..lineTo(23, 35),
      Paint()..color = const Color(0xFFE53935),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
