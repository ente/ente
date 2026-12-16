import "dart:math" as math;
import "dart:ui" as ui;

import "package:material_ui/material_ui.dart";

typedef _Scene = void Function(Canvas canvas, Size size, math.Random random);

const _scenes = <_Scene>[
  _hills,
  _sea,
  _blooms,
  _night,
  _facade,
  _lake,
  _shore,
  _pines,
  _dunes,
  _clouds,
];

ui.Image paintChangeLogArt(int seed, Size size) {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder, Offset.zero & size);
  final random = math.Random(_mix(seed));
  canvas.clipRect(Offset.zero & size);
  _scenes[seed % _scenes.length](canvas, size, random);
  _finish(canvas, size, random);
  final picture = recorder.endRecording();
  final image = picture.toImageSync(size.width.round(), size.height.round());
  picture.dispose();
  return image;
}

int _mix(int seed) {
  var value = ((seed + 1) * 0x9E3779B1) & 0x7fffffff;
  value ^= value >> 15;
  value = (value * 0x85EBCA6B) & 0x7fffffff;
  value ^= value >> 13;
  value = (value * 0xC2B2AE35) & 0x7fffffff;
  return value ^ (value >> 16);
}

Color _hsl(
  double hue,
  double saturation,
  double lightness, [
  double alpha = 1,
]) => HSLColor.fromAHSL(
  alpha,
  hue % 360,
  saturation.clamp(0.0, 1.0),
  lightness.clamp(0.0, 1.0),
).toColor();

double _between(math.Random random, double from, double to) =>
    from + random.nextDouble() * (to - from);

T _pick<T>(math.Random random, List<T> options) =>
    options[random.nextInt(options.length)];

Paint _vertical(Rect rect, List<Color> colors, [List<double>? stops]) =>
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: colors,
        stops: stops,
      ).createShader(rect);

void _glow(Canvas canvas, Offset center, double radius, Color color) {
  canvas.drawCircle(
    center,
    radius,
    Paint()
      ..shader = RadialGradient(
        colors: [color, color.withValues(alpha: 0)],
      ).createShader(Rect.fromCircle(center: center, radius: radius)),
  );
}

Path _ridge(
  Size size,
  math.Random random, {
  required double at,
  required double height,
  double roughness = 0.3,
  bool sharp = false,
}) {
  final phaseA = _between(random, 0, 6.283);
  final phaseB = _between(random, 0, 6.283);
  final phaseC = _between(random, 0, 6.283);
  final turnsA = _between(random, 0.6, 1.4);
  final turnsB = _between(random, 2, 3.6);
  final turnsC = _between(random, 5, 9);
  final path = Path()..moveTo(0, size.height);
  const steps = 120;
  for (var step = 0; step <= steps; step++) {
    final x = step / steps;
    var wave = math.sin(x * turnsA * 6.283 + phaseA) * 0.6;
    final second = math.sin(x * turnsB * 6.283 + phaseB);
    wave += (sharp ? 1 - second.abs() * 2 : second) * roughness;
    final third = math.sin(x * turnsC * 6.283 + phaseC);
    wave +=
        (sharp ? 1 - third.abs() * 2 : third) *
        roughness *
        (sharp ? 0.16 : 0.3);
    path.lineTo(x * size.width, (at - wave * height) * size.height);
  }
  return path
    ..lineTo(size.width, size.height)
    ..close();
}

({List<Color> sky, double hue, Color sun}) _weather(math.Random random) {
  final shift = _between(random, -10, 10);
  return _pick(random, [
    (
      sky: [
        _hsl(248 + shift, 0.5, 0.56),
        _hsl(338 + shift, 0.72, 0.76),
        _hsl(34 + shift, 0.95, 0.78),
      ],
      hue: 275 + shift,
      sun: _hsl(45, 1, 0.9),
    ),
    (
      sky: [
        _hsl(208 + shift, 0.62, 0.62),
        _hsl(200 + shift, 0.6, 0.8),
        _hsl(44 + shift, 0.85, 0.86),
      ],
      hue: 145 + shift,
      sun: _hsl(50, 1, 0.94),
    ),
    (
      sky: [
        _hsl(262 + shift, 0.42, 0.3),
        _hsl(300 + shift, 0.4, 0.48),
        _hsl(18 + shift, 0.85, 0.66),
      ],
      hue: 250 + shift,
      sun: _hsl(28, 1, 0.82),
    ),
    (
      sky: [
        _hsl(196 + shift, 0.5, 0.7),
        _hsl(165 + shift, 0.4, 0.82),
        _hsl(60 + shift, 0.6, 0.88),
      ],
      hue: 170 + shift,
      sun: _hsl(55, 0.9, 0.95),
    ),
  ]);
}

