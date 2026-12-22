import "dart:async";
import "dart:math" as math;

import "package:flutter/scheduler.dart";
import "package:flutter/widgets.dart";
import "package:photos/ui/explore/explore_common.dart";

/// The analysing screen, in its Collage version: one tile flicks through
/// photos, opens into a loose collage of them, takes them back in, and does
/// it again with other photos. It keeps going for as long as the library is
/// being looked through. When the memory is ready the tile is left holding
/// the memory's first photo and grows, where it stands, until it fills the
/// screen.
class ExploreAnalysing extends StatefulWidget {
  const ExploreAnalysing({
    required this.pool,
    required this.first,
    required this.onDone,
    super.key,
  });

  /// The photos found so far. The list grows while the screen is up.
  final List<ExplorePhoto> Function() pool;

  /// The first photo of the memory, once the memory is ready.
  final ExplorePhoto? Function() first;

  final VoidCallback onDone;

  @override
  State<ExploreAnalysing> createState() => _ExploreAnalysingState();
}

class _Flick {
  _Flick(this.at, this.photo, {this.last = false});
  final double at;
  final ExplorePhoto photo;
  final bool last;
}

class _Size {
  _Size(this.at, this.from, this.to, this.length, this.curve);
  final double at;
  final double from;
  final double to;
  final double length;
  final Curve curve;
}

class _Burst {
  _Burst(this.at, this.photos, this.mirror);
  final double at;
  final List<ExplorePhoto> photos;
  final bool mirror;
  double? gather;
}

