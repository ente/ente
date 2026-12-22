import "dart:math" as math;

import "package:flutter/widgets.dart";
import "package:photos/ui/explore/explore_common.dart";

/// One crayon mark: what it is, how long after its photo it comes in (in
/// seconds), where it sits on the 390 by 844 page, and its size and turn.
class ExploreDoodle {
  const ExploreDoodle(
    this.kind,
    this.t,
    this.x,
    this.y,
    this.a, [
    this.b = 0,
    this.c = 0,
  ]);

  /// S star, R rainbow, T sparkle, H heart, B butterfly, D flower, K clover,
  /// P party hat, W wave, Q squiggle, M three strokes.
  final String kind;
  final double t;
  final double x;
  final double y;
  final double a;
  final double b;
  final double c;
}

/// The marks that come in with each landing photo of the memory, hugging its
/// outside corners. One list per arrangement, one entry per landing photo.
const kExploreDoodleSets = <List<List<ExploreDoodle>>>[
  [
    [
      ExploreDoodle("S", 0, 26, 154, 58, -12),
      ExploreDoodle("R", 0.08, 134, 156, 0.5, -4),
      ExploreDoodle("T", 0.2, 12, 330, 18, 26, 6),
    ],
    [
      ExploreDoodle("H", 0.04, 296, 324, 0.46, 10),
      ExploreDoodle("B", 0.14, 92, 574, 60, -10),
    ],
    [
      ExploreDoodle("D", 0.04, 346, 494, 56, 0),
      ExploreDoodle("K", 0.12, 180, 748, 40, -8),
      ExploreDoodle("Q", 0.18, 30, 726, 0.7),
    ],
  ],
  [
    [
      ExploreDoodle("B", 0.04, 46, 184, 62, -8),
      ExploreDoodle("S", 0.1, 340, 190, 56, 8),
      ExploreDoodle("T", 0.18, 366, 150, 16, 24, -6),
      ExploreDoodle("W", 0.2, 20, 722, 150, -5),
    ],
    [
      ExploreDoodle("H", 0.04, 58, 326, 0.44, -12),
      ExploreDoodle("D", 0.12, 334, 658, 56, 1),
      ExploreDoodle("P", 0.18, 40, 660, 32, -14),
    ],
  ],
  [
    [
      ExploreDoodle("D", 0.04, 256, 132, 56, 0),
      ExploreDoodle("S", 0.12, 30, 304, 50, -8),
      ExploreDoodle("T", 0.2, 12, 150, 16, 24, 6),
    ],
    [
      ExploreDoodle("H", 0.04, 362, 322, 0.44, 10),
      ExploreDoodle("K", 0.12, 128, 322, 40, -10),
      ExploreDoodle("B", 0.2, 124, 548, 58, -8),
    ],
    [
      ExploreDoodle("R", 0.04, 338, 650, 0.48, 8),
      ExploreDoodle("P", 0.14, 48, 566, 30, -12),
    ],
  ],
  [
    [
      ExploreDoodle("S", 0, 40, 106, 58, -12),
      ExploreDoodle("D", 0.1, 262, 100, 58, 0),
      ExploreDoodle("K", 0.2, 60, 430, 36, -8),
    ],
    [
      ExploreDoodle("H", 0.04, 352, 446, 0.5, 10),
      ExploreDoodle("B", 0.12, 126, 770, 58, -8),
      ExploreDoodle("R", 0.2, 64, 640, 0.48, -6),
    ],
  ],
  [
    [
      ExploreDoodle("B", 0.04, 128, 100, 60, -8),
      ExploreDoodle("S", 0.1, 352, 104, 56, 8),
      ExploreDoodle("P", 0.2, 318, 464, 30, 12),
    ],
    [
      ExploreDoodle("D", 0.04, 38, 446, 56, 1),
      ExploreDoodle("H", 0.12, 262, 768, 0.5, 10),
      ExploreDoodle("W", 0.2, 278, 620, 96, 0),
    ],
  ],
  [
    [
      ExploreDoodle("K", 0.04, 258, 104, 38, 8),
      ExploreDoodle("S", 0.12, 32, 414, 54, -8),
    ],
    [
      ExploreDoodle("D", 0.04, 116, 404, 58, 0),
      ExploreDoodle("H", 0.12, 350, 410, 0.5, 10),
      ExploreDoodle("R", 0.2, 60, 700, 0.46, -6),
      ExploreDoodle("P", 0.26, 358, 734, 28, 12),
    ],
  ],
];