void _birds(Canvas canvas, Size size, math.Random random) {
  if (random.nextInt(3) == 0) return;
  final unit = size.shortestSide;
  final flock = Offset(
    _between(random, 0.2, 0.8) * size.width,
    _between(random, 0.12, 0.3) * size.height,
  );
  final paint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round
    ..strokeWidth = unit * 0.006
    ..color = const Color(0xFF1B1B2B).withValues(alpha: 0.55);
  final count = 2 + random.nextInt(4);
  for (var index = 0; index < count; index++) {
    final at =
        flock +
        Offset(_between(random, -0.16, 0.16), _between(random, -0.07, 0.07)) *
            unit;
    final span = unit * _between(random, 0.018, 0.032);
    canvas.drawPath(
      Path()
        ..moveTo(at.dx - span, at.dy - span * 0.35)
        ..quadraticBezierTo(
          at.dx - span * 0.4,
          at.dy - span * 0.6,
          at.dx,
          at.dy,
        )
        ..quadraticBezierTo(
          at.dx + span * 0.4,
          at.dy - span * 0.6,
          at.dx + span,
          at.dy - span * 0.35,
        ),
      paint,
    );
  }
}

void _hills(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final weather = _weather(random);
  canvas.drawRect(rect, _vertical(rect, weather.sky));
  final sun = Offset(
    _between(random, 0.22, 0.78) * size.width,
    _between(random, 0.34, 0.5) * size.height,
  );
  _glow(canvas, sun, size.width * 0.6, weather.sun.withValues(alpha: 0.5));
  canvas.drawCircle(
    sun,
    _between(random, 0.06, 0.1) * size.width,
    Paint()..color = weather.sun,
  );
  final layers = 4 + random.nextInt(2);
  for (var layer = 0; layer < layers; layer++) {
    final depth = layer / (layers - 1);
    final at = 0.56 + depth * 0.36;
    final path = _ridge(
      size,
      random,
      at: at,
      height: layer == 0 ? 0.13 : 0.07 - depth * 0.03,
      roughness: 0.42 - depth * 0.2,
      sharp: layer == 0,
    );
    final top = Color.lerp(
      weather.sky.last,
      _hsl(weather.hue, 0.45, 0.5),
      0.35 + depth * 0.4,
    )!;
    final bottom = _hsl(weather.hue, 0.5, 0.34 - depth * 0.2);
    canvas.drawPath(
      path,
      _vertical(
        Rect.fromLTWH(0, (at - 0.1) * size.height, size.width, size.height),
        [top, bottom],
        const [0, 0.5],
      ),
    );
  }
  _birds(canvas, size, math.Random(random.nextInt(1 << 30)));
}

