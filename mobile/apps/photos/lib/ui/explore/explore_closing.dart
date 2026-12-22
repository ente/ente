import "dart:math" as math;

import "package:flutter/scheduler.dart";
import "package:flutter/widgets.dart";
import "package:photos/ui/explore/explore_common.dart";

/// The closing card, in its Rows version: four tilted rows of the person's
/// own photos roll past on a white page, two above the words and two below,
/// at two sizes and two speeds.
class ExploreClosing extends StatefulWidget {
  const ExploreClosing({
    required this.photos,
    required this.onCreateAccount,
    this.onWatchAgain,
    super.key,
  });

  final List<ExplorePhoto> photos;
  final VoidCallback onCreateAccount;

  /// Plays the memory once more.
  final VoidCallback? onWatchAgain;

  @override
  State<ExploreClosing> createState() => _ExploreClosingState();
}

class _Row {
  _Row({
    required this.top,
    required this.height,
    required this.speed,
    required this.direction,
    required this.slope,
    required this.radius,
    required this.fromBottom,
  });

  final double top;
  final double height;
  final double speed;
  final double direction;
  final double slope;
  final double radius;
  final bool fromBottom;
  final List<ExplorePhoto> photos = [];
  final List<double> widths = [];
  double loop = 0;
}

class _ExploreClosingState extends State<ExploreClosing>
    with SingleTickerProviderStateMixin {
  static const double _gap = 10;
  static const double _length = 1800;
  static const double _lead = 650;
  static const double _tilt = 7 * math.pi / 180;

  late final Ticker _ticker;
  double _now = 0;
  late final List<_Row> _rows;

  @override
  void initState() {
    super.initState();
    _rows = [
      _Row(
        top: -8,
        height: 98,
        speed: 46,
        direction: -1,
        slope: -1,
        radius: 8,
        fromBottom: false,
      ),
      _Row(
        top: 100,
        height: 172,
        speed: 104,
        direction: 1,
        slope: -1,
        radius: 12,
        fromBottom: false,
      ),
      _Row(
        top: 585,
        height: 172,
        speed: 104,
        direction: -1,
        slope: 1,
        radius: 12,
        fromBottom: true,
      ),
      _Row(
        top: 767,
        height: 98,
        speed: 46,
        direction: 1,
        slope: 1,
        radius: 8,
        fromBottom: true,
      ),
    ];
    final photos = widget.photos;
    for (var i = 0; i < photos.length; i++) {
      _rows[i % _rows.length].photos.add(photos[i]);
    }
    for (final row in _rows) {
      if (row.photos.isEmpty) row.photos.addAll(photos);
      for (final p in row.photos) {
        final w = (row.height * p.aspect)
            .clamp(row.height * 0.69, row.height * 1.45)
            .roundToDouble();
        row.widths.add(w);
        row.loop += w + _gap;
      }
    }
    _ticker = createTicker((elapsed) {
      setState(() => _now = elapsed.inMicroseconds / 1000);
    })..start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  /// How far a row has rolled. It comes in fast and settles to its own speed.
  double _travel(_Row row) {
    final s = _now / 1000;
    const settle = 0.9;
    final rush = 560 - row.speed;
    return row.speed * s + rush * settle * (1 - math.exp(-s / settle));
  }

  @override
  Widget build(BuildContext context) {
    return ExploreFrame(
      color: const Color(0xFFFFFFFF),
      builder: (context, h) {
        final dy = h - kExploreH;
        final enter = exploreAt(_now, 0, 500);
        return Stack(
          clipBehavior: Clip.hardEdge,
          children: [
            for (final row in _rows)
              if (row.loop > 0)
                Positioned(
                  left: 0,
                  top: row.top + (row.fromBottom ? dy : 0),
                  child: Opacity(
                    opacity: enter,
                    child: Transform(
                      alignment: Alignment.topLeft,
                      transform: Matrix4.rotationZ(row.slope * _tilt),
                      child: Transform.translate(
                        offset: const Offset(-_lead, 0),
                        child: SizedBox(
                          width: _length,
                          height: row.height,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: _strip(row),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            Positioned(
              left: 28,
              right: 28,
              top: 316 + dy / 2,
              child: Column(
                children: [
                  _rise(
                    1150,
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 300),
                      child: Text(
                        "Your memories\nare precious.\nProtect them.",
                        textAlign: TextAlign.center,
                        style: exploreOutfit(
                          30,
                          FontWeight.w600,
                          kExploreInk,
                          line: 35,
                          spacing: -0.6,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _rise(
                    1300,
                    Text(
                      "With Ente, only you can see your photos.\nNot even us.",
                      textAlign: TextAlign.center,
                      style: exploreInter(
                        15,
                        FontWeight.w400,
                        const Color(0x9E141820),
                        line: 21,
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  _rise(
                    1450,
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ExploreButton(
                          label: "Create account",
                          color: kExploreButtonGreen,
                          textColor: const Color(0xFFFFFFFF),
                          height: 46,
                          padding: const EdgeInsets.symmetric(horizontal: 30),
                          onTap: widget.onCreateAccount,
                        ),
                      ],
                    ),
                  ),
                  if (widget.onWatchAgain != null)
                    _rise(
                      1600,
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: widget.onWatchAgain,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 24,
                            vertical: 10,
                          ),
                          child: Text(
                            "Watch again",
                            textAlign: TextAlign.center,
                            style: exploreInter(
                              14,
                              FontWeight.w500,
                              const Color(0xB3141820),
                              line: 20,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _rise(double at, Widget child) {
    final fade = Curves.ease.transform(exploreAt(_now, at, 500));
    final move = Curves.easeOutCubic.transform(exploreAt(_now, at, 600));
    return Opacity(
      opacity: fade,
      child: Transform.translate(
        offset: Offset(0, (1 - move) * 14),
        child: child,
      ),
    );
  }

  List<Widget> _strip(_Row row) {
    if (row.photos.isEmpty || row.loop <= 0) return const [];
    var shift = (_travel(row) * row.direction) % row.loop;
    if (shift > 0) shift -= row.loop;
    final out = <Widget>[];
    var x = shift;
    var i = 0;
    while (x < _length) {
      final k = i % row.photos.length;
      final w = row.widths[k];
      if (x + w > 0) {
        final p = row.photos[k];
        out.add(
          Positioned(
            left: x + _gap / 2,
            top: 0,
            width: w,
            height: row.height,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(row.radius),
              child: ExploreCover(p.small, focus: p.focus),
            ),
          ),
        );
      }
      x += w + _gap;
      i++;
    }
    return out;
  }
}