/// The marks on the first, full-screen photo of the place.
const kExploreDoodlesPlace = <ExploreDoodle>[
  ExploreDoodle("S", 0.08, 330, 96, 54, 10),
  ExploreDoodle("T", 0.17, 292, 62, 22, 30, 5),
  ExploreDoodle("D", 0.42, 52, 640, 56, 1),
  ExploreDoodle("W", 0.95, 112, 772, 170, 2),
];

/// The marks on the first, full-screen photo of the person.
const kExploreDoodlesPerson = <ExploreDoodle>[
  ExploreDoodle("S", 0.08, 330, 108, 54, 10),
  ExploreDoodle("T", 0.17, 292, 74, 20, 30, -7),
  ExploreDoodle("D", 0.42, 52, 132, 56, 0),
  ExploreDoodle("H", 0.72, 344, 640, 0.46, 12),
  ExploreDoodle("W", 1.3, 112, 790, 170, 2),
];

class _Shape {
  const _Shape(this.w, this.h, this.ox, this.oy);
  final double w;
  final double h;
  final double ox;
  final double oy;
}

const _shapes = <String, _Shape>{
  "S": _Shape(140, 140, 70, 70),
  "R": _Shape(100, 100, 50, 72),
  "T": _Shape(110, 110, 55, 55),
  "H": _Shape(160, 160, 80, 80),
  "B": _Shape(140, 120, 70, 60),
  "D": _Shape(150, 150, 75, 75),
  "K": _Shape(110, 120, 55, 55),
  "P": _Shape(80, 110, 40, 60),
  "W": _Shape(440, 180, 17, 82),
  "Q": _Shape(200, 110, 16, 90),
  "M": _Shape(140, 270, 26, 190),
};

const _rad = math.pi / 180;

/// The picture files of the marks, for loading them ahead of the memory.
const kExploreDoodleAssets = <String>[
  "assets/explore/doodle-S.png",
  "assets/explore/doodle-R.png",
  "assets/explore/doodle-T.png",
  "assets/explore/doodle-H.png",
  "assets/explore/doodle-B.png",
  "assets/explore/doodle-D0.png",
  "assets/explore/doodle-D1.png",
  "assets/explore/doodle-K.png",
  "assets/explore/doodle-P.png",
  "assets/explore/doodle-W.png",
  "assets/explore/doodle-Q.png",
];

double _scaleX(ExploreDoodle d) => switch (d.kind) {
  "S" => d.a / 104,
  "R" => d.a / 0.5,
  "T" => d.a / 100,
  "H" => d.a,
  "B" => d.a / 116,
  "D" => d.a / 116,
  "K" => d.a / 66,
  "P" => d.a / 62,
  "W" => d.a / 405,
  "Q" => d.a,
  "M" => d.b,
  _ => 1,
};

double _scaleY(ExploreDoodle d) => d.kind == "T" ? d.b / 100 : _scaleX(d);

double _turn(ExploreDoodle d) => switch (d.kind) {
  "T" => d.c,
  "D" || "Q" => 0,
  "M" => d.a,
  _ => d.b,
};

/// The spots a mark covers on the page, and how far round each it reaches:
/// used to keep marks off people's faces.
({List<Offset> at, double reach}) exploreDoodleCover(ExploreDoodle d) {
  final turn = _turn(d) * _rad;
  Offset along(double far, [double up = 0]) => Offset(
    d.x + far * math.cos(turn) + up * math.sin(turn),
    d.y + far * math.sin(turn) - up * math.cos(turn),
  );
  switch (d.kind) {
    case "W":
      return (at: [for (var i = 0; i <= 4; i++) along(d.a * i / 4)], reach: 16);
    case "Q":
      final len = 167 * d.a;
      return (
        at: [for (var i = 0; i <= 3; i++) along(len * i / 3, 22 * d.a)],
        reach: 30 * d.a + 6,
      );
    case "M":
      final len = 174 * d.b;
      return (
        at: [for (var i = 0; i <= 3; i++) along(40 * d.b, len * i / 3)],
        reach: 50 * d.b,
      );
    case "R":
      return (at: [along(0, 45 * d.a)], reach: 86 * d.a);
    case "H":
      return (at: [along(0)], reach: 62 * d.a);
    case "T":
      return (at: [along(0)], reach: math.max(d.a, d.b) / 2);
    default:
      return (at: [along(0)], reach: d.a / 2);
  }
}