void _sea(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final weather = _weather(random);
  final horizon = _between(random, 0.5, 0.6) * size.height;
  canvas.drawRect(rect, _vertical(rect, weather.sky, const [0, 0.35, 0.6]));
  final sun = Offset(
    _between(random, 0.3, 0.7) * size.width,
    horizon - _between(random, 0.04, 0.16) * size.height,
  );
  _glow(canvas, sun, size.width * 0.55, weather.sun.withValues(alpha: 0.55));
  canvas.drawCircle(sun, size.width * 0.075, Paint()..color = weather.sun);
  if (random.nextBool()) {
    canvas.drawPath(
      _ridge(
        Size(size.width, horizon),
        random,
        at: 1.02,
        height: 0.05,
        roughness: 0.5,
        sharp: true,
      ),
      Paint()..color = _hsl(weather.hue, 0.3, 0.42),
    );
  }
  final sea = Rect.fromLTRB(0, horizon, size.width, size.height);
  final seaHue = _between(random, 190, 215);
  canvas.drawRect(
    sea,
    _vertical(sea, [
      Color.lerp(_hsl(seaHue, 0.55, 0.5), weather.sky.last, 0.35)!,
      _hsl(seaHue, 0.7, 0.2),
    ]),
  );
  final bars = Paint()..strokeCap = StrokeCap.round;
  for (var row = 0; row < 46; row++) {
    final depth = row / 45;
    final y = horizon + (0.008 + math.pow(depth, 1.5) * 0.98) * sea.height;
    final spread = (0.04 + depth * 0.2) * size.width;
    final width = _between(random, 0.15, 0.85) * spread;
    final x = sun.dx + _between(random, -1, 1) * spread * 0.45;
    bars
      ..color = weather.sun.withValues(alpha: 0.7 - depth * 0.45)
      ..strokeWidth = (0.0025 + depth * 0.005) * size.height;
    canvas.drawLine(Offset(x - width / 2, y), Offset(x + width / 2, y), bars);
  }
  for (var index = 0; index < 22; index++) {
    final depth = random.nextDouble();
    final y = horizon + (0.04 + depth * 0.94) * sea.height;
    final width = (0.03 + depth * 0.12) * size.width;
    final x = random.nextDouble() * size.width;
    bars
      ..color = Colors.white.withValues(alpha: 0.1 + depth * 0.08)
      ..strokeWidth = (0.003 + depth * 0.006) * size.height;
    canvas.drawLine(Offset(x, y), Offset(x + width, y), bars);
  }
  _birds(canvas, size, math.Random(random.nextInt(1 << 30)));
}

void _dunes(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final hue = _between(random, 20, 38);
  final blue = random.nextBool();
  canvas.drawRect(
    rect,
    _vertical(
      rect,
      blue
          ? [_hsl(206, 0.6, 0.6), _hsl(196, 0.55, 0.84)]
          : [_hsl(hue + 8, 0.85, 0.74), _hsl(hue + 16, 0.95, 0.88)],
    ),
  );
  final sun = Offset(
    _between(random, 0.15, 0.85) * size.width,
    _between(random, 0.16, 0.3) * size.height,
  );
  _glow(canvas, sun, size.width * 0.4, Colors.white.withValues(alpha: 0.6));
  canvas.drawCircle(sun, size.width * 0.05, Paint()..color = Colors.white);
  const layers = 5;
  for (var layer = 0; layer < layers; layer++) {
    final depth = layer / (layers - 1);
    final at = 0.5 + depth * 0.42;
    final path = _ridge(
      size,
      random,
      at: at,
      height: 0.07 - depth * 0.02,
      roughness: 0.12,
    );
    canvas.drawPath(
      path,
      _vertical(
        Rect.fromLTWH(
          0,
          (at - 0.08) * size.height,
          size.width,
          size.height * 0.4,
        ),
        [
          _hsl(hue + 6, 0.8, 0.74 - depth * 0.12),
          _hsl(hue - 4, 0.72, 0.5 - depth * 0.18),
        ],
      ),
    );
    canvas.drawPath(
      path,
      Paint()
        ..shader = LinearGradient(
          begin: sun.dx < size.width / 2
              ? Alignment.centerLeft
              : Alignment.centerRight,
          end: sun.dx < size.width / 2
              ? Alignment.centerRight
              : Alignment.centerLeft,
          colors: [
            Colors.white.withValues(alpha: 0.1),
            _hsl(hue - 20, 0.6, 0.2, 0.22),
          ],
        ).createShader(rect),
    );
  }
  _birds(canvas, size, math.Random(random.nextInt(1 << 30)));
}

