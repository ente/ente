import "dart:async";
import "dart:isolate";
import "dart:math" as math;
import "dart:typed_data";
import "dart:ui" as ui;

import "package:material_ui/material_ui.dart";

enum ChangeLogPhoto {
  goldenSea(
    _goldenSea,
    isLarge: true,
    tint: [Color(0xFFB29585), Color(0xFF7D6760)],
  ),
  lakeDusk(
    _lakeDusk,
    isLarge: true,
    tint: [Color(0xFFB0919B), Color(0xFF7B6A78)],
  ),
  openSea(_openSea, tint: [Color(0xFFA0BFD4), Color(0xFF35647E)]),
  eveningClouds(_eveningClouds, tint: [Color(0xFFA18591), Color(0xFFCC9A91)]),
  dune(_dune, tint: [Color(0xFF94A5B3), Color(0xFFAC8262)]);

  const ChangeLogPhoto(this._paint, {required this.tint, this.isLarge = false});

  final Iterable<void> Function(_Easel easel) _paint;
  final bool isLarge;
  final List<Color> tint;

  Size get size => isLarge ? const Size(720, 1080) : const Size.square(360);
}

class ChangeLogPainting {
  ChangeLogPainting(ChangeLogPhoto photo, Size size, ui.Image texture)
    : _easel = _Easel(size, texture, 109) {
    _steps = photo._paint(_easel).iterator;
  }

  final _Easel _easel;
  late final Iterator<void> _steps;
  ui.Image? _image;

  ui.Image? advance() {
    final before = _image;
    var isDone = false;
    final image = _rasterize(_easel.size, (canvas) {
      if (before != null) canvas.drawImage(before, Offset.zero, Paint());
      _easel.begin(canvas);
      isDone = !_steps.moveNext();
    });
    before?.dispose();
    _image = isDone ? null : image;
    return isDone ? image : null;
  }

  void dispose() => _image?.dispose();
}

ui.Image _rasterize(Size size, void Function(Canvas canvas) paint) {
  final recorder = ui.PictureRecorder();
  paint(Canvas(recorder));
  final picture = recorder.endRecording();
  final image = picture.toImageSync(size.width.ceil(), size.height.ceil());
  picture.dispose();
  return image;
}

const _texels = 256;

Future<ui.Image> bakeChangeLogTexture() async {
  final pixels = await Isolate.run(_bake);
  final image = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    _texels,
    _texels,
    ui.PixelFormat.rgba8888,
    image.complete,
  );
  return image.future;
}

Uint8List _bake() {
  const count = _texels * _texels;
  final random = math.Random(3);
  final height = Float32List(count);
  var weight = 1.0;
  for (var cells = 4; cells < _texels; cells *= 2) {
    _addOctave(height, cells, weight, random);
    weight *= 0.52;
  }
  final slope = Float32List(count);
  for (var i = 0; i < count; i++) {
    slope[i] = height[(i + _texels) % count] - height[i];
  }
  _normalize(height);
  _normalize(slope);
  final pixels = Uint8List(count * 4);
  for (var i = 0; i < count; i++) {
    pixels[i * 4] = (height[i] * 255).round();
    pixels[i * 4 + 1] = (slope[i] * 255).round();
    pixels[i * 4 + 2] = random.nextInt(256);
    pixels[i * 4 + 3] = 255;
  }
  return pixels;
}

