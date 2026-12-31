import 'package:flutter/material.dart';

/// Vector cinema ticket mark matching `android/icon/matinee.svg`.
class MatineeTicket extends StatelessWidget {
  /// Creates a ticket icon sized to [width] (height keeps the 52:35 aspect).
  const MatineeTicket({super.key, this.width = 104, this.color});

  /// Logical width of the ticket.
  final double width;

  /// Fill color; defaults to the theme's accent (`colorScheme.primary`).
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final Color fill = color ?? Theme.of(context).colorScheme.primary;
    return ExcludeSemantics(
      child: CustomPaint(
        size: Size(width, width * (35.0 / 52.0)),
        painter: _TicketPainter(fill),
      ),
    );
  }
}

class _TicketPainter extends CustomPainter {
  const _TicketPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final double sx = size.width / 52.0;
    final double sy = size.height / 35.0;
    canvas.save();
    canvas.scale(sx, sy);
    canvas.translate(-28.0, -36.5);

    final Path path = Path()
      ..fillType = PathFillType.evenOdd
      ..moveTo(32.40, 36.50)
      ..lineTo(40.30, 36.50)
      ..arcToPoint(
        const Offset(44.70, 36.50),
        radius: const Radius.circular(2.20),
        clockwise: false,
      )
      ..lineTo(75.60, 36.50)
      ..arcToPoint(
        const Offset(80.00, 40.90),
        radius: const Radius.circular(4.40),
      )
      ..lineTo(80.00, 49.20)
      ..arcToPoint(
        const Offset(80.00, 58.80),
        radius: const Radius.circular(4.80),
        clockwise: false,
      )
      ..lineTo(80.00, 67.10)
      ..arcToPoint(
        const Offset(75.60, 71.50),
        radius: const Radius.circular(4.40),
      )
      ..lineTo(44.70, 71.50)
      ..arcToPoint(
        const Offset(40.30, 71.50),
        radius: const Radius.circular(2.20),
        clockwise: false,
      )
      ..lineTo(32.40, 71.50)
      ..arcToPoint(
        const Offset(28.00, 67.10),
        radius: const Radius.circular(4.40),
      )
      ..lineTo(28.00, 58.80)
      ..arcToPoint(
        const Offset(28.00, 49.20),
        radius: const Radius.circular(4.80),
        clockwise: false,
      )
      ..lineTo(28.00, 40.90)
      ..arcToPoint(
        const Offset(32.40, 36.50),
        radius: const Radius.circular(4.40),
      )
      ..close()
      // Perforation holes.
      ..addOval(
        Rect.fromCircle(center: const Offset(42.50, 46.80), radius: 1.45),
      )
      ..addOval(
        Rect.fromCircle(center: const Offset(42.50, 54.00), radius: 1.45),
      )
      ..addOval(
        Rect.fromCircle(center: const Offset(42.50, 61.20), radius: 1.45),
      )
      // Rounded play triangle.
      ..moveTo(54.53, 48.35)
      ..quadraticBezierTo(54.53, 46.60, 56.04, 47.48)
      ..lineTo(65.74, 53.12)
      ..quadraticBezierTo(67.26, 54.00, 65.74, 54.88)
      ..lineTo(56.04, 60.52)
      ..quadraticBezierTo(54.53, 61.40, 54.53, 59.65)
      ..close();

    canvas.drawPath(path, Paint()..color = color);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_TicketPainter oldDelegate) => color != oldDelegate.color;
}