void _night(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final hue = _between(random, 218, 268);
  canvas.drawRect(
    rect,
    _vertical(rect, [
      _hsl(hue, 0.6, 0.09),
      _hsl(hue + 8, 0.5, 0.2),
      _hsl(hue + 30, 0.42, 0.36),
    ]),
  );
  if (random.nextInt(5) < 2) {
    final band = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.height * 0.16
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, size.width * 0.07)
      ..color = _hsl(_between(random, 130, 175), 0.8, 0.55, 0.5);
    final path = Path()..moveTo(-size.width * 0.1, size.height * 0.5);
    path.cubicTo(
      size.width * 0.3,
      size.height * _between(random, 0.1, 0.3),
      size.width * 0.6,
      size.height * _between(random, 0.4, 0.6),
      size.width * 1.1,
      size.height * _between(random, 0.15, 0.35),
    );
    canvas.drawPath(path, band);
  }
  final star = Paint();
  for (var index = 0; index < 90; index++) {
    star.color = Colors.white.withValues(alpha: _between(random, 0.25, 1));
    canvas.drawCircle(
      Offset(
        random.nextDouble() * size.width,
        math.pow(random.nextDouble(), 1.4) * size.height * 0.72,
      ),
      _between(random, 0.0015, 0.005) * size.width,
      star,
    );
  }
  final moon = Offset(
    _between(random, 0.2, 0.8) * size.width,
    _between(random, 0.16, 0.34) * size.height,
  );
  final radius = _between(random, 0.07, 0.1) * size.width;
  _glow(canvas, moon, radius * 5, _hsl(48, 0.9, 0.9, 0.28));
  canvas.saveLayer(
    Rect.fromCircle(center: moon, radius: radius * 1.2),
    Paint(),
  );
  canvas.drawCircle(moon, radius, Paint()..color = _hsl(48, 0.85, 0.92));
  if (random.nextBool()) {
    canvas.drawCircle(
      moon + Offset(radius * 0.5, -radius * 0.18),
      radius * 0.95,
      Paint()..blendMode = BlendMode.clear,
    );
  }
  canvas.restore();
  for (var layer = 0; layer < 3; layer++) {
    final depth = layer / 2;
    canvas.drawPath(
      _ridge(
        size,
        random,
        at: 0.72 + depth * 0.2,
        height: 0.09 - depth * 0.04,
        roughness: 0.45,
        sharp: layer < 2,
      ),
      Paint()..color = _hsl(hue, 0.5, 0.17 - depth * 0.07),
    );
  }
}

void _facade(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final wall = _pick(random, [
    _hsl(36, 0.72, 0.62),
    _hsl(14, 0.62, 0.6),
    _hsl(350, 0.5, 0.78),
    _hsl(46, 0.8, 0.7),
    _hsl(204, 0.42, 0.72),
    _hsl(24, 0.3, 0.86),
  ]);
  final wallHsl = HSLColor.fromColor(wall);
  canvas.drawRect(
    rect,
    _vertical(rect, [
      wallHsl.withLightness((wallHsl.lightness + 0.06).clamp(0, 1)).toColor(),
      wallHsl.withLightness((wallHsl.lightness - 0.06).clamp(0, 1)).toColor(),
    ]),
  );
  final columns = 3 + random.nextInt(2);
  final rows = 3 + random.nextInt(2);
  final cellWidth = size.width / columns;
  final cellHeight = size.height / rows;
  final windowWidth = cellWidth * _between(random, 0.42, 0.56);
  final windowHeight = cellHeight * _between(random, 0.5, 0.64);
  final shutters = random.nextBool();
  final shutterColor = _pick(random, [
    _hsl(165, 0.4, 0.3),
    _hsl(210, 0.45, 0.36),
    _hsl(8, 0.55, 0.42),
    _hsl(40, 0.2, 0.95),
  ]);
  final trim = Paint()..color = Colors.white.withValues(alpha: 0.82);
  final offset = _between(random, -0.3, 0.3) * cellWidth;
  for (var row = -1; row <= rows; row++) {
    for (var column = -1; column <= columns; column++) {
      final center = Offset(
        (column + 0.5) * cellWidth + offset,
        (row + 0.5) * cellHeight + cellHeight * 0.12,
      );
      final frame = Rect.fromCenter(
        center: center,
        width: windowWidth,
        height: windowHeight,
      );
      final edge = windowWidth * 0.07;
      canvas.drawRect(frame.inflate(edge), trim);
      final lit = random.nextInt(6) == 0;
      canvas.drawRect(
        frame,
        _vertical(
          frame,
          lit
              ? [_hsl(44, 0.95, 0.8), _hsl(32, 0.9, 0.62)]
              : [_hsl(212, 0.3, 0.38), _hsl(215, 0.35, 0.16)],
        ),
      );
      canvas.drawLine(
        frame.topCenter,
        frame.bottomCenter,
        Paint()
          ..color = trim.color
          ..strokeWidth = edge * 0.7,
      );
      canvas.drawLine(
        Offset(frame.left, frame.top + frame.height * 0.36),
        Offset(frame.right, frame.top + frame.height * 0.36),
        Paint()
          ..color = trim.color
          ..strokeWidth = edge * 0.7,
      );
      if (shutters) {
        final shutter = Paint()..color = shutterColor;
        final width = windowWidth * 0.42;
        canvas.drawRect(
          Rect.fromLTWH(
            frame.left - edge - width,
            frame.top,
            width,
            frame.height,
          ),
          shutter,
        );
        canvas.drawRect(
          Rect.fromLTWH(frame.right + edge, frame.top, width, frame.height),
          shutter,
        );
      } else {
        final box = Rect.fromLTWH(
          frame.left - edge * 2,
          frame.bottom + edge,
          frame.width + edge * 4,
          frame.height * 0.1,
        );
        canvas.drawRect(box, Paint()..color = _hsl(20, 0.3, 0.3));
        if (random.nextInt(3) > 0) {
          for (var bloom = 0; bloom < 7; bloom++) {
            canvas.drawCircle(
              Offset(
                box.left + (bloom + 0.5) / 7 * box.width,
                box.top - _between(random, 0, 1) * box.height,
              ),
              box.height * _between(random, 0.5, 0.9),
              Paint()
                ..color = bloom.isEven
                    ? _hsl(_between(random, 110, 140), 0.45, 0.36)
                    : _hsl(_between(random, 330, 372), 0.75, 0.68),
            );
          }
        }
      }
    }
  }
  final shade = Path()
    ..moveTo(size.width * _between(random, 0.3, 0.8), 0)
    ..lineTo(size.width, 0)
    ..lineTo(size.width, size.height)
    ..lineTo(size.width * _between(random, -0.2, 0.3), size.height)
    ..close();
  canvas.drawPath(shade, Paint()..color = _hsl(250, 0.5, 0.2, 0.22));
}