class _ExploreAnalysingState extends State<ExploreAnalysing>
    with SingleTickerProviderStateMixin {
  // Where the twelve photos of a collage stand around the tile, and how big
  // each one is: x, y, width, height.
  static const _slots = <List<double>>[
    [-118, -150, 120, 150],
    [-10, -176, 150, 100],
    [122, -140, 110, 140],
    [-128, -12, 104, 130],
    [128, 0, 120, 90],
    [-96, 128, 140, 100],
    [30, 150, 104, 136],
    [136, 120, 100, 124],
    [-40, -84, 84, 84],
    [72, -62, 76, 96],
    [-170, 90, 70, 90],
    [176, -40, 64, 64],
  ];
  static const _tilt = <double>[-7, 5, 8, -6, 6, -8, 4, -5, 9, -4, 7, -9];
  static const _jitter = <List<double>>[
    [6, 10],
    [-8, -6],
    [10, 6],
    [-6, -10],
    [8, -8],
    [-10, 8],
    [6, -6],
    [-8, 10],
    [-6, 6],
    [8, -4],
    [10, -10],
    [-10, -8],
  ];
  static const _spread = Cubic(0.2, 0.5, 0.3, 1);

  late final List<int> _rank = [
    for (var i = 0; i < _slots.length; i++)
      [
        for (var j = 0; j < _slots.length; j++)
          if (_nearer(j, i)) j,
      ].length,
  ];

  late final Ticker _ticker;
  double _now = 0;
  bool _dead = false;

  final List<_Flick> _flicks = [];
  final List<_Size> _sizes = [];
  final List<_Burst> _bursts = [];
  int _cursor = 0;
  double? _grow;
  ExplorePhoto? _final;

  static bool _nearer(int j, int i) {
    final a = math.sqrt(
      _slots[j][0] * _slots[j][0] + _slots[j][1] * _slots[j][1],
    );
    final b = math.sqrt(
      _slots[i][0] * _slots[i][0] + _slots[i][1] * _slots[i][1],
    );
    return a < b || (a == b && j < i);
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) {
      setState(() => _now = elapsed.inMicroseconds / 1000);
    })..start();
    unawaited(_play());
  }

  @override
  void dispose() {
    _dead = true;
    _ticker.dispose();
    super.dispose();
  }

  Future<bool> _wait(double ms) async {
    await Future<void>.delayed(Duration(microseconds: (ms * 1000).round()));
    return !_dead && mounted;
  }

  ExplorePhoto? _next() {
    final pool = widget.pool();
    if (pool.isEmpty) return null;
    return pool[_cursor++ % pool.length];
  }

  void _flick(ExplorePhoto? photo, {bool last = false}) {
    if (photo == null) return;
    _flicks.add(_Flick(_now, photo, last: last));
    if (_flicks.length > 3) _flicks.removeAt(0);
  }

  void _sizeTo(double to, double length, Curve curve, {double delay = 0}) {
    final from = _sizes.isEmpty ? 104.0 : _sizes.last.to;
    _sizes.add(_Size(_now + delay, from, to, length, curve));
    if (_sizes.length > 4) _sizes.removeAt(0);
  }

  Future<void> _play() async {
    // Nothing can be shown until the first photos have been found.
    while (widget.pool().isEmpty) {
      if (!await _wait(120)) return;
    }
    _flick(_next());
    _sizeTo(124, 1000, Curves.easeOut, delay: 300);
    if (!await _wait(260)) return;
    for (var i = 0; i < 5; i++) {
      if (!await _wait(200)) return;
      _flick(_next());
    }
    if (!await _wait(240)) return;

    var mirror = false;
    var rounds = 0;
    while (true) {
      final photos = <ExplorePhoto>[];
      for (var i = 0; i < _slots.length; i++) {
        final p = _next();
        if (p != null) photos.add(p);
      }
      final burst = _Burst(_now, photos, mirror);
      _bursts.add(burst);
      _sizeTo(148, 620, kExploreExpo);
      if (!await _wait(mirror ? 1850 : 2050)) return;
      burst.gather = _now;
      _sizeTo(mirror ? 132 : 116, 460, kExploreSettle, delay: 120);
      rounds++;
      if (!await _wait(640)) return;
      _bursts.remove(burst);
      final ready = widget.first();
      if (rounds >= 2 && ready != null) {
        _final = ready;
        break;
      }
      for (var i = 0; i < 5; i++) {
        _flick(_next());
        if (!await _wait(200)) return;
      }
      if (!await _wait(40)) return;
      mirror = !mirror;
    }

    // The tile is left holding the memory's first photo, then grows into it.
    _flick(_final, last: true);
    if (!await _wait(820)) return;
    _grow = _now;
    if (!await _wait(860)) return;
    widget.onDone();
  }

  double _size() {
    var size = 104.0;
    for (final s in _sizes) {
      if (_now < s.at) continue;
      size = exploreLerp(
        s.from,
        s.to,
        s.curve.transform(exploreAt(_now, s.at, s.length)),
      );
    }
    return size;
  }

  @override
  Widget build(BuildContext context) {
    return ExploreFrame(
      color: kExploreCream,
      builder: (context, h) {
        final dy = (h - kExploreH) / 2;
        const cx = kExploreW / 2;
        final cy = 300 + dy;
        final leaving = _grow == null ? 0.0 : exploreAt(_now, _grow!, 300);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            for (final b in _bursts) ..._cards(b, cx, cy),
            if (_grow == null) _hero(cx, cy) else _growing(cx, cy, h),
            Positioned(
              left: 28,
              right: 28,
              top: 588 + dy,
              child: Opacity(
                opacity: 1 - leaving,
                child: Text(
                  "Analysing your photos",
                  textAlign: TextAlign.center,
                  style: exploreOutfit(
                    26,
                    FontWeight.w600,
                    kExploreInk,
                    line: 32,
                    spacing: -0.26,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _cards(_Burst b, double cx, double cy) {
    final grow = exploreLerp(
      1,
      1.07,
      _spread.transform(exploreAt(_now, b.at, 2300)),
    );
    final out = <Widget>[];
    // The four small photos stand in front of the eight large ones.
    final order = [
      for (var i = 0; i < b.photos.length; i++)
        if (i < 8) i,
      for (var i = 0; i < b.photos.length; i++)
        if (i >= 8) i,
    ];
    for (final i in order) {
      final q = _slots[i];
      final m = b.mirror ? -1.0 : 1.0;
      final tx = m * (q[0] + _jitter[i][0]);
      final ty = q[1] + _jitter[i][1];
      final r = m * _tilt[i];
      final a = kExploreExpo.transform(
        exploreAt(_now, b.at + _rank[i] * 22, 720),
      );
      var x = tx * a;
      var y = ty * a;
      var turn = exploreLerp(-r * 0.6, r, a);
      var scale = exploreLerp(0.6, 1, a);
      var opacity = exploreClamp(a / 0.12);
      final g = b.gather;
      if (g != null) {
        final start = g + (b.photos.length - 1 - _rank[i]) * 12;
        if (_now >= start) {
          final back = kExploreSettle.transform(exploreAt(_now, start, 440));
          x = tx * (1 - back);
          y = ty * (1 - back);
          turn = r * (1 - back);
          scale = exploreLerp(1, 0.6, back);
          opacity = back < 0.85 ? 1 : 1 - (back - 0.85) / 0.15;
        }
      }
      if (opacity <= 0) continue;
      final p = b.photos[i];
      out.add(
        Positioned(
          left: cx + x * grow - q[2] / 2,
          top: cy + y * grow - q[3] / 2,
          width: q[2],
          height: q[3],
          child: Transform.rotate(
            angle: turn * math.pi / 180,
            child: Transform.scale(
              scale: scale * grow,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(9),
                child: ExploreCover(
                  p.small,
                  focus: p.focus,
                  opacity: exploreClamp(opacity),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return out;
  }

  Widget _hero(double cx, double cy) {
    final size = _size();
    final enter = kExploreExpo.transform(exploreAt(_now, 0, 420));
    final open = _bursts.any((b) => b.gather == null || _now < b.gather! + 120);
    final layers = <Widget>[];
    for (var i = 0; i < _flicks.length; i++) {
      final f = _flicks[i];
      final latest = i == _flicks.length - 1;
      if (latest) {
        final pop = kExploreExpo.transform(exploreAt(_now, f.at, 260));
        layers.insert(
          0,
          Positioned.fill(
            child: Transform.scale(
              scale: exploreLerp(1.05, 1, pop),
              child: ExploreCover(
                f.last ? f.photo.large : f.photo.small,
                focus: f.last ? Alignment.center : f.photo.focus,
              ),
            ),
          ),
        );
      } else if (i == _flicks.length - 2) {
        // The photo before fades off the top of the new one.
        final fade = 1 - exploreAt(_now, _flicks.last.at, 110);
        if (fade > 0) {
          layers.add(
            Positioned.fill(
              child: Opacity(
                opacity: fade,
                child: ExploreCover(f.photo.small, focus: f.photo.focus),
              ),
            ),
          );
        }
      }
    }
    return Positioned(
      left: cx - size / 2 - 12,
      top: cy - size / 2 - 12,
      width: size + 24,
      height: size + 24,
      child: Opacity(
        opacity: enter,
        child: Transform.scale(
          scale: exploreLerp(0.92, 1, enter),
          child: Stack(
            children: [
              Positioned(
                left: 12,
                top: 12,
                right: 12,
                bottom: 12,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: ColoredBox(
                    color: const Color(0xFFE9E7DF),
                    child: Stack(children: layers),
                  ),
                ),
              ),
              for (final corner in const [
                Alignment.topLeft,
                Alignment.topRight,
                Alignment.bottomLeft,
                Alignment.bottomRight,
              ])
                Align(
                  alignment: corner,
                  child: AnimatedOpacity(
                    opacity: open ? 0 : 1,
                    duration: const Duration(milliseconds: 250),
                    child: Container(
                      width: 4,
                      height: 4,
                      decoration: BoxDecoration(
                        color: kExploreButtonGreen,
                        borderRadius: BorderRadius.circular(1),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _growing(double cx, double cy, double h) {
    final photo = _final!;
    final size = _size();
    final t = kExploreGrow.transform(exploreAt(_now, _grow!, 820));
    final from = Rect.fromCenter(
      center: Offset(cx, cy),
      width: size,
      height: size,
    );
    final rect = Rect.lerp(from, Rect.fromLTWH(0, 0, kExploreW, h), t)!;
    return Positioned.fromRect(
      rect: rect,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16 * (1 - t)),
        child: ExploreCover(
          photo.large,
          focus: Alignment.lerp(Alignment.center, photo.focus, t)!,
        ),
      ),
    );
  }
}