void _addOctave(
  Float32List height,
  int cells,
  double weight,
  math.Random random,
) {
  const taps = 4;
  final lattice = Float32List(cells * cells);
  for (var i = 0; i < lattice.length; i++) {
    lattice[i] = (random.nextDouble() * 2 - 1) * weight;
  }
  final knots = Int32List(_texels * taps);
  final weights = Float32List(_texels * taps);
  for (var i = 0; i < _texels; i++) {
    final at = i * cells / _texels;
    for (var tap = 0; tap < taps; tap++) {
      final knot = at.floor() + tap - 1;
      knots[i * taps + tap] = knot % cells;
      weights[i * taps + tap] = _bell((at - knot).abs());
    }
  }
  final rows = Float32List(cells * _texels);
  for (var row = 0; row < cells; row++) {
    for (var x = 0; x < _texels; x++) {
      var sum = 0.0;
      for (var tap = x * taps; tap < (x + 1) * taps; tap++) {
        sum += lattice[row * cells + knots[tap]] * weights[tap];
      }
      rows[row * _texels + x] = sum;
    }
  }
  for (var y = 0; y < _texels; y++) {
    for (var tap = y * taps; tap < (y + 1) * taps; tap++) {
      final from = knots[tap] * _texels;
      for (var x = 0; x < _texels; x++) {
        height[y * _texels + x] += rows[from + x] * weights[tap];
      }
    }
  }
}

double _bell(double reach) => reach < 1
    ? 2 / 3 - reach * reach * (1 - reach / 2)
    : (2 - reach) * (2 - reach) * (2 - reach) / 6;

void _normalize(Float32List values) {
  final low = values.reduce(math.min);
  final high = values.reduce(math.max);
  for (var i = 0; i < values.length; i++) {
    values[i] = (values[i] - low) / (high - low);
  }
}

enum _Field { height, slope, grain }

ui.Vertices _mesh(int across, Float32List positions, Int32List colors) {
  final down = colors.length ~/ across;
  final indices = Uint16List((across - 1) * (down - 1) * 6);
  var next = 0;
  for (var y = 0; y < down - 1; y++) {
    for (var x = 0; x < across - 1; x++) {
      final corner = y * across + x;
      indices[next++] = corner;
      indices[next++] = corner + 1;
      indices[next++] = corner + across;
      indices[next++] = corner + 1;
      indices[next++] = corner + across;
      indices[next++] = corner + across + 1;
    }
  }
  return ui.Vertices.raw(
    VertexMode.triangles,
    positions,
    colors: colors,
    indices: indices,
  );
}

int _fade(int color, double alpha) =>
    Color(color).withValues(alpha: alpha).toARGB32();

int _mix(int from, int to, double amount) =>
    Color.lerp(Color(from), Color(to), amount)!.toARGB32();

class _Easel {
  _Easel(this.size, this.grain, int seed)
    : random = math.Random(seed),
      all = Rect.fromLTWH(0, 0, 1, size.height / size.width);

  late Canvas canvas;
  final Size size;
  final ui.Image grain;
  final math.Random random;
  final Rect all;

  void begin(Canvas target) => canvas = target..scale(size.width);

  double between(double from, double to) =>
      from + random.nextDouble() * (to - from);

  Paint linear(Offset from, Offset to, List<int> colors, [List<double>? at]) =>
      Paint()
        ..shader = ui.Gradient.linear(
          from,
          to,
          [for (final color in colors) Color(color)],
          at ??
              [for (var i = 0; i < colors.length; i++) i / (colors.length - 1)],
        );

  void _blend(int across, List<double> positions, List<int> colors) {
    final mesh = _mesh(
      across,
      Float32List.fromList(positions),
      Int32List.fromList(colors),
    );
    canvas.drawVertices(mesh, BlendMode.dst, Paint());
    mesh.dispose();
  }

  void wash(Rect area, List<int> colors, [List<double>? at]) {
    final last = colors.length - 1;
    final stops = [
      (0.0, colors.first),
      for (final (i, color) in colors.indexed) (at?[i] ?? i / last, color),
      (1.0, colors.last),
    ];
    _blend(
      2,
      [
        for (final (stop, _) in stops) ...[
          area.left,
          area.top + area.height * stop,
          area.right,
          area.top + area.height * stop,
        ],
      ],
      [
        for (final (_, color) in stops) ...[color, color],
      ],
    );
  }

  void _halo(
    Offset center,
    double radius,
    List<(double, int)> stops, {
    double squash = 1,
  }) {
    const count = 48;
    final spokes = [
      for (var i = 0; i <= count; i++)
        Offset.fromDirection(i / count * 2 * math.pi, radius),
    ];
    _blend(
      spokes.length,
      [
        for (final (stop, _) in stops)
          for (final spoke in spokes) ...[
            center.dx + spoke.dx * stop,
            center.dy + spoke.dy * stop * squash,
          ],
      ],
      [
        for (final (_, color) in stops)
          for (var i = 0; i <= count; i++) color,
      ],
    );
  }