void _blooms(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final green = _between(random, 128, 162);
  canvas.drawRect(
    rect,
    _vertical(rect, [_hsl(green, 0.42, 0.2), _hsl(green + 10, 0.5, 0.1)]),
  );
  final unit = size.shortestSide;
  for (var index = 0; index < 70; index++) {
    final center = Offset(
      random.nextDouble() * size.width,
      random.nextDouble() * size.height,
    );
    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(_between(random, 0, 3.14));
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset.zero,
        width: unit * _between(random, 0.1, 0.2),
        height: unit * _between(random, 0.035, 0.07),
      ),
      Paint()
        ..color = _hsl(
          green + _between(random, -14, 14),
          0.45,
          _between(random, 0.2, 0.4),
        ),
    );
    canvas.restore();
  }
  final warm = random.nextBool();
  final count = 11 + random.nextInt(6);
  final blooms = [
    for (var index = 0; index < count; index++)
      (
        center: Offset(
          random.nextDouble() * size.width,
          random.nextDouble() * size.height,
        ),
        radius: unit * _between(random, 0.07, 0.15),
        hue: warm ? _between(random, 18, 58) : _between(random, 318, 362),
      ),
  ]..sort((a, b) => a.radius.compareTo(b.radius));
  for (final bloom in blooms) {
    final blur = bloom.radius < unit * 0.095;
    final petals = 5 + random.nextInt(3);
    final light = _between(random, 0.68, 0.9);
    final turn = _between(random, 0, 6.283);
    final paint = Paint()
      ..color = _hsl(bloom.hue, 0.85, light)
      ..maskFilter = blur
          ? MaskFilter.blur(BlurStyle.normal, unit * 0.008)
          : null;
    for (var petal = 0; petal < petals; petal++) {
      final angle = turn + petal / petals * 6.283;
      canvas.drawCircle(
        bloom.center +
            Offset(math.cos(angle), math.sin(angle)) * bloom.radius * 0.55,
        bloom.radius * 0.52,
        paint,
      );
    }
    canvas.drawCircle(
      bloom.center,
      bloom.radius * 0.42,
      Paint()..color = _hsl(bloom.hue + 8, 0.9, light - 0.14),
    );
    canvas.drawCircle(
      bloom.center,
      bloom.radius * 0.2,
      Paint()..color = _hsl(42, 0.95, 0.56),
    );
  }
}