/// Where a spot in a photo ends up when the photo fills [dest], cropped the
/// way [ExploreCover] crops it.
Rect exploreCoverRect(ExplorePhoto photo, Rect dest, Rect inPhoto) {
  final aspect = photo.aspect <= 0 ? 0.75 : photo.aspect;
  final destAspect = dest.width / dest.height;
  double w;
  double h;
  if (aspect > destAspect) {
    h = dest.height;
    w = h * aspect;
  } else {
    w = dest.width;
    h = w / aspect;
  }
  final left = dest.left + (dest.width - w) * (photo.focus.x + 1) / 2;
  final top = dest.top + (dest.height - h) * (photo.focus.y + 1) / 2;
  return Rect.fromLTWH(
    left + inPhoto.left * w,
    top + inPhoto.top * h,
    inPhoto.width * w,
    inPhoto.height * h,
  ).intersect(dest);
}

/// True if the mark would sit on somebody's face in [photo] shown in [dest].
bool exploreDoodleOnFace(
  ExploreDoodle d,
  double dy,
  ExplorePhoto photo,
  Rect dest,
) {
  if (photo.faces.isEmpty) return false;
  final cover = exploreDoodleCover(d);
  for (final face in photo.faces) {
    final shown = exploreCoverRect(photo, dest, face);
    if (shown.width <= 0 || shown.height <= 0) continue;
    final wide = shown.inflate(shown.shortestSide * 0.18 + cover.reach);
    for (final p in cover.at) {
      if (wide.contains(p.translate(0, dy))) return true;
    }
  }
  return false;
}

double _keys(double u, List<double> at, List<double> values) {
  if (u <= at.first) return values.first;
  for (var i = 1; i < at.length; i++) {
    if (u <= at[i]) {
      final k = (u - at[i - 1]) / (at[i] - at[i - 1]);
      return values[i - 1] + (values[i] - values[i - 1]) * k;
    }
  }
  return values.last;
}

double _swing(double seconds, double period) {
  // Back and forth, easing at each end.
  final u = (seconds / period) % 2;
  final k = u <= 1 ? u : 2 - u;
  return Curves.easeInOut.transform(k);
}

/// One mark, [age] milliseconds after it began, at [opacity].
class ExploreDoodleMark extends StatelessWidget {
  const ExploreDoodleMark({
    required this.doodle,
    required this.age,
    required this.dy,
    this.opacity = 1,
    super.key,
  });

  final ExploreDoodle doodle;
  final double age;
  final double dy;
  final double opacity;