  void glow(
    Offset center,
    double radius,
    int color, {
    double squash = 1,
    double core = 0,
  }) {
    const steps = 10;
    final alpha = Color(color).a;
    _halo(center, radius, [
      if (core > 0) (0, color),
      for (var i = 0; i <= steps; i++)
        (
          core + (1 - core) * i / steps,
          _fade(color, alpha * math.pow(math.cos(i / steps * math.pi / 2), 3)),
        ),
    ], squash: squash);
  }

  void texture(
    int color,
    double from,
    double to,
    Size scale, {
    Rect? area,
    Offset at = Offset.zero,
    double turn = 0,
    _Field field = _Field.height,
  }) {
    final Color(:a, :r, :g, :b) = Color(color);
    final gain = a / (to - from);
    final tinted = _rasterize(
      const Size.square(_texels * 1.0),
      (canvas) => canvas.drawImage(
        grain,
        Offset.zero,
        Paint()
          ..colorFilter = ColorFilter.matrix([
            ...[0, 0, 0, 0, r * 255],
            ...[0, 0, 0, 0, g * 255],
            ...[0, 0, 0, 0, b * 255],
            for (final channel in _Field.values) channel == field ? gain : 0,
            ...[0, -from * gain * 255],
          ]),
      ),
    );
    final transform = Matrix4.translationValues(at.dx, at.dy, 0)
      ..rotateZ(turn)
      ..scaleByDouble(scale.width / _texels, scale.height / _texels, 1, 1);
    canvas.drawRect(
      area ?? all,
      Paint()
        ..shader = ImageShader(
          tinted,
          TileMode.repeated,
          TileMode.repeated,
          transform.storage,
          filterQuality: FilterQuality.low,
        ),
    );
    tinted.dispose();
  }

  void masked(Rect area, ui.Shader mask, VoidCallback paint) {
    canvas.saveLayer(area, Paint());
    paint();
    canvas
      ..drawRect(
        area,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = mask,
      )
      ..restore();
  }

  ui.Shader mask(
    Offset from,
    Offset to,
    List<double> alphas, [
    List<double>? at,
  ]) => linear(from, to, [for (final a in alphas) _fade(0, a)], at).shader!;

  void receding(
    double horizon,
    double edge,
    double reach,
    void Function(Rect plane) paint,
  ) {
    final perspective = Matrix4.zero()
      ..setEntry(0, 0, 1)
      ..setEntry(0, 1, 0.5)
      ..setEntry(1, 1, horizon)
      ..setEntry(1, 3, edge - horizon)
      ..setEntry(2, 2, 1)
      ..setEntry(3, 1, 1);
    canvas
      ..save()
      ..transform(perspective.storage);
    paint(Rect.fromLTRB(-0.6 * reach, 0.98, 0.6 * reach, reach));
    canvas.restore();
  }

  void clouds(
    double horizon,
    int lit,
    int shade,
    double from,
    Size scale, {
    Offset at = Offset.zero,
    double turn = 0,
  }) {
    masked(
      Rect.fromLTRB(0, 0, 1, horizon),
      mask(Offset.zero, Offset(0, horizon), [1, 1, 0.75, 0], [0, 0.6, 0.86, 1]),
      () => receding(horizon, -0.02, 14, (plane) {
        texture(lit, from, from + 0.26, scale, area: plane, at: at, turn: turn);
        texture(
          shade,
          from + 0.1,
          from + 0.42,
          scale,
          area: plane,
          at: at,
          turn: turn,
        );
      }),
    );
  }