void _shore(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final unit = size.shortestSide;
  if (random.nextBool()) {
    canvas.translate(size.width, 0);
    canvas.scale(-1, 1);
  }
  final sand = _between(random, 30, 42);
  canvas.drawRect(
    rect,
    Paint()
      ..shader = LinearGradient(
        begin: Alignment.centerLeft,
        end: Alignment.centerRight,
        colors: [_hsl(sand, 0.62, 0.84), _hsl(sand - 4, 0.56, 0.76)],
      ).createShader(rect),
  );
  final base = _between(random, 0.4, 0.56);
  final lean = _between(random, -0.16, 0.16);
  final phases = [
    for (var index = 0; index < 4; index++) _between(random, 0, 6.283),
  ];
  final turns = [
    for (var index = 0; index < 4; index++) _between(random, 0.7, 2.6),
  ];
  double edge(double y, double shift, int wobble) {
    final wave =
        math.sin(y * turns[0] * 6.283 + phases[0]) * 0.05 +
        math.sin(y * turns[wobble] * 2 * 6.283 + phases[wobble]) * 0.014;
    return (base + lean * (y - 0.5) + wave + shift) * size.width;
  }

  Path water(double shift, int wobble) {
    final path = Path()..moveTo(size.width, 0);
    const steps = 80;
    for (var step = 0; step <= steps; step++) {
      final y = step / steps;
      path.lineTo(edge(y, shift, wobble), y * size.height);
    }
    return path
      ..lineTo(size.width, size.height)
      ..close();
  }

  final sea = _between(random, 172, 192);
  canvas.drawPath(
    water(-0.07, 1),
    Paint()
      ..color = _hsl(sand - 6, 0.42, 0.62)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, unit * 0.012),
  );
  canvas.drawPath(water(-0.022, 2), Paint()..color = Colors.white);
  canvas.drawPath(water(0, 1), Paint()..color = _hsl(sea, 0.62, 0.7));
  for (final (shift, color) in [
    (0.07, _hsl(sea + 4, 0.68, 0.58)),
    (0.2, _hsl(sea + 12, 0.74, 0.46)),
    (0.4, _hsl(sea + 22, 0.78, 0.36)),
  ]) {
    canvas.drawPath(
      water(shift, 3),
      Paint()
        ..color = color
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, unit * 0.03),
    );
  }
  final foam = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.round;
  for (final (shift, alpha) in [(0.05, 0.75), (0.13, 0.45), (0.26, 0.28)]) {
    final line = Path();
    const steps = 80;
    for (var step = 0; step <= steps; step++) {
      final y = step / steps;
      final x = edge(y, shift, 2);
      step == 0 ? line.moveTo(x, 0) : line.lineTo(x, y * size.height);
    }
    canvas.drawPath(
      line,
      foam
        ..strokeWidth = unit * 0.012
        ..color = Colors.white.withValues(alpha: alpha),
    );
  }
  final shades = [
    _hsl(4, 0.8, 0.62),
    _hsl(48, 0.95, 0.62),
    _hsl(210, 0.75, 0.56),
    _hsl(150, 0.55, 0.48),
  ];
  final count = 3 + random.nextInt(4);
  for (var index = 0; index < count; index++) {
    final y = (index + _between(random, 0.2, 0.8)) / count;
    final center = Offset(
      edge(y, -_between(random, 0.14, 0.34), 1),
      y * size.height,
    );
    final radius = unit * _between(random, 0.04, 0.055);
    canvas.drawOval(
      Rect.fromCenter(
        center: center + Offset(radius * 0.5, radius * 0.6),
        width: radius * 2.2,
        height: radius * 1.9,
      ),
      Paint()
        ..color = _hsl(sand - 10, 0.5, 0.3, 0.28)
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, radius * 0.25),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromCenter(
          center: center + Offset(-radius * 1.5, radius * 0.9),
          width: radius * 0.8,
          height: radius * 1.6,
        ),
        Radius.circular(radius * 0.12),
      ),
      Paint()..color = _pick(random, shades).withValues(alpha: 0.9),
    );
    final shade = _pick(random, shades);
    final turn = _between(random, 0, 6.283);
    const wedges = 8;
    for (var wedge = 0; wedge < wedges; wedge++) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius),
        turn + wedge / wedges * 6.283,
        6.283 / wedges,
        true,
        Paint()..color = wedge.isEven ? shade : Colors.white,
      );
    }
    canvas.drawCircle(center, radius * 0.1, Paint()..color = Colors.white);
  }
}

