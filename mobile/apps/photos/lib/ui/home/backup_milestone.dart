import "dart:math";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/physics.dart";
import "package:flutter/services.dart" show HapticFeedback;
import "package:intl/intl.dart" hide TextDirection;
import "package:material_ui/material_ui.dart";
import "package:photos/ui/home/whats_new_header.dart";

const _milestoneDuration = Duration(milliseconds: 4000);
const _linePadding = EdgeInsets.symmetric(horizontal: 8);
const _wordGap = 5.0;
const _backAt = 3500;
final _turnSpring = SpringSimulation(
  SpringDescription.withDampingRatio(mass: 1, stiffness: 324, ratio: 0.86),
  0,
  1,
  0,
);

class BackupMilestone extends StatefulWidget {
  const BackupMilestone({
    required this.count,
    required this.onEnd,
    required this.child,
    this.isDone = false,
    super.key,
  });

  final int count;
  final VoidCallback onEnd;
  final Widget child;
  final bool isDone;

  static bool canShow(BuildContext context) {
    if (WhatsNewHeader.isShowing(context)) return false;
    final position = Scrollable.maybeOf(context, axis: Axis.vertical)?.position;
    return position == null ||
        (position.hasPixels &&
            position.hasContentDimensions &&
            position.extentBefore == 0);
  }

  @override
  State<BackupMilestone> createState() => _BackupMilestoneState();
}