  Iterable<void> ripples(
    double horizon,
    int light,
    int dark,
    double chop,
  ) sync* {
    const swell = [Size(4.2, 1.5), Size(1.7, 0.55), Size(0.8, 0.24)];
    for (final (index, scale) in swell.indexed) {
      final strength = chop * (0.55 - index * 0.07);
      receding(horizon, all.bottom, 90, (plane) {
        for (final (color, to) in [(light, 0.72), (dark, 0.28)]) {
          texture(
            _fade(color, Color(color).a * strength),
            0.5,
            to,
            scale,
            area: plane,
            at: Offset(index * 0.37, 0),
            turn: 0.08 * index,
            field: _Field.slope,
          );
        }
      });
      yield null;
    }
  }

  void glitter(double horizon, double sun, int color) {
    const sparkle = [Size(1.3, 0.42), Size(0.6, 0.16), Size(0.32, 0.07)];
    masked(
      Rect.fromLTRB(0, horizon, 1, all.bottom),
      mask(Offset(sun - 0.22, 0), Offset(sun + 0.22, 0), [0, 0.25, 1, 0.25, 0]),
      () => receding(horizon, all.bottom, 140, (plane) {
        for (final (index, scale) in sparkle.indexed) {
          texture(
            color,
            0.52,
            0.66,
            scale,
            area: plane,
            at: Offset(index * 0.3, 0.1),
            field: _Field.slope,
          );
        }
      }),
    );
  }

  double Function(double x) contour(double turns, double rough, int octaves) {
    final waves = [
      for (var i = 0; i < octaves; i++)
        () {
          final frequency = turns * math.pow(2.1, i);
          final weight = math.pow(rough, i).toDouble();
          final knots = [
            for (var knot = 0; knot < frequency + 2; knot++)
              between(-weight, weight),
          ];
          return (frequency, knots);
        }(),
    ];
    return (x) {
      var sum = 0.0;
      for (final (frequency, knots) in waves) {
        final at = x * frequency;
        final knot = at.floor();
        final into = at - knot;
        final blend = into * into * (3 - 2 * into);
        sum += knots[knot] + (knots[knot + 1] - knots[knot]) * blend;
      }
      return sum;
    };
  }

  Path ridge(double at, double height, double turns, double canopy) {
    final land = contour(turns, 0.5, 6);
    final trees = contour(70, 0.6, 2);
    final stands = contour(5, 0.6, 3);
    final path = Path()..moveTo(0, 2);
    final steps = (size.width / 1.2).round();
    for (var step = 0; step <= steps; step++) {
      final x = step / steps;
      final tree = canopy == 0
          ? 0
          : canopy * (1 - trees(x).abs()) * (0.7 + 0.6 * stands(x));
      path.lineTo(x, at - land(x) * height - tree);
    }
    return path
      ..lineTo(1, 2)
      ..close();
  }

  void hill(
    double at,
    double height,
    int tone,
    int mist, {
    double turns = 1.6,
    double canopy = 0,
    double fall = 0.24,
    double relief = 0.5,
    double detail = 0.5,
  }) {
    final area = Rect.fromLTRB(0, at - 0.25, 1, at + 0.35);
    final shift = Offset(at * 7.3, at * 3.1);
    final light = _fade(_mix(tone, mist, 0.45), relief);
    final shade = _fade(_mix(tone, 0xFF000000, 0.45), relief);
    canvas
      ..save()
      ..clipPath(ridge(at, height, turns, canopy))
      ..drawRect(area, Paint()..color = Color(tone));
    texture(light, 0.45, 0.8, const Size(0.9, 0.5), area: area, at: shift);
    for (final (color, to) in [(shade, 0.2), (light, 0.8)]) {
      texture(
        color,
        0.5,
        to,
        Size(detail, detail * 0.62),
        area: area,
        at: shift,
        turn: 0.2,
        field: _Field.slope,
      );
    }
    canvas
      ..drawRect(
        area,
        linear(
          Offset(0, at - height),
          Offset(0, at + fall),
          [_fade(mist, 0), _fade(mist, 0.35), _fade(mist, 0.85)],
          const [0, 0.45, 1],
        ),
      )
      ..restore();
  }