  @override
  Widget build(BuildContext context) {
    final d = doodle;
    final shape = _shapes[d.kind];
    if (shape == null || age < 0 || opacity <= 0) {
      return const SizedBox.shrink();
    }
    final s = age / 1000;
    var scale = 1.0;
    var turn = 0.0;
    var shift = Offset.zero;
    var stretchY = 1.0;
    var fade = 1.0;
    CustomClipper<Path>? reveal;

    double pop() {
      final u = exploreClamp(s / 0.32);
      turn += _keys(u, const [0, 0.35, 0.6, 0.8, 1], const [-22, -6, 1, 0, 0]);
      return _keys(
        u,
        const [0, 0.35, 0.6, 0.8, 1],
        const [0, 1.13, 0.96, 1.02, 1],
      );
    }

    void twinkle() {
      if (s < 0.32) return;
      final u = ((s - 0.32) / 1.15) % 1;
      scale *= _keys(
        u,
        const [0, 0.3, 0.45, 0.6, 1],
        const [1, 1.02, 1.24, 1, 1],
      );
      turn += _keys(u, const [0, 0.3, 0.45, 0.6, 1], const [0, 7, 12, 4, 0]);
    }

    void rock() => turn += exploreLerp(-9, 8, _swing(s, 2.1));

    void bob() {
      final k = _swing(s, 1.1);
      shift = Offset(exploreLerp(0, 3, k), exploreLerp(-4, 5, k));
    }

    const draw = Cubic(0.35, 0.1, 0.45, 1);
    switch (d.kind) {
      case "S":
      case "T":
        scale = pop();
        twinkle();
      case "K":
      case "P":
        scale = pop();
        rock();
      case "B":
        scale = pop();
        bob();
      case "D":
        // It opens petal by petal, round from the top.
        reveal = _Sweep(exploreClamp(s / 0.5));
        scale = _keys(
          exploreClamp(s / 0.55),
          const [0, 0.6, 0.85, 1],
          const [0.86, 1.05, 0.98, 1],
        );
        rock();
      case "H":
        fade = exploreClamp(s / 0.16);
        scale = _keys(
          exploreClamp(s / 0.36),
          const [0, 0.55, 0.8, 1],
          const [0.5, 1.1, 0.97, 1],
        );
        if (s >= 0.36) {
          final u = ((s - 0.36) / 0.95) % 1;
          scale *= _keys(
            u,
            const [0, 0.14, 0.28, 0.4, 0.54, 1],
            const [1, 1.14, 1, 1.07, 1, 1],
          );
          turn += _keys(u, const [0, 0.14, 0.28, 1], const [0, -3, 0, 0]);
        }
      case "R":
        // Traced on from its left foot, over the top, to its right foot.
        reveal = _Wipe(draw.transform(exploreClamp(s / 0.5)), fromBelow: false);
        turn += exploreLerp(-3, 3, _swing(s + 1.15, 2.3));
      case "W":
      case "Q":
        reveal = _Wipe(draw.transform(exploreClamp(s / 0.3)), fromBelow: false);
        stretchY = exploreLerp(1, 0.72, _swing(math.max(0, s - 0.3), 0.65));
      case "M":
        reveal = _Wipe(draw.transform(exploreClamp(s / 0.24)), fromBelow: true);
        bob();
    }

    Widget picture = Image.asset(
      d.kind == "D"
          ? "assets/explore/doodle-D${d.b >= 1 ? 1 : 0}.png"
          : "assets/explore/doodle-${d.kind}.png",
      width: shape.w,
      height: shape.h,
      fit: BoxFit.fill,
      filterQuality: FilterQuality.medium,
      gaplessPlayback: true,
    );
    if (reveal != null) picture = ClipPath(clipper: reveal, child: picture);

    final origin = Offset(shape.ox, shape.oy);
    final m = Matrix4.identity()
      ..translateByDouble(shift.dx, shift.dy, 0, 1)
      ..rotateZ((_turn(d) + turn) * _rad)
      ..scaleByDouble(_scaleX(d) * scale, _scaleY(d) * scale * stretchY, 1, 1);
    return Positioned(
      left: d.x - shape.ox,
      top: d.y + dy - shape.oy,
      width: shape.w,
      height: shape.h,
      child: IgnorePointer(
        child: Opacity(
          opacity: exploreClamp(opacity * fade),
          child: Transform(origin: origin, transform: m, child: picture),
        ),
      ),
    );
  }
}

class _Wipe extends CustomClipper<Path> {
  const _Wipe(this.progress, {required this.fromBelow});
  final double progress;
  final bool fromBelow;

  @override
  Path getClip(Size size) => Path()
    ..addRect(
      fromBelow
          ? Rect.fromLTRB(
              0,
              size.height * (1 - progress),
              size.width,
              size.height,
            )
          : Rect.fromLTWH(0, 0, size.width * progress, size.height),
    );

  @override
  bool shouldReclip(_Wipe old) => old.progress != progress;
}

class _Sweep extends CustomClipper<Path> {
  const _Sweep(this.progress);
  final double progress;

  @override
  Path getClip(Size size) {
    final rect = Offset.zero & size;
    if (progress >= 1) return Path()..addRect(rect);
    final c = rect.center;
    return Path()
      ..moveTo(c.dx, c.dy)
      ..arcTo(
        Rect.fromCircle(center: c, radius: size.longestSide),
        -math.pi / 2 - 0.35,
        2 * math.pi * progress,
        false,
      )
      ..close();
  }

  @override
  bool shouldReclip(_Sweep old) => old.progress != progress;
}
