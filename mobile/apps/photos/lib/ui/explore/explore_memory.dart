import "dart:math" as math;

import "package:flutter/scheduler.dart";
import "package:flutter/widgets.dart";
import "package:photos/ui/explore/explore_common.dart";
import "package:photos/ui/explore/explore_doodles.dart";

/// The memory, in its Stack version. One photo fills the screen. Smaller
/// photos in white frames land on top of it on the beat; the last one to land
/// grows until it fills the screen and the next ones land on that. The place
/// comes first. Then the photo on screen becomes the front of a ring of
/// photos, the ring whirls, and it comes back in on the person's first photo.
class ExploreMemory extends StatefulWidget {
  const ExploreMemory({required this.data, required this.onDone, super.key});

  final ExploreData data;
  final VoidCallback onDone;

  @override
  State<ExploreMemory> createState() => _ExploreMemoryState();
}

class _Landing {
  _Landing(this.at, this.photo, this.rect);
  final double at;
  final ExplorePhoto photo;
  final Rect rect;
}

class _Set {
  _Set(this.layout, this.back);

  /// Which arrangement the photos land in.
  final int layout;

  /// The photo that fills the screen while they land.
  final ExplorePhoto back;
  final List<_Landing> landings = [];
  double growAt = 0;
}

/// The crayon marks on a photo that fills the screen on its own.
class _Marks {
  _Marks(this.at, this.until, this.photo, this.marks);
  final double at;
  final double until;
  final ExplorePhoto photo;
  final List<ExploreDoodle> marks;
}

class _Back {
  _Back(this.at, this.photo);
  final double at;
  final ExplorePhoto photo;
}

class _Title {
  _Title(this.at, this.length, this.words);
  final double at;
  final double length;
  final String words;
}

