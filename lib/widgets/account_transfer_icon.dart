import 'package:flutter/material.dart';

/// أيقونة تحويل بين حسابين: شخصان وسهمان متعاكسان بلوني الاتجاه.
class AccountTransferIcon extends StatelessWidget {
  final double size;
  const AccountTransferIcon({super.key, this.size = 28});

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
    final scale = size.width / 48;
    canvas.save();
    canvas.scale(scale, size.height / 36);

    final person = Paint()..color = const Color(0xFF673AB7);
    // الشخص الأيسر
    canvas.drawCircle(const Offset(8, 11), 5, person);
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(1, 19, 14, 15), const Radius.circular(6)),
      person,
    );
    // الشخص الأيمن
    canvas.drawCircle(const Offset(40, 11), 5, person);
    canvas.drawRRect(
      RRect.fromRectAndRadius(const Rect.fromLTWH(33, 19, 14, 15), const Radius.circular(6)),
      person,
    );

    // السهم العلوي: من اليسار إلى اليمين (أخضر).
    final green = Paint()
      ..color = Colors.green.shade600
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round;
    final top = Path()
      ..moveTo(17, 9)
      ..quadraticBezierTo(24, 1, 32, 8);
    canvas.drawPath(top, green);
    final topHead = Path()
      ..moveTo(27, 3)
      ..lineTo(33, 8)
      ..lineTo(25, 10);
    canvas.drawPath(topHead, Paint()..color = Colors.green.shade600..style = PaintingStyle.fill);

    // السهم السفلي: من اليمين إلى اليسار (أحمر).
    final red = Paint()
      ..color = Colors.red.shade600
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3.2
      ..strokeCap = StrokeCap.round;
    final bottom = Path()
      ..moveTo(31, 28)
      ..quadraticBezierTo(24, 35, 16, 28);
    canvas.drawPath(bottom, red);
    final bottomHead = Path()
      ..moveTo(21, 25)
      ..lineTo(15, 28)
      ..lineTo(23, 31);
    canvas.drawPath(bottomHead, Paint()..color = Colors.red.shade600..style = PaintingStyle.fill);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
