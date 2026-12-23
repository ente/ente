import "dart:math" as math;
import "dart:ui" as ui;

import "package:flutter/widgets.dart";

void _gradient(
  Canvas canvas,
  Rect rect,
  Offset start,
  Offset end,
  List<Color> colors, [
  List<double>? stops,
]) {
  canvas.drawRect(
    rect,
    Paint()..shader = ui.Gradient.linear(start, end, colors, stops),
  );
}

class BookBoard extends CustomPainter {
  const BookBoard({required this.left, required this.cover});
  final bool left;
  final bool cover;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    final dip = cover ? 0.0 : w / 180;
    canvas.save();
    if (left) {
      canvas.translate(w, 0);
      canvas.scale(-1, 1);
    }
    final outline = Path()
      ..moveTo(0, dip)
      ..lineTo(w * .009, dip)
      ..lineTo(w * .014, dip * .85)
      ..lineTo(w * .021, dip * .15)
      ..lineTo(w * .027, 0)
      ..lineTo(w - 1, 0)
      ..quadraticBezierTo(w, 0, w, 1)
      ..lineTo(w, h - 1)
      ..quadraticBezierTo(w, h, w - 1, h)
      ..lineTo(w * .027, h)
      ..lineTo(w * .021, h - dip * .15)
      ..lineTo(w * .014, h - dip * .85)
      ..lineTo(w * .009, h - dip)
      ..lineTo(0, h - dip)
      ..close();
    canvas.drawShadow(outline, const Color(0x99000000), 6, false);
    canvas.clipPath(outline);
    _gradient(canvas, rect, rect.topCenter, rect.bottomCenter, const [
      Color(0xffece7dc),
      Color(0xffb3ac9c),
    ]);
    final board = Rect.fromLTRB(0, w / 360, w, h - w / 360);
    _gradient(canvas, board, board.topCenter, board.bottomCenter, const [
      Color(0xfffbf6ea),
      Color(0xffe3dac6),
    ]);
    _gradient(
      canvas,
      board,
      Offset.zero,
      Offset(w * .034, 0),
      [
        const Color(0xffd2ccbf),
        const Color(0xffcbc3b3),
        left ? const Color(0xffb5ac9c) : const Color(0xffe9e0cd),
        left ? const Color(0xffe5dcc9) : const Color(0xfff6efdf),
        const Color(0x00f6efdf),
      ],
      const [0, .265, .441, .706, 1],
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(BookBoard old) => left != old.left || cover != old.cover;
}

class BookSurface extends CustomPainter {
  const BookSurface({
    required this.left,
    required this.cover,
    required this.shade,
  });
  final bool left;
  final bool cover;
  final double shade;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final rect = Offset.zero & size;
    canvas.save();
    if (left) {
      canvas.translate(w, 0);
      canvas.scale(-1, 1);
    }
    if (cover) {
      const edgeShadow = [
        Color(0x14ffffff),
        Color(0x3d000000),
        Color(0x1a000000),
        Color(0x00000000),
      ];
      _gradient(
        canvas,
        rect,
        Offset.zero,
        Offset(w * .05, 0),
        const [
          Color(0x0effffff),
          Color(0x00ffffff),
          Color(0x0c000000),
          Color(0x10ffffff),
          Color(0x00ffffff),
        ],
        const [0, .56, .72, .84, 1],
      );
      _gradient(
        canvas,
        rect,
        Offset.zero,
        Offset(0, h * .0091),
        const [
          Color(0x30000000),
          Color(0x1affffff),
          Color(0x09ffffff),
          Color(0x00ffffff),
        ],
        const [0, .253, .516, 1],
      );
      _gradient(
        canvas,
        rect,
        Offset(w, 0),
        Offset(w * (left ? .9909 : .991), 0),
        left
            ? const [
                Color(0x30000000),
                Color(0x57ffffff),
                Color(0x1fffffff),
                Color(0x00ffffff),
              ]
            : edgeShadow,
        left ? const [0, .253, .516, 1] : const [0, .222, .522, 1],
      );
      _gradient(
        canvas,
        rect,
        Offset(0, h),
        Offset(0, h * (left ? .991 : .9895)),
        left
            ? edgeShadow
            : const [
                Color(0x14ffffff),
                Color(0x61000000),
                Color(0x29000000),
                Color(0x00000000),
              ],
        left ? const [0, .222, .522, 1] : const [0, .229, .495, 1],
      );
    } else {
      _gradient(
        canvas,
        rect,
        Offset.zero,
        Offset(w * .055, 0),
        left
            ? const [
                Color(0x181e1810),
                Color(0x101e1810),
                Color(0x061e1810),
                Color(0x001e1810),
              ]
            : const [
                Color(0x0c1e1810),
                Color(0x051e1810),
                Color(0x021e1810),
                Color(0x001e1810),
              ],
        const [0, .12, .45, 1],
      );
      canvas.drawRect(
        Rect.fromLTWH(0, 0, w / 360, h),
        Paint()
          ..color = left ? const Color(0x0a1e1810) : const Color(0x18ffffff),
      );
    }
    if (shade > 0) {
      _gradient(canvas, rect, Offset.zero, Offset(w, 0), [
        const Color(0xff221805).withValues(alpha: shade),
        const Color(0xff221805).withValues(alpha: shade * .27),
      ]);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(BookSurface old) =>
      left != old.left || cover != old.cover || shade != old.shade;
}

class BookStars extends CustomPainter {
  BookStars({
    required this.scale,
    required this.open,
    required this.clock,
    required this.light,
  }) : super(repaint: clock);
  final double scale;
  final double open;
  final Animation<double> clock;
  final bool light;

  static final gleam = Path()
    ..moveTo(0, -1.06)
    ..cubicTo(.12, -.31, .27, -.15, .84, 0)
    ..cubicTo(.27, .15, .12, .31, 0, 1.06)
    ..cubicTo(-.12, .31, -.27, .15, -.84, 0)
    ..cubicTo(-.27, -.15, -.12, -.31, 0, -1.06)
    ..close();

  @override
  bool hitTest(Offset position) => false;

  @override
  void paint(Canvas canvas, Size size) {
    const gold = Color(0xffffd351),
        pearl = Color(0xfffffdf2),
        mint = Color(0xff8aeda0);
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(scale);
    for (final (x, y, radius, angle, phase, color) in [
      (242, -277, 32, 12, .03, gold),
      (305, -233, 17, 5, .19, pearl),
      (154, -257, 11, -18, .47, mint),
      (-353, -84, 12, -8, .66, pearl),
      (355, -112, 12, 15, .23, const Color(0xffffea97)),
      (-260, 248, 25, 9, .40, light ? const Color(0xffffb734) : gold),
      (-311, 219, 10, 5, .11, light ? const Color(0xff27c058) : mint),
    ]) {
      final q = clock.value * 2 + phase;
      final beat = .5 + .5 * math.cos(q * 2 * math.pi);
      final drift = math.cos((q * .5 + phase * .66) * 2 * math.pi);
      canvas.save();
      canvas.translate(x * (.715 + .285 * open), y + 5.4 * drift);
      canvas.rotate((angle + 11 * drift) * math.pi / 180);
      canvas.scale(radius * (.66 + .38 * beat + .19 * beat * beat * beat));
      canvas.drawPath(
        gleam,
        Paint()..color = color.withValues(alpha: .67 + .33 * beat),
      );
      canvas.restore();
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(BookStars old) =>
      scale != old.scale ||
      open != old.open ||
      light != old.light ||
      clock != old.clock;
}