void _pines(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final mood = _pick(random, [
    (sky: [_hsl(150, 0.2, 0.9), _hsl(155, 0.25, 0.74)], hue: 156.0),
    (sky: [_hsl(32, 0.8, 0.88), _hsl(22, 0.7, 0.74)], hue: 24.0),
    (sky: [_hsl(214, 0.5, 0.82), _hsl(226, 0.4, 0.66)], hue: 222.0),
  ]);
  canvas.drawRect(rect, _vertical(rect, mood.sky));
  final sun = Offset(
    _between(random, 0.25, 0.75) * size.width,
    _between(random, 0.2, 0.34) * size.height,
  );
  _glow(canvas, sun, size.width * 0.5, Colors.white.withValues(alpha: 0.7));
  const layers = 4;
  for (var layer = 0; layer < layers; layer++) {
    final depth = layer / (layers - 1);
    final ground = (0.6 + depth * 0.36) * size.height;
    final treeHeight = (0.26 + depth * 0.34) * size.height;
    final count = (9 - depth * 4).round();
    final color = Color.lerp(
      mood.sky.last,
      _hsl(mood.hue, 0.45, 0.14),
      0.3 + depth * 0.7,
    )!;
    final forest = Path();
    for (var index = 0; index <= count; index++) {
      final x = (index + _between(random, -0.3, 0.3)) / count * size.width;
      final height = treeHeight * _between(random, 0.7, 1.1);
      final width = height * 0.34;
      const tiers = 5;
      for (var tier = 0; tier < tiers; tier++) {
        final top = ground - height + tier / tiers * height * 0.82;
        final bottom = top + height * 0.36;
        final half = width * (0.25 + 0.75 * (tier + 1) / tiers) / 2;
        forest
          ..moveTo(x, top)
          ..lineTo(x + half, bottom)
          ..lineTo(x - half, bottom)
          ..close();
      }
    }
    canvas.drawPath(
      forest,
      Paint()
        ..color = color
        ..maskFilter = layer == 0
            ? MaskFilter.blur(BlurStyle.normal, size.width * 0.004)
            : null,
    );
    final floor = Rect.fromLTRB(
      0,
      ground - treeHeight * 0.4,
      size.width,
      math.max(size.height, ground + 1),
    );
    canvas.drawRect(
      floor,
      _vertical(
        floor,
        [color.withValues(alpha: 0), color],
        [0, (treeHeight * 0.36 / floor.height).clamp(0.0, 1.0)],
      ),
    );
    if (layer < layers - 1) {
      final mist = Rect.fromLTRB(
        0,
        ground - treeHeight * 0.5,
        size.width,
        ground + size.height * 0.04,
      );
      canvas.drawRect(
        mist,
        _vertical(mist, [
          mood.sky.first.withValues(alpha: 0),
          mood.sky.first.withValues(alpha: 0.7),
        ]),
      );
    }
  }
}

void _lake(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final weather = _weather(random);
  final horizon = _between(random, 0.54, 0.62);
  canvas.drawRect(rect, _vertical(rect, weather.sky, const [0, 0.35, 0.62]));
  final sun = Offset(
    _between(random, 0.2, 0.8) * size.width,
    (horizon - _between(random, 0.22, 0.34)) * size.height,
  );
  _glow(canvas, sun, size.width * 0.5, weather.sun.withValues(alpha: 0.45));
  final land = Size(size.width, size.height * horizon);
  final seeds = [random.nextInt(1 << 20), random.nextInt(1 << 20)];
  void mountains(Canvas canvas) {
    for (var layer = 0; layer < 2; layer++) {
      final path = _ridge(
        land,
        math.Random(seeds[layer]),
        at: 0.66 + layer * 0.27,
        height: 0.26 - layer * 0.2,
        roughness: layer == 0 ? 0.32 : 0.22,
        sharp: layer == 0,
      );
      canvas.drawPath(
        path,
        _vertical(
          Offset.zero & land,
          [
            layer == 0
                ? Color.lerp(Colors.white, weather.sky[1], 0.25)!
                : _hsl(weather.hue, 0.35, 0.4),
            _hsl(weather.hue, 0.45, layer == 0 ? 0.42 : 0.2),
          ],
          const [0.35, 0.8],
        ),
      );
    }
  }

  mountains(canvas);
  final water = Rect.fromLTRB(0, land.height, size.width, size.height);
  canvas.save();
  canvas.clipRect(water);
  canvas.translate(0, land.height * 2);
  canvas.scale(1, -1);
  canvas.drawRect(
    Offset.zero & land,
    _vertical(Offset.zero & land, weather.sky, const [0, 0.35, 0.62]),
  );
  mountains(canvas);
  canvas.restore();
  canvas.drawRect(
    water,
    _vertical(water, [
      _hsl(weather.hue, 0.4, 0.3, 0.18),
      _hsl(weather.hue, 0.5, 0.14, 0.6),
    ]),
  );
  final ripple = Paint()..strokeCap = StrokeCap.round;
  for (var index = 0; index < 26; index++) {
    final depth = random.nextDouble();
    final y = water.top + (0.03 + depth * 0.95) * water.height;
    final x = random.nextDouble() * size.width;
    ripple
      ..color = Colors.white.withValues(alpha: 0.1 + depth * 0.12)
      ..strokeWidth = (0.003 + depth * 0.006) * size.height;
    canvas.drawLine(
      Offset(x, y),
      Offset(x + (0.04 + depth * 0.16) * size.width, y),
      ripple,
    );
  }
}

