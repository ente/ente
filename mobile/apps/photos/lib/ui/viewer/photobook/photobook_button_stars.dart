import "dart:math" as math;

import "package:flutter/widgets.dart";
import "package:photos/ui/viewer/photobook/book_binding.dart";

class PhotobookButtonStars extends StatelessWidget {
  const PhotobookButtonStars({super.key, required this.child});

  final Widget child;

  static final _twinkle = CurveTween(curve: const Interval(0, 1600 / 2300));

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        child,
        Positioned(
          top: -5,
          right: -9,
          child: IgnorePointer(
            child: RepaintBoundary(
              child: RepeatingAnimationBuilder<double>(
                animatable: _twinkle,
                duration: const Duration(milliseconds: 2300),
                paused: MediaQuery.disableAnimationsOf(context),
                builder: (context, phase, _) => CustomPaint(
                  size: const Size(18, 21),
                  painter: _StarsPainter(phase),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _StarsPainter extends CustomPainter {
  const _StarsPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    for (final (center, radius, angle, phase, color) in const [
      (Offset(5.5, 5.5), 5.0, 8, 0.0, Color(0xffffd351)),
      (Offset(15.2, 16), 2.8, -9, .4, Color(0xffffffff)),
    ]) {
      final glow = .5 + .5 * math.cos(2 * math.pi * (progress - phase));
      canvas.save();
      canvas.translate(center.dx, center.dy);
      canvas.rotate(angle * math.pi / 180);
      canvas.scale(radius * (.78 + .22 * glow));
      canvas.drawPath(
        BookStars.gleam,
        Paint()..color = color.withValues(alpha: .55 + .45 * glow),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_StarsPainter oldDelegate) =>
      oldDelegate.progress != progress;
}