class _BackupMilestoneState extends State<BackupMilestone>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _clock = AnimationController(
    vsync: this,
    duration: _milestoneDuration,
    animationBehavior: AnimationBehavior.preserve,
  );
  final _confetti = OverlayPortalController()..show();
  final _lineKey = GlobalKey();
  late final _scaffold = Scaffold.maybeOf(context);
  late final _pieces = _confettiFor(widget.count);
  int _haptics = 0;

  double get _ms => _clock.value * _milestoneDuration.inMilliseconds;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _clock.addListener(_onTick);
    _clock.forward();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _clock.stop();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clock.dispose();
    super.dispose();
  }

  bool get _reduceMotion =>
      MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.reduceMotionOf(context);

  void _onTick() {
    if (_clock.isCompleted ||
        (widget.isDone && _ms >= 1200) ||
        _scaffold?.isDrawerOpen == true ||
        !BackupMilestone.canShow(context)) {
      widget.onEnd();
      return;
    }
    if (_haptics == 2 || _ms >= 280 || _reduceMotion) {
      return;
    }
    if (_ms >= 200) {
      _haptics = 2;
      HapticFeedback.mediumImpact().ignore();
    } else if (_haptics == 0 && _ms >= 120) {
      _haptics = 1;
      HapticFeedback.lightImpact().ignore();
    }
  }

  Rect? _lineRect() {
    final box = _lineKey.currentContext?.findRenderObject();
    return box is RenderBox && box.hasSize
        ? MatrixUtils.transformRect(
            box.getTransformTo(null),
            Offset.zero & box.size,
          )
        : null;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _buildMilestone);

  Widget _buildMilestone(BuildContext context, BoxConstraints constraints) {
    final reducedMotion = _reduceMotion;
    final count = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toLanguageTag(),
    ).format(widget.count);
    final text = context.strings.memoriesPreservedMilestone(count: count);
    final style = TextStyles.display3.copyWith(
      fontSize: 18,
      fontWeight: MediaQuery.boldTextOf(context) ? FontWeight.bold : null,
      height: 24 / 18,
      letterSpacing: -0.36,
      leadingDistribution: TextLeadingDistribution.even,
      color: context.componentColors.textBase,
    );
    final scaler = MediaQuery.textScalerOf(context);
    final gap = text.indexOf(" ");
    double width(String part) => TextPainter.computeWidth(
      text: TextSpan(text: part, style: style),
      textDirection: Directionality.of(context),
      textScaler: scaler,
      locale: Localizations.localeOf(context),
    );

    final availableWidth = constraints.maxWidth - _linePadding.horizontal;
    var caption = text;
    if (scaler.scale(style.fontSize!) > style.fontSize!) {
      final fullWidth = gap < 0
          ? width(text)
          : width(text.substring(0, gap)) +
                _wordGap +
                width(text.substring(gap + 1));
      if (fullWidth > availableWidth) caption = count;
    }
    final line = Semantics(
      button: true,
      liveRegion: true,
      excludeSemantics: true,
      label: text,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _clock,
          child: widget.child,
          builder: (context, child) {
            final ms = _ms;
            final holding = ms < _backAt;
            final elapsed = ms - (holding ? 20 : _backAt);
            final turn = reducedMotion
                ? (elapsed / 300).clamp(0.0, 1.0)
                : _turnSpring.x(max(0, elapsed) / 1000);
            return Stack(
              alignment: Alignment.center,
              children: [
                _face(holding ? turn : turn - 1, reducedMotion, child!),
                _face(
                  holding ? turn - 1 : turn,
                  reducedMotion,
                  _line(context, caption, style, ms, reducedMotion),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (reducedMotion) return line;
    return OverlayPortal(
      controller: _confetti,
      overlayChildBuilder: (_) => Positioned(
        left: 0,
        top: 0,
        right: 0,
        height: 470,
        child: IgnorePointer(
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _ConfettiPainter(_clock, _pieces, _lineRect),
            ),
          ),
        ),
      ),
      child: line,
    );
  }

  Widget _face(double turn, bool reducedMotion, Widget child) {
    final angle = turn * pi / 2;
    return Opacity(
      opacity: turn.abs() >= 1
          ? 0
          : reducedMotion
          ? 1 - min(1.0, 2 * turn.abs())
          : pow(cos(angle), 1.6).toDouble(),
      child: Transform(
        alignment: Alignment.center,
        transform: reducedMotion || turn.abs() < 0.0003
            ? Matrix4.identity()
            : (Matrix4.identity()
                ..setEntry(3, 2, 1 / 420)
                ..translateByDouble(0, 0, 22, 1)
                ..rotateX(-angle)
                ..translateByDouble(0, 0, -22, 1)),
        child: child,
      ),
    );
  }

  Widget _line(
    BuildContext context,
    String text,
    TextStyle style,
    double ms,
    bool reducedMotion,
  ) {
    final colors = context.componentColors;
    final gap = text.indexOf(" ");
    double pop(double start, double amount) {
      final s = (ms - start) / 1000;
      return reducedMotion || s <= 0
          ? 1
          : 1 + amount * exp(-6.5 * s) * sin(11.5 * s);
    }

    final light = reducedMotion ? 0.0 : ((ms - 520) / 1000).clamp(0.0, 1.0);
    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Padding(
        padding: _linePadding,
        child: ShaderMask(
          key: _lineKey,
          blendMode: BlendMode.srcATop,
          shaderCallback: (bounds) => _lightShader(bounds, light, colors.green),
          child: Directionality(
            textDirection: Bidi.detectRtlDirectionality(text)
                ? TextDirection.rtl
                : TextDirection.ltr,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Transform.scale(
                  scale: gap < 0 ? 1 : pop(105, 0.34),
                  alignment: const AlignmentDirectional(1, 0.24),
                  child: Text(
                    gap < 0 ? text : text.substring(0, gap),
                    style: style,
                  ),
                ),
                if (gap >= 0) ...[
                  const SizedBox(width: _wordGap),
                  Transform.scale(
                    scale: pop(155, 0.15),
                    alignment: const AlignmentDirectional(-1, 0.24),
                    child: Text(text.substring(gap + 1), style: style),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Shader _lightShader(Rect bounds, double progress, Color green) {
  final left = -100 + (bounds.width + 112) * (0.5 - 0.5 * cos(pi * progress));
  final clear = green.withValues(alpha: 0);
  return LinearGradient(
    colors: [clear, green, green, clear],
    stops: const [0.08, 0.26, 0.74, 0.92],
    transform: const GradientRotation(pi / 10),
  ).createShader(
    Rect.fromCenter(
      center: Offset(left + 24, bounds.height / 2),
      width: 48 * cos(pi / 10) + bounds.height * sin(pi / 10),
      height: bounds.height,
    ),
  );
}

enum _Shape { paper, star, streamer, heart, ring, triangle, dot }

const _shapeOrder = [
  _Shape.paper,
  _Shape.star,
  _Shape.streamer,
  _Shape.paper,
  _Shape.heart,
  _Shape.ring,
  _Shape.paper,
  _Shape.triangle,
  _Shape.streamer,
  _Shape.star,
  _Shape.dot,
  _Shape.heart,
  _Shape.paper,
];

const _confettiColors = [
  (Color(0xFF08C225), Color(0xFF069A1D)),
  (Color(0xFFFFC21F), Color(0xFFE89A00)),
  (Color(0xFFFF5FA8), Color(0xFFDB3582)),
  (Color(0xFF3F86FF), Color(0xFF1F5FD6)),
  (Color(0xFF6BE07F), Color(0xFF34BF4D)),
  (Color(0xFFFF8A3D), Color(0xFFE0621A)),
  (Color(0xFFA77BFF), Color(0xFF7B4BE0)),
];

final _star = Path()
  ..addPolygon([
    for (var i = 0; i < 10; i++)
      Offset.fromDirection(-pi / 2 + i * pi / 5, i.isOdd ? 3.5 : 6.6),
  ], true);
final _heart = Path()
  ..moveTo(0, 5.4)
  ..cubicTo(-3.2, 3, -5.8, 0.8, -5.8, -1.9)
  ..cubicTo(-5.8, -3.9, -4.4, -5, -2.9, -5)
  ..cubicTo(-1.6, -5, -0.6, -4.3, 0, -3.2)
  ..cubicTo(0.6, -4.3, 1.6, -5, 2.9, -5)
  ..cubicTo(4.4, -5, 5.8, -3.9, 5.8, -1.9)
  ..cubicTo(5.8, 0.8, 3.2, 3, 0, 5.4)
  ..close();
final _triangle = Path()
  ..addPolygon(const [Offset(0, -5), Offset(5.2, 4), Offset(-5.2, 4)], true);

List<_Confetto> _confettiFor(int milestone) {
  final count = milestone < 5000
      ? 84
      : milestone < 10000
      ? 92
      : milestone < 25000
      ? 100
      : 120;
  var seed = 41;
  double next() => (seed = seed * 16807 % 2147483647) / 2147483647;
  return [for (var i = 0; i < count; i++) _Confetto(i, count, next)]
    ..sort((a, b) => a.depth.compareTo(b.depth));
}

class _Confetto {
  _Confetto(int i, int count, double Function() next)
    : shape = _shapeOrder[i % _shapeOrder.length],
      colors = _confettiColors[(i * 3 + i ~/ 7) % _confettiColors.length] {
    final solid = switch (shape) {
      _Shape.star || _Shape.heart || _Shape.triangle || _Shape.ring => true,
      _ => false,
    };
    final spread = (i * 0.618034) % 1;
    final burst = (count * 0.52).round(), corners = (count * 0.34).round();
    depth = 0.62 + pow(next(), 1.5) * 0.78;
    drag = 3.6 + next() * 1.6;
    if (i < burst) {
      final angle = pi * (0.05 + 0.9 * spread);
      final speed = (330 + 1080 * pow(next(), 0.75)) * (0.75 + 0.3 * depth);
      x = 187.5 + (next() - 0.5) * 34;
      y = -14;
      vx = cos(angle) * speed * 0.74;
      vy = sin(angle) * speed;
      delay = next() * 60;
    } else if (i < burst + corners) {
      final left = i.isOdd;
      final angle = (0.06 + 0.3 * spread) * pi;
      final speed = (420 + 820 * next()) * (0.8 + 0.25 * depth);
      x = left ? -12 : 387;
      y = 4;
      vx = cos(angle) * speed * (left ? 1 : -1);
      vy = sin(angle) * speed;
      delay = (left ? 130 : 220) + next() * 70;
    } else {
      x = next() < 0.72
          ? (next() < 0.5 ? next() * 78 : 297 + next() * 78)
          : 80 + next() * 215;
      y = -14;
      vx = (next() - 0.5) * 60;
      vy = 90 + next() * 140;
      delay = 260 + next() * 620;
    }
    windX = (next() - 0.5) * 22;
    fall =
        (58 + next() * 46) *
        (0.66 + 0.42 * depth) *
        (shape == _Shape.streamer ? 0.72 : 1);
    sway = (5 + next() * 10) * (solid ? 0.7 : 1);
    swayRate = 2.6 + next() * 2.2;
    swayPhase = next() * 6.28;
    spin = next() * 6.28 * (solid ? 0.16 : 1) - (solid ? 0.5 : 0);
    spinRate = (next() - 0.5) * (solid ? 3 : 7);
    tumble = (solid ? 2.4 : 5.5) + next() * (solid ? 1.8 : 4.5);
    tumblePhase = next() * 6.28;
    life = 1750 + next() * 1150;
    length = 24 + next() * 16;
  }

  final _Shape shape;
  final (Color, Color) colors;
  late final double depth, drag, x, y, vx, vy, delay, windX, fall;
  late final double sway, swayRate, swayPhase, spin, spinRate;
  late final double tumble, tumblePhase, life, length;
}

class _ConfettiPainter extends CustomPainter {
  _ConfettiPainter(this.clock, this.pieces, this.line) : super(repaint: clock);

  final Animation<double> clock;
  final List<_Confetto> pieces;
  final Rect? Function() line;

  @override
  void paint(Canvas canvas, Size size) {
    final ms = clock.value * _milestoneDuration.inMilliseconds, t = ms - 120;
    final ending = 1 - ((ms - _backAt) / 200).clamp(0, 1);
    if (t <= 0 || pieces.isEmpty || ending <= 0) return;
    final line = this.line();
    final paint = Paint()..strokeJoin = StrokeJoin.round;
    for (final c in pieces) {
      final e = t - c.delay;
      if (e <= 0 || e >= c.life) continue;
      final s = e / 1000, slow = exp(-c.drag * s), q = (1 - slow) / c.drag;
      final air = 1 - exp(-3 * s), phase = c.swayRate * s + c.swayPhase;
      final vx = c.windX + (c.vx - c.windX) * slow;
      final vy = c.fall + (c.vy - c.fall) * slow;
      final x =
          c.x * size.width / 375 +
          c.windX * s +
          (c.vx - c.windX) * q +
          sin(phase) * c.sway * air;
      final y =
          c.y +
          c.fall * s +
          (c.vy - c.fall) * q -
          cos(2 * phase) * c.sway * 0.22 * air;
      if (y > size.height + 20 || x < -20 || x > size.width + 20) continue;
      final end = ((e / c.life - 0.78) / 0.22).clamp(0.0, 1.0);
      final fade = 1 - end * end * (3 - 2 * end);
      final behindLine = line == null
          ? 0.0
          : ((34 - (y - line.center.dy).abs()) / 14).clamp(0.0, 1.0) *
                ((line.width / 2 + 18 - (x - line.center.dx).abs()) / 16).clamp(
                  0.0,
                  1.0,
                ) *
                ((t - 120) / 200).clamp(0.0, 1.0);
      final alpha = min(1.0, fade * 1.6) * (1 - 0.86 * behindLine) * ending;
      final face = cos(c.tumble * s + c.tumblePhase);
      Color color(bool front) =>
          (front ? c.colors.$1 : c.colors.$2).withValues(alpha: alpha);

      canvas.save();
      canvas.translate(x, y);
      final stretch =
          1 + 0.75 * ((sqrt(vx * vx + vy * vy) - 260) / 800).clamp(0.0, 1.0);
      if (stretch > 1.01) {
        final heading = atan2(vy, vx);
        canvas
          ..rotate(heading)
          ..scale(stretch, 1 / sqrt(stretch))
          ..rotate(-heading);
      }
      canvas.rotate(
        c.spin +
            c.spinRate * (1 - slow) * 0.5 +
            c.spinRate * 0.18 * s +
            cos(phase) * 0.42 * air,
      );
      canvas.scale(c.depth * min(1.0, 0.35 + s * 9) * fade);
      paint
        ..style = PaintingStyle.fill
        ..color = color(face >= 0);
      switch (c.shape) {
        case _Shape.paper:
          final card = RRect.fromLTRBR(
            -4,
            -6.2,
            4,
            6.2,
            const Radius.circular(1.6),
          );
          canvas
            ..skew(0, 0.2 * face)
            ..scale(1, max(0.1, face.abs()));
          canvas.drawRRect(card, paint);
          final glint = ((face - 0.8) / 0.2).clamp(0.0, 1.0);
          if (glint > 0) {
            paint.color = Colors.white.withValues(alpha: 0.38 * glint * alpha);
            canvas.drawRRect(card, paint);
          }
        case _Shape.dot:
          canvas.scale(1, max(0.25, face.abs()));
          canvas.drawCircle(Offset.zero, 3.8, paint);
        case _Shape.streamer:
          paint
            ..style = PaintingStyle.stroke
            ..strokeCap = alpha < 0.98 ? StrokeCap.butt : StrokeCap.round;
          final twist = c.tumble * s * 0.75 + c.tumblePhase;
          var previous = Offset.zero;
          for (var i = 0; i <= 20; i++) {
            final v = i / 20;
            final point = Offset(
              (v - 0.5) * c.length,
              sin(v * 9.5 + twist) * (3.4 + 1.4 * sin(v * 3.1)),
            );
            if (i > 0) {
              final side = cos(v * 9.5 + twist);
              paint
                ..color = color(side >= 0)
                ..strokeWidth =
                    (1.1 + 2.5 * side.abs()) *
                    pow(sin(pi * (v * 0.9 + 0.05)), 0.45);
              canvas.drawLine(previous, point, paint);
            }
            previous = point;
          }
        case _Shape.ring:
          canvas.scale(max(0.58, face.abs()), 1);
          paint
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.9;
          canvas.drawCircle(Offset.zero, 4.2, paint);
        case _Shape.star || _Shape.heart || _Shape.triangle:
          final path = switch (c.shape) {
            _Shape.star => _star,
            _Shape.heart => _heart,
            _ => _triangle,
          };
          canvas.scale(max(0.58, face.abs()), 1);
          canvas.drawPath(path, paint);
          paint
            ..style = PaintingStyle.stroke
            ..strokeCap = StrokeCap.round
            ..strokeWidth = c.shape == _Shape.heart ? 0.8 : 1.8;
          canvas.drawPath(path, paint);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter oldDelegate) =>
      oldDelegate.pieces != pieces || oldDelegate.clock != clock;
}