  void finish(double vignette, double noise) {
    _halo(all.center, all.bottomRight.distance * 0.525, [
      for (final (stop, a) in const [(0.35, 0.0), (0.7, 0.3), (1.0, 1.0)])
        (stop, _fade(0, vignette * a)),
    ]);
    final scale = Size.square(_texels / size.width);
    texture(_fade(0xFFFFFFFF, noise), 0.5, 1, scale, field: _Field.grain);
    texture(_fade(0xFF000000, noise), 0.5, 0, scale, field: _Field.grain);
  }
}

Iterable<void> _goldenSea(_Easel e) sync* {
  const horizon = 0.84;
  const sun = Offset(0.56, 0.725);
  e
    ..wash(
      const Rect.fromLTWH(0, 0, 1, horizon),
      const [0xFF55678C, 0xFF93859B, 0xFFD79F88, 0xFFF3B173, 0xFFEE9E58],
      const [0, 0.35, 0.65, 0.86, 1],
    )
    ..clouds(horizon, 0xB3F3B79A, 0x8C75647F, 0.5, const Size(3, 1.6));
  yield null;
  e
    ..glow(sun, 0.95, 0x99FFC27A)
    ..glow(sun, 0.4, 0xB3FFDFA0)
    ..glow(sun, 0.13, 0xCCFFF1C4)
    ..glow(sun, 0.05, 0xFFFFFDF2, core: 0.5)
    ..wash(
      Rect.fromLTRB(0, horizon, 1, e.all.bottom),
      const [0xFFDD9C68, 0xFFA37268, 0xFF565065, 0xFF30364C],
      const [0, 0.2, 0.6, 1],
    );
  yield null;
  yield* e.ripples(horizon, 0xFFF0B48C, 0xFF262B42, 0.9);
  e
    ..glitter(horizon, sun.dx, 0xF2FFE3B0)
    ..glow(Offset(sun.dx, horizon), 0.6, 0x80FFC98C, squash: 0.07);
  yield null;
  e.finish(0.3, 0.025);
}

Iterable<void> _lakeDusk(_Easel e) sync* {
  const shore = 0.8;
  const above = Rect.fromLTWH(0, 0, 1, shore);
  final half = Size(e.size.width / 2, e.size.width / 2 * shore);
  final sky = _rasterize(half, (canvas) {
    final s = _Easel(half, e.grain, 91)
      ..begin(canvas)
      ..wash(
        above,
        const [0xFF66719A, 0xFFA68FAE, 0xFFE2ABA4, 0xFFF6CDA6],
        const [0, 0.42, 0.75, 1],
      )
      ..clouds(
        shore,
        0xCCEFB6AE,
        0x996F6A92,
        0.46,
        const Size(3.4, 1.5),
        at: const Offset(0.8, 0.4),
      )
      ..glow(const Offset(0.3, shore), 0.6, 0x80FFD9A8, squash: 0.5);
    for (final (index, (at, height, color)) in const [
      (0.7, 0.05, 0xFFB392A4),
      (0.735, 0.04, 0xFF7F7189),
      (0.775, 0.026, 0xFF494A62),
    ].indexed) {
      canvas.drawPath(
        s.ridge(at, height, 1.6 + index, index * 0.0035),
        s.linear(Offset(0, at - 0.06), const Offset(0, shore), [
          color,
          _mix(color, 0xFFD9A9A2, 0.5),
        ]),
      );
    }
  });
  final whole = Offset.zero & half;
  final water = Rect.fromLTRB(0, shore, 1, e.all.bottom);
  final smooth = Paint()..filterQuality = FilterQuality.low;
  e.canvas
    ..drawImageRect(sky, whole, above, smooth)
    ..save()
    ..clipRect(water)
    ..translate(0, shore * 2)
    ..scale(1, -1)
    ..drawImageRect(
      sky,
      whole,
      above,
      smooth
        ..imageFilter = ui.ImageFilter.blur(
          sigmaX: 0.004,
          sigmaY: 0.012,
          tileMode: TileMode.clamp,
        ),
    )
    ..restore();
  sky.dispose();
  e.wash(water, const [0x40404862, 0x59343C58, 0x99262C44]);
  yield null;
  yield* e.ripples(shore, 0x99F0C4B8, 0x99282D47, 0.4);
  e.finish(0.3, 0.025);
}

