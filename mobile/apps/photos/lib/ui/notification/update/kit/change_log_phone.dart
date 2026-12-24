import "package:flutter/foundation.dart";
import "package:material_ui/material_ui.dart";

class ChangeLogPhone extends StatelessWidget {
  const ChangeLogPhone({required this.child, super.key});

  static const edge = _rim + _bezel;
  static const _rim = 4.4;
  static const _bezel = 5.6;
  static const _radius = 52.0;

  static bool get _hasIsland => defaultTargetPlatform == TargetPlatform.iOS;

  static double get safeTop => _hasIsland ? 52 : 28;

  final Widget child;

  static RRect _shape(Size size, double inset) => RRect.fromLTRBAndCorners(
    inset,
    inset,
    size.width - inset,
    size.height,
    topLeft: Radius.circular(_radius - inset),
    topRight: Radius.circular(_radius - inset),
  );

  @override
  Widget build(BuildContext context) => CustomPaint(
    painter: const _BodyPainter(),
    foregroundPainter: _CameraPainter(hasIsland: _hasIsland),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(edge, edge, edge, 0),
      child: ClipRRect(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(_radius - edge),
        ),
        child: RepaintBoundary(child: child),
      ),
    ),
  );
}

class _BodyPainter extends CustomPainter {
  const _BodyPainter();

  static const _leftButtons = [(112.0, 24.0), (158.0, 46.0), (214.0, 46.0)];
  static const _rightButtons = [(172.0, 76.0)];
  static const _antennaTop = 84.0;

  static const _metal = [
    Color(0xffd4d6d9),
    Color(0xfffbfbfc),
    Color(0xffb6b9be),
    Color(0xffe4e6e8),
    Color(0xffa3a6ac),
    Color(0xffd2d4d8),
  ];
  static const _metalStops = [0.0, 0.1, 0.28, 0.46, 0.72, 1.0];

  static const _curve = [
    0.36, 0.52, 0.78, 1.0, 1.0, 0.9, 0.78, 0.68, 0.62, 0.66, 0.56, 0.3, //
  ];

  @override
  void paint(Canvas canvas, Size size) {
    _shadow(canvas, size, const Offset(0, 20), 26, const Color(0x57000000));
    _shadow(canvas, size, const Offset(0, 5), 7, const Color(0x3d000000));

    for (final (top, height) in _leftButtons) {
      _button(canvas, Rect.fromLTWH(-2.4, top, 4.4, height), isLeft: true);
    }
    for (final (top, height) in _rightButtons) {
      _button(
        canvas,
        Rect.fromLTWH(size.width - 2, top, 4.4, height),
        isLeft: false,
      );
    }

    final width = ChangeLogPhone._rim / _curve.length;
    for (final (index, shade) in _curve.indexed) {
      canvas.drawRRect(
        ChangeLogPhone._shape(size, width * (index + 0.5)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = width + 0.25
          ..shader = LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              for (final color in _metal)
                Color.lerp(const Color(0xff17181a), color, shade)!,
            ],
            stops: _metalStops,
          ).createShader(Offset.zero & size),
      );
    }

    for (final left in [0.0, size.width - ChangeLogPhone._rim]) {
      final rect = Rect.fromLTWH(left, _antennaTop, ChangeLogPhone._rim, 4.4);
      canvas
        ..drawRect(rect, Paint()..color = const Color(0x5c4a4d52))
        ..drawRect(
          Rect.fromLTWH(left, rect.bottom, rect.width, 0.4),
          Paint()..color = const Color(0x66ffffff),
        );
    }

    canvas
      ..drawRRect(
        ChangeLogPhone._shape(size, ChangeLogPhone._rim),
        Paint()..color = const Color(0xff050506),
      )
      ..drawRRect(
        ChangeLogPhone._shape(size, ChangeLogPhone._rim + 0.9),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.6
          ..shader = const LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0x73ffffff), Color(0x1affffff), Color(0x33ffffff)],
          ).createShader(Offset.zero & size),
      );
  }

  void _shadow(
    Canvas canvas,
    Size size,
    Offset offset,
    double sigma,
    Color color,
  ) => canvas.drawRRect(
    RRect.fromLTRBR(
      2,
      2,
      size.width - 2,
      size.height + ChangeLogPhone._radius,
      const Radius.circular(ChangeLogPhone._radius - 2),
    ).shift(offset),
    Paint()
      ..color = color
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, sigma),
  );

  void _button(Canvas canvas, Rect rect, {required bool isLeft}) {
    const across = [Color(0xff5c5f64), Color(0xfff1f2f4), Color(0xff8d9096)];
    final shape = RRect.fromRectAndRadius(rect, const Radius.circular(1.6));
    canvas
      ..drawRRect(
        shape.shift(const Offset(0, 1.5)),
        Paint()
          ..color = const Color(0x4d000000)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1.5),
      )
      ..drawRRect(
        shape,
        Paint()
          ..shader = LinearGradient(
            colors: isLeft ? across : across.reversed.toList(growable: false),
            stops: isLeft ? const [0, 0.35, 1] : const [0, 0.65, 1],
          ).createShader(rect),
      )
      ..drawRRect(
        shape,
        Paint()
          ..shader = const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x73202124),
              Color(0x00202124),
              Color(0x00202124),
              Color(0x8c202124),
            ],
            stops: [0, 0.07, 0.92, 1],
          ).createShader(rect),
      );
  }

  @override
  bool shouldRepaint(_BodyPainter oldDelegate) => false;
}

class _CameraPainter extends CustomPainter {
  const _CameraPainter({required this.hasIsland});

  static const _holeTop = 14.0;
  static const _islandTop = 10.4;
  static const _islandSize = Size(99, 29.2);

  final bool hasIsland;

  @override
  void paint(Canvas canvas, Size size) {
    const black = Color(0xff000000);
    final middle = size.width / 2;
    if (hasIsland) {
      final island = Rect.fromLTWH(
        middle - _islandSize.width / 2,
        ChangeLogPhone.edge + _islandTop,
        _islandSize.width,
        _islandSize.height,
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(island, Radius.circular(island.height / 2)),
        Paint()..color = black,
      );
      _lens(
        canvas,
        Offset(island.right - island.height / 2, island.center.dy),
        4.8,
      );
    } else {
      final hole = Offset(middle, ChangeLogPhone.edge + _holeTop);
      canvas.drawCircle(hole, 6.2, Paint()..color = black);
      _lens(canvas, hole, 4);
    }
  }

  void _lens(Canvas canvas, Offset center, double radius) {
    canvas
      ..drawCircle(center, radius, Paint()..color = const Color(0xff0b0c11))
      ..drawCircle(
        center,
        radius - 0.3,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.5
          ..color = const Color(0xff1d2130),
      )
      ..drawCircle(
        center,
        radius * 0.62,
        Paint()
          ..shader =
              const RadialGradient(
                center: Alignment(-0.25, -0.45),
                colors: [
                  Color(0xff34456f),
                  Color(0xff131a30),
                  Color(0xff06070b),
                ],
                stops: [0, 0.55, 1],
              ).createShader(
                Rect.fromCircle(center: center, radius: radius * 0.62),
              ),
      )
      ..drawCircle(
        center + Offset(-radius * 0.2, -radius * 0.26),
        radius * 0.11,
        Paint()..color = const Color(0x99ffffff),
      );
  }

  @override
  bool shouldRepaint(_CameraPainter oldDelegate) =>
      oldDelegate.hasIsland != hasIsland;
}