class _ExploreMemoryState extends State<ExploreMemory>
    with SingleTickerProviderStateMixin {
  // Where the smaller photos land, one list per set: left, top, width,
  // height on the 390 by 844 page. The first three belong to the place, the
  // last three to the person.
  static const _layouts = <List<List<double>>>[
    [
      [18, 150, 196, 262],
      [98, 318, 196, 262],
      [176, 486, 196, 262],
    ],
    [
      [34, 180, 322, 484],
      [60, 326, 270, 196],
    ],
    [
      [24, 128, 236, 178],
      [130, 318, 236, 236],
      [40, 566, 252, 190],
    ],
    [
      [16, 96, 250, 334],
      [124, 440, 250, 334],
    ],
    [
      [124, 96, 250, 334],
      [16, 440, 250, 334],
    ],
    [
      [26, 100, 236, 316],
      [112, 400, 252, 338],
    ],
  ];
  // Slow enough to take each photo in.
  static const double _beat = 1150;
  static const double _growLength = 650;
  static const double _afterGrow = 900;
  static const double _whirlLength = 1700;
  static const _land = Cubic(0.2, 0.9, 0.3, 1);

  // The ring: how far apart its photos stand, how wide it is, and where the
  // camera is when it has pulled back.
  static const double _step = 20;
  static const double _radius = 640;
  static const double _cardW = 190;
  static const double _cardH = 392;
  static const double _lens = 1400;

  late final Ticker _ticker;
  double _now = 0;
  bool _done = false;

  final List<_Back> _backs = [];
  final List<_Set> _sets = [];
  final List<_Title> _titles = [];
  final List<_Marks> _marks = [];
  double? _whirlAt;
  double _end = 0;
  late final List<ExplorePhoto> _ringBefore;
  late final List<ExplorePhoto> _ringAfter;

  @override
  void initState() {
    super.initState();
    _plan();
    _ticker = createTicker((elapsed) {
      final now = elapsed.inMicroseconds / 1000;
      if (now >= _end && !_done) {
        _done = true;
        widget.onDone();
      }
      setState(() => _now = now);
    })..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  /// Works out when everything happens, once, from the photos there are.
  void _plan() {
    final place = widget.data.place;
    final person = widget.data.person;
    var t = 0.0;
    if (place.isEmpty) {
      // Home could not be found: the memory is the person alone.
      _backs.add(_Back(0, person.first));
      _titles.add(_Title(300, 1500, "Your favourite\nperson"));
      t += 2300;
      _marks.add(_Marks(0, t, person.first, kExploreDoodlesPerson));
      _end = _part(person.first, person.sublist(1), const [3, 4, 5], t, 2600);
      return;
    }
    _backs.add(_Back(0, place.first));
    _titles.add(_Title(300, 1500, "Around home"));
    t += 2300;
    _marks.add(_Marks(0, t, place.first, kExploreDoodlesPlace));
    t = _part(place.first, place.sublist(1), const [0, 1, 2], t, 1700);
    if (person.isEmpty) {
      _end = t;
      return;
    }

    // Place to person. The ring starts with the photo that is on screen at
    // its front and ends with the person's first photo there.
    final pool = widget.data.pool;
    ExplorePhoto fill(int i) =>
        pool.isEmpty ? place[i % place.length] : pool[i % pool.length];
    _ringBefore = [
      for (var j = 0; j < 18; j++)
        if (j == 8)
          place.last
        else if (j < 8 && j < place.length - 1)
          place[j]
        else
          fill(j),
    ];
    _ringAfter = [
      for (var j = 0; j < 18; j++)
        j < person.length ? person[j] : _ringBefore[j],
    ];
    _whirlAt = t;
    _backs.add(_Back(t + _whirlLength, person.first));
    _titles.add(_Title(t + 1750, 1400, "Your favourite\nperson"));
    t += 3300;
    _marks.add(
      _Marks(_whirlAt! + _whirlLength, t, person.first, kExploreDoodlesPerson),
    );
    t = _part(person.first, person.sublist(1), const [3, 4, 5], t, 2600);
    _end = t;
  }

  double _part(
    ExplorePhoto first,
    List<ExplorePhoto> photos,
    List<int> sets,
    double start,
    double hold,
  ) {
    var t = start;
    var gi = 0;
    var k = 0;
    var back = first;
    _Set? current;
    for (var i = 0; i < photos.length; i++) {
      final last = i == photos.length - 1;
      final layout = _layouts[sets[gi % sets.length]];
      final r = layout[k];
      current ??= _Set(sets[gi % sets.length], back);
      current.landings.add(
        _Landing(t, photos[i], Rect.fromLTWH(r[0], r[1], r[2], r[3])),
      );
      t += _beat;
      if (last || k == layout.length - 1) {
        current.growAt = t;
        _backs.add(_Back(t + _growLength, photos[i]));
        _sets.add(current);
        current = null;
        back = photos[i];
        t += last ? hold + _growLength : _growLength + _afterGrow;
        gi++;
        k = 0;
      } else {
        k++;
      }
    }
    if (photos.isEmpty) t += hold;
    return t;
  }

  @override
  Widget build(BuildContext context) {
    return ExploreFrame(
      color: kExploreCream,
      builder: (context, h) {
        final dy = (h - kExploreH) / 2;
        final whirl = _whirlAt;
        final whirling =
            whirl != null && _now >= whirl && _now < whirl + _whirlLength;
        ExplorePhoto back = _backs.first.photo;
        for (final b in _backs) {
          if (_now >= b.at) back = b.photo;
        }
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            if (!whirling)
              Positioned.fill(
                child: ExploreCover(back.large, focus: back.focus),
              ),
            if (!whirling)
              for (final m in _marks) ..._ownMarks(m, dy, h),
            if (!whirling)
              for (final s in _sets) ..._landings(s, dy, h),
            if (!whirling)
              for (final s in _sets) ..._landingMarks(s, dy, h),
            if (whirling) ..._ring(exploreAt(_now, whirl, _whirlLength), h),
            if (whirl != null) ..._confetti(whirl + _whirlLength * 0.86, h),
            for (final title in _titles) _title(title, h),
          ],
        );
      },
    );
  }

  List<Widget> _landings(_Set s, double dy, double h) {
    if (_now < s.landings.first.at || _now >= s.growAt + _growLength) {
      return const [];
    }
    final out = <Widget>[];
    for (var i = 0; i < s.landings.length; i++) {
      final l = s.landings[i];
      if (_now < l.at) continue;
      final last = i == s.landings.length - 1;
      var rect = l.rect.shift(Offset(0, dy));
      var frame = 1.0;
      if (last && _now >= s.growAt) {
        final g = kExploreSettle.transform(
          exploreAt(_now, s.growAt, _growLength),
        );
        rect = Rect.lerp(rect, Rect.fromLTWH(0, 0, kExploreW, h), g)!;
        frame = 1 - g;
      }
      final pop = exploreLerp(
        1.07,
        1,
        _land.transform(exploreAt(_now, l.at, 130)),
      );
      out.add(
        Positioned.fromRect(
          rect: rect,
          child: Transform.scale(
            scale: pop,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: kExplorePrint,
                boxShadow: [
                  BoxShadow(
                    color: Color.fromRGBO(0, 0, 0, 0.42 * frame),
                    offset: const Offset(0, 8),
                    blurRadius: 22,
                  ),
                  BoxShadow(
                    color: Color.fromRGBO(0, 0, 0, 0.3 * frame),
                    offset: const Offset(0, 1),
                    blurRadius: 3,
                  ),
                ],
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  7 * frame,
                  7 * frame,
                  7 * frame,
                  12 * frame,
                ),
                child: ExploreCover(l.photo.large, focus: l.photo.focus),
              ),
            ),
          ),
        ),
      );
    }
    return out;
  }

  /// The marks on a photo that fills the screen on its own. They go when the
  /// first smaller photo lands.
  List<Widget> _ownMarks(_Marks m, double dy, double h) {
    if (_now < m.at || _now >= m.until) return const [];
    final page = Rect.fromLTWH(0, 0, kExploreW, h);
    final opacity = 1 - exploreAt(_now, m.until - 140, 140);
    return [
      for (final d in m.marks)
        if (!exploreDoodleOnFace(d, dy, m.photo, page))
          ExploreDoodleMark(
            doodle: d,
            age: _now - m.at - d.t * 1000,
            dy: dy,
            opacity: opacity,
          ),
    ];
  }

  /// The marks that come in with each landing photo, at its outside corners.
  /// A mark that would sit on somebody's face is left out.
  List<Widget> _landingMarks(_Set s, double dy, double h) {
    if (_now < s.landings.first.at || _now >= s.growAt + 160) return const [];
    final page = Rect.fromLTWH(0, 0, kExploreW, h);
    final lists = kExploreDoodleSets[s.layout];
    final opacity = 1 - exploreAt(_now, s.growAt, 160);
    final out = <Widget>[];
    for (var i = 0; i < s.landings.length && i < lists.length; i++) {
      final l = s.landings[i];
      if (_now < l.at) continue;
      for (final d in lists[i]) {
        if (exploreDoodleOnFace(d, dy, s.back, page)) continue;
        var covered = false;
        for (final other in s.landings) {
          final inner = Rect.fromLTRB(
            other.rect.left + 7,
            other.rect.top + 7 + dy,
            other.rect.right - 7,
            other.rect.bottom - 12 + dy,
          );
          if (exploreDoodleOnFace(d, dy, other.photo, inner)) {
            covered = true;
            break;
          }
        }
        if (covered) continue;
        out.add(
          ExploreDoodleMark(
            doodle: d,
            age: _now - l.at - d.t * 1000,
            dy: dy,
            opacity: opacity,
          ),
        );
      }
    }
    return out;
  }

  /// The ring of photos, [p] of the way through its whirl.
  List<Widget> _ring(double p, double h) {
    double ease(double u) =>
        u < 0.5 ? 4 * u * u * u : 1 - math.pow(2 - 2 * u, 3) / 2;
    const rad = math.pi / 180;
    final spin = exploreLerp(8 * _step, 1080, ease(p));
    final pull = exploreSmooth(math.sin(math.pi * exploreClamp(p * 1.08)));
    final closeScale = h / _cardH;
    final scale = exploreLerp(closeScale, 0.6, pull);
    final tilt = exploreLerp(0, -15, pull) * rad;
    const cx = kExploreW / 2;
    final cy = h / 2 + exploreLerp(0, 10, pull);
    final far = exploreClamp((1.77 - scale) / (1.77 - 0.6) * 2.2);

    final cards = <({double z, Widget w})>[];
    for (var j = 0; j < 18; j++) {
      final lon = (-j * _step + spin) * rad;
      final sl = math.sin(lon);
      final x = _radius * sl;
      final z0 = _radius * math.cos(lon);
      final y = -z0 * math.sin(tilt);
      final z = z0 * math.cos(tilt);
      final dim = 0.2 + 0.8 * exploreSmooth((z / _radius + 0.55) / 1.1);
      final front = exploreSmooth((z / _radius - 0.2) / 0.6);
      final opacity = dim * exploreLerp(front, 1, far);
      if (opacity <= 0.004) continue;
      // The photos change to the person's while they are round the back.
      final swapped = p > 0.3 && (z0 < -_radius * 0.3 || p > 0.62);
      final photo = swapped ? _ringAfter[j] : _ringBefore[j];
      final face = math.asin(sl.clamp(-1.0, 1.0));
      final m = Matrix4.identity()
        ..setEntry(3, 2, -1 / _lens)
        ..translateByDouble(x, y, z - _radius, 1)
        ..rotateY(face);
      cards.add((
        z: z,
        w: Positioned(
          left: cx - _cardW / 2,
          top: cy - _cardH / 2,
          width: _cardW,
          height: _cardH,
          child: Transform.scale(
            scale: scale,
            child: Transform(
              alignment: Alignment.center,
              transform: m,
              child: ExploreCover(
                pull < 0.15 ? photo.large : photo.small,
                focus: photo.focus,
                opacity: exploreClamp(opacity),
              ),
            ),
          ),
        ),
      ));
    }
    cards.sort((a, b) => a.z.compareTo(b.z));
    return [for (final c in cards) c.w];
  }

  List<Widget> _confetti(double at, double h) {
    if (_now < at || _now > at + 2300) return const [];
    const colours = [
      Color(0xFFFF3D8B),
      Color(0xFFFFCE2E),
      Color(0xFF23A55A),
      Color(0xFF62B5F5),
      Color(0xFFFF8A3D),
    ];
    const rise = Cubic(0.1, 0.7, 0.3, 1);
    final out = <Widget>[];
    for (var i = 0; i < 34; i++) {
      final a = -math.pi / 2 + (i / 33 - 0.5) * 2.5;
      final v = 260.0 + ((i * 53) % 190);
      final dx = math.cos(a) * v;
      final dy = math.sin(a) * v;
      final turn = ((i * 97) % 360) * math.pi / 180;
      final w = 7.0 + ((i * 31) % 7);
      final length = 1500.0 + ((i * 41) % 500);
      final u = rise.transform(exploreAt(_now, at, length));
      double x;
      double y;
      double r;
      double s;
      if (u < 0.38) {
        final k = u / 0.38;
        x = dx * k;
        y = dy * k;
        r = turn * k;
        s = exploreLerp(0.4, 1, k);
      } else {
        final k = (u - 0.38) / 0.62;
        final fall = k * k;
        x = dx * (1 + 0.27 * k);
        y = dy + 560 * fall;
        r = turn * (1 + 2 * k);
        s = 1;
      }
      final opacity = u > 0.92 ? 1 - (u - 0.92) / 0.08 : 1.0;
      final piece = i % 3;
      out.add(
        Positioned(
          left: kExploreW / 2 + x,
          top: h * 470 / kExploreH + y,
          child: Opacity(
            opacity: exploreClamp(opacity),
            child: Transform.rotate(
              angle: r,
              child: Transform.scale(
                scale: s,
                child: Container(
                  width: w,
                  height: piece != 0 ? w * 1.7 : w,
                  decoration: BoxDecoration(
                    color: colours[i % colours.length],
                    borderRadius: BorderRadius.circular(piece == 1 ? w : 2),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return out;
  }

  /// A title is written on once, at the foot of the first photo of its part.
  Widget _title(_Title title, double h) {
    if (_now < title.at || _now > title.at + title.length + 300) {
      return const SizedBox.shrink();
    }
    final write = const Cubic(
      0.4,
      0,
      0.3,
      1,
    ).transform(exploreAt(_now, title.at, 600));
    final fade =
        exploreAt(_now, title.at, 300) *
        (1 - exploreAt(_now, title.at + title.length, 300));
    return Positioned(
      left: 0,
      right: 0,
      top: h - 120 - 60,
      height: 120,
      child: Opacity(
        opacity: exploreClamp(fade),
        child: Transform.rotate(
          angle: -4 * math.pi / 180,
          child: Center(
            child: ClipRect(
              clipper: _WriteOn(write),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  title.words,
                  textAlign: TextAlign.center,
                  style: exploreHand(42, const Color(0xFFFFFFFF), line: 40)
                      .copyWith(
                        shadows: const [
                          Shadow(
                            color: Color(0x99000000),
                            offset: Offset(0, 2),
                            blurRadius: 10,
                          ),
                        ],
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WriteOn extends CustomClipper<Rect> {
  const _WriteOn(this.progress);
  final double progress;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * progress, size.height);

  @override
  bool shouldReclip(_WriteOn old) => old.progress != progress;
}