Iterable<void> _openSea(_Easel e) sync* {
  const horizon = 0.44;
  e
    ..wash(const Rect.fromLTWH(0, 0, 1, horizon), const [
      0xFF5F9CCF,
      0xFF9CC3DF,
      0xFFD5E3E8,
    ])
    ..clouds(
      horizon,
      0xCCFFFFFF,
      0x40A9BDCE,
      0.5,
      const Size(3.6, 1.8),
      at: const Offset(0.2, 0.7),
    )
    ..wash(
      const Rect.fromLTRB(0, horizon, 1, 1),
      const [0xFF8FB2C2, 0xFF4C86A3, 0xFF2A678A, 0xFF1A4F70],
      const [0, 0.12, 0.5, 1],
    );
  yield null;
  yield* e.ripples(horizon, 0xFFB4D3DF, 0xFF123E58, 0.9);
  e
    ..glow(const Offset(0.5, horizon), 1, 0x73D3E3EA, squash: 0.045)
    ..finish(0.16, 0.035);
}

Iterable<void> _eveningClouds(_Easel e) sync* {
  e
    ..wash(
      e.all,
      const [0xFF4C5F8E, 0xFF8D82A8, 0xFFDDA09A, 0xFFF7C08F],
      const [0, 0.4, 0.75, 1],
    )
    ..clouds(
      1.3,
      0xF2F8B093,
      0x80806A86,
      0.4,
      const Size(1.5, 0.8),
      at: const Offset(0.4, 0.1),
      turn: 0.35,
    )
    ..finish(0.2, 0.04);
}

Iterable<void> _dune(_Easel e) sync* {
  final slope = Path()
    ..moveTo(-0.02, 0.74)
    ..cubicTo(0.2, 0.68, 0.38, 0.4, 0.6, 0.35)
    ..cubicTo(0.74, 0.33, 0.86, 0.47, 1.02, 0.52)
    ..lineTo(1.02, 1.02)
    ..lineTo(-0.02, 1.02)
    ..close();
  final shade = Path()
    ..moveTo(0.6, 0.33)
    ..cubicTo(0.55, 0.46, 0.7, 0.56, 0.6, 0.7)
    ..cubicTo(0.52, 0.82, 0.62, 0.92, 0.58, 1.1)
    ..lineTo(1.2, 1.1)
    ..lineTo(1.2, 0.3)
    ..close();
  e
    ..wash(
      e.all,
      const [0xFF6C96BC, 0xFFAFC5D2, 0xFFE3D9CB],
      const [0, 0.35, 0.55],
    )
    ..hill(
      0.6,
      0.03,
      0xFFC9A98C,
      0xFFE3CDB3,
      turns: 1.2,
      relief: 0.15,
      fall: 0.1,
    );
  yield null;
  e.canvas
    ..save()
    ..clipPath(slope)
    ..drawRect(
      e.all,
      e.linear(const Offset(0.35, 0.35), const Offset(0.15, 1), const [
        0xFFECC090,
        0xFFC68A5C,
      ]),
    );
  e
    ..texture(
      0x809C6440,
      0.5,
      0.2,
      const Size(0.9, 0.15),
      turn: -0.35,
      field: _Field.slope,
    )
    ..texture(0x40FFE2B8, 0.5, 0.9, const Size(1.6, 0.7), turn: -0.5);
  e.canvas
    ..drawPath(
      shade,
      e.linear(const Offset(0.55, 0.4), const Offset(0.95, 1), const [
        0xF2573D36,
        0xE08E674F,
      ])..maskFilter = const MaskFilter.blur(BlurStyle.normal, 0.007),
    )
    ..clipPath(shade);
  e.texture(
    0x33C99C7C,
    0.5,
    0.85,
    const Size(1.1, 0.24),
    turn: 0.6,
    field: _Field.slope,
  );
  e.canvas.restore();
  e.finish(0.2, 0.03);
}