void _clouds(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  final weather = _weather(random);
  canvas.drawRect(rect, _vertical(rect, weather.sky));
  final unit = size.shortestSide;
  final sun = Offset(
    _between(random, 0.2, 0.8) * size.width,
    _between(random, 0.55, 0.8) * size.height,
  );
  _glow(canvas, sun, size.width * 0.7, weather.sun.withValues(alpha: 0.5));
  final count = 5 + random.nextInt(3);
  for (var index = 0; index < count; index++) {
    final depth = index / (count - 1);
    final width = unit * _between(random, 0.3, 0.6) * (0.6 + depth * 0.7);
    final base = Offset(
      _between(random, -0.1, 1) * size.width,
      (0.12 + depth * 0.74 + _between(random, -0.05, 0.05)) * size.height,
    );
    final puffs = 5 + random.nextInt(3);
    final cloud = Path();
    for (var puff = 0; puff < puffs; puff++) {
      final along = puff / (puffs - 1);
      final radius =
          width *
          (0.1 + 0.14 * math.sin(along * 3.1416)) *
          _between(random, 0.8, 1.2);
      cloud.addOval(
        Rect.fromCircle(
          center: base + Offset(along * width, -radius * 0.7),
          radius: radius,
        ),
      );
    }
    cloud.addRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(
          base.dx - width * 0.06,
          base.dy - width * 0.1,
          width * 1.12,
          width * 0.1,
        ),
        Radius.circular(width * 0.05),
      ),
    );
    final bounds = cloud.getBounds();
    canvas.drawPath(
      cloud,
      Paint()
        ..maskFilter = MaskFilter.blur(BlurStyle.normal, unit * 0.012)
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Colors.white.withValues(alpha: 0.96),
            Color.lerp(
              Colors.white,
              weather.sky.last,
              0.55,
            )!.withValues(alpha: 0.9),
          ],
        ).createShader(bounds),
    );
  }
}

void _finish(Canvas canvas, Size size, math.Random random) {
  final rect = Offset.zero & size;
  canvas.drawRect(
    rect,
    Paint()
      ..shader = RadialGradient(
        radius: 0.95,
        colors: [
          Colors.black.withValues(alpha: 0),
          Colors.black.withValues(alpha: 0.2),
        ],
        stops: const [0.55, 1],
      ).createShader(rect),
  );
  final count = (size.width * size.height / 40).clamp(300, 6000).toInt();
  final light = <Offset>[];
  final dark = <Offset>[];
  for (var index = 0; index < count; index++) {
    (index.isEven ? light : dark).add(
      Offset(
        random.nextDouble() * size.width,
        random.nextDouble() * size.height,
      ),
    );
  }
  final grain = Paint()
    ..strokeWidth = math.max(1, size.shortestSide / 320)
    ..strokeCap = StrokeCap.round;
  canvas.drawPoints(
    ui.PointMode.points,
    light,
    grain..color = Colors.white.withValues(alpha: 0.09),
  );
  canvas.drawPoints(
    ui.PointMode.points,
    dark,
    grain..color = Colors.black.withValues(alpha: 0.09),
  );
}
