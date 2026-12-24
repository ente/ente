import "dart:async";
import "dart:math";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/update_service.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/notification/update/change_log_page.dart";

bool _reduceMotionOf(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context) ||
    MediaQuery.reduceMotionOf(context);

double _opacityOf(double turn) =>
    ((cos(turn * pi / 2) - 0.12) * 1.5).clamp(0.0, 1.0);

class WhatsNewHeader extends StatefulWidget {
  const WhatsNewHeader({required this.child, super.key});

  final Widget child;

  @override
  State<WhatsNewHeader> createState() => _WhatsNewHeaderState();
}

class _WhatsNewHeaderState extends State<WhatsNewHeader>
    with SingleTickerProviderStateMixin {
  static const _startDelay = Duration(milliseconds: 1200);
  static const _leaveAt = 7.3;
  static const _endAt = 8.0;
  static const _confettiTime = Duration(milliseconds: 2200);
  static const _rollIn = Cubic(0.2, 0.9, 0.25, 1);
  static const _rollAway = Cubic(0.5, 0, 0.35, 1);

  late final AnimationController _controller;
  final _confetti = OverlayPortalController();
  late final AppLifecycleListener _lifecycle;
  Timer? _startTimer;
  Timer? _confettiTimer;

  @override
  void initState() {
    super.initState();
    _controller =
        AnimationController(
          vsync: this,
          upperBound: _endAt,
          duration: const Duration(seconds: 8),
          animationBehavior: AnimationBehavior.preserve,
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            updateService.hideChangeLog().ignore();
            _controller.reset();
          }
        });
    _lifecycle = AppLifecycleListener(onResume: _scheduleStart);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleStart();
  }

  @override
  void dispose() {
    _startTimer?.cancel();
    _confettiTimer?.cancel();
    _lifecycle.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _scheduleStart([VoidCallback? check]) {
    _startTimer?.cancel();
    _startTimer = Timer(_startDelay, check ?? _startIfUnseen);
  }

  Future<void> _startIfUnseen() async {
    final action = await updateService.getChangeLogAction(
      locale: Localizations.localeOf(context),
      isLocalGallery: isLocalGalleryMode,
      isSignedIn: Configuration.instance.isLoggedIn(),
    );
    if (!mounted || action == ChangeLogAction.skip) return;
    if (action == ChangeLogAction.consumeWithoutShowing) {
      updateService.hideChangeLog().ignore();
      return;
    }
    _startWhenVisible();
  }

  void _startWhenVisible() {
    if (!_isHomeActive || !_controller.isDismissed) return;
    if (_isHeaderHidden) return _scheduleStart(_startWhenVisible);
    _confetti.show();
    _confettiTimer = Timer(_confettiTime, _confetti.hide);
    unawaited(_controller.forward());
  }

  bool get _isHomeActive {
    final state = WidgetsBinding.instance.lifecycleState;
    return (state == null || state == AppLifecycleState.resumed) &&
        TickerMode.valuesOf(context).enabled;
  }

  bool get _isHeaderHidden {
    final gallery = Scrollable.maybeOf(context, axis: Axis.vertical);
    return _isDrawerOpen || (gallery?.position.pixels ?? 0) > 0;
  }

  bool get _isDrawerOpen => Scaffold.maybeOf(context)?.isDrawerOpen ?? false;

  Future<void> _open() async {
    if (!_controller.isAnimating) return;
    _controller.stop();
    _confetti.hide();
    updateService.hideChangeLog().ignore();
    await showChangeLogPage(context);
    if (!mounted) return;
    unawaited(_controller.forward(from: _leaveAt - 0.5));
  }

  static double _progress(double time, double begin, double end, Curve curve) =>
      curve.transform(((time - begin) / (end - begin)).clamp(0.0, 1.0));

  static double _childTurn(double time) => time < _leaveAt
      ? _progress(time, 0, 0.34, _rollAway)
      : _progress(time - _leaveAt, 0.2, 0.7, _rollIn) - 1;

  static double _wordTurn(double time, int index) => time < _leaveAt
      ? _progress(time, 0.1 + 0.05 * index, 0.6 + 0.05 * index, _rollIn) - 1
      : _progress(
          time - _leaveAt,
          0.035 * index,
          0.32 + 0.035 * index,
          _rollAway,
        );

  @override
  Widget build(BuildContext context) {
    return OverlayPortal.overlayChildLayoutBuilder(
      controller: _confetti,
      overlayChildBuilder: _buildConfetti,
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          child: widget.child,
          builder: (context, child) {
            final time = _controller.value;
            final title = context.strings.whatsNew;
            final showing = Iterable.generate(
              title.split(" ").length,
              (index) => _opacityOf(_wordTurn(time, index)),
            ).any((opacity) => opacity > 0);
            return Stack(
              alignment: Alignment.center,
              fit: StackFit.passthrough,
              children: [
                IgnorePointer(
                  ignoring: showing,
                  child: ExcludeSemantics(
                    excluding: showing,
                    child: _Roll(turn: _childTurn(time), child: child!),
                  ),
                ),
                if (showing) _buildTitle(context, title, time),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildTitle(BuildContext context, String title, double time) {
    final colors = context.componentColors;
    final shine = (time - 0.8) % 2 / 0.75;
    final words = Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 6,
      children: [
        for (final (index, word) in title.split(" ").indexed)
          _Roll(
            turn: _wordTurn(time, index),
            alignment: const Alignment(0, 0.7),
            child: Text(
              word,
              style: TextStyles.display3.copyWith(
                fontSize: 17,
                height: 20 / 17,
                fontWeight: FontWeight.w700,
                color: colors.textBase,
              ),
            ),
          ),
      ],
    );
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _open,
      child: Semantics(
        button: true,
        liveRegion: true,
        excludeSemantics: true,
        label: title,
        child: SizedBox(
          height: 48,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child:
                time < 0.8 ||
                    time >= _leaveAt - 0.5 ||
                    shine >= 1 ||
                    _reduceMotionOf(context)
                ? words
                : ShaderMask(
                    blendMode: BlendMode.srcATop,
                    shaderCallback: (bounds) =>
                        _shineShader(bounds, shine, colors),
                    child: words,
                  ),
          ),
        ),
      ),
    );
  }

  static Shader _shineShader(Rect bounds, double shine, ColorTokens colors) {
    final x = -33 + (bounds.width + 88) * Curves.easeInOut.transform(shine);
    final glow = colors.green.withValues(alpha: 0.4);
    return LinearGradient(
      transform: const GradientRotation(pi / 12),
      colors: [
        glow.withValues(alpha: 0),
        glow,
        Color.lerp(
          colors.green,
          colors.specialWhite,
          0.5,
        )!.withValues(alpha: 0.4),
        glow,
        glow.withValues(alpha: 0),
      ],
      stops: const [0, 1 / 3, 0.5, 2 / 3, 1],
    ).createShader(
      Rect.fromCenter(
        center: bounds.centerLeft.translate(x, 0),
        width: 72,
        height: bounds.height,
      ),
    );
  }

  Widget _buildConfetti(BuildContext context, OverlayChildLayoutInfo info) {
    final colors = context.componentColors;
    final papers = [
      (getEnteColorScheme(context).golden500, colors.caution),
      (colors.green, colors.greenDark),
      (
        Color.lerp(colors.warning, colors.specialWhite, 0.25)!,
        colors.warningDark,
      ),
      (colors.blue, colors.blueDark),
    ];
    final origin = MatrixUtils.transformPoint(
      info.childPaintTransform,
      info.childSize.center(const Offset(0, 12)),
    );
    return IgnorePointer(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, _) {
            final hidden =
                _isDrawerOpen ||
                !TickerMode.valuesOf(context).enabled ||
                _reduceMotionOf(context);
            return hidden
                ? const SizedBox.shrink()
                : CustomPaint(
                    painter: _ConfettiPainter(
                      time: _controller.value - 0.15,
                      origin: origin,
                      papers: papers,
                    ),
                  );
          },
        ),
      ),
    );
  }
}

class _Roll extends StatelessWidget {
  const _Roll({
    required this.turn,
    required this.child,
    this.alignment = Alignment.center,
  });

  static const _drumRadius = 13.0;

  final double turn;
  final Alignment alignment;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final angle = turn * pi / 2;
    final transform = Matrix4.identity();
    if (turn != 0 && !_reduceMotionOf(context)) {
      transform
        ..setEntry(3, 2, -1 / 260)
        ..translateByDouble(0, 0, -_drumRadius, 1)
        ..rotateX(angle)
        ..translateByDouble(0, 0, _drumRadius, 1);
    }
    return Opacity(
      opacity: _opacityOf(turn),
      child: Transform(
        alignment: alignment,
        transform: transform,
        child: child,
      ),
    );
  }
}

class _ConfettiPainter extends CustomPainter {
  const _ConfettiPainter({
    required this.time,
    required this.origin,
    required this.papers,
  });

  static final _star = Path()
    ..moveTo(0, -1)
    ..cubicTo(0, -0.417, 0.417, 0, 1, 0)
    ..cubicTo(0.417, 0, 0, 0.417, 0, 1)
    ..cubicTo(0, 0.417, -0.417, 0, -1, 0)
    ..cubicTo(-0.417, 0, 0, -0.417, 0, -1);

  final double time;
  final Offset origin;
  final List<(Color, Color)> papers;

  static double Function(double, double) _seededRange(int seed) {
    const mask = 0xFFFFFFFF;
    var state = seed;
    return (min, max) {
      state = (state + 0x6D2B79F5) & mask;
      var bits = ((state ^ state >> 15) * (state | 1)) & mask;
      bits ^= (bits + (bits ^ bits >> 7) * (bits | 61)) & mask;
      return min + (bits ^ bits >> 14) / (mask + 1) * (max - min);
    };
  }

  static final _pieces = () {
    final range = _seededRange(41);
    return [
      for (var i = 0; i < 34; i++)
        (
          lean: -1.32 + 2.64 * (i * 0.618 % 1),
          depth: range(0.62, 1),
          speed: range(230, 620),
          start: Offset(range(-5, 5), range(-2, 2)),
          drag: range(4.2, 5.4),
          drop: range(42, 68),
          delay: range(0, 0.04),
          life: range(1.15, 1.9),
          width: range(5.5, 8),
          height: range(3, 4.4),
          sway: range(3, 9),
          swayRate: range(2.4, 4),
          phase: range(0, 6.28),
          flipStart: range(0, 6.28),
          flipRate: range(4, 8),
          flipThrow: range(10, 24),
          turnStart: range(0, 6.28),
          turnRate: range(-1.2, 1.2),
          turnThrow: range(-10, 10),
        ),
    ];
  }();

  @override
  void paint(Canvas canvas, Size size) {
    for (final (i, piece) in _pieces.indexed) {
      final (
        :lean,
        :depth,
        :speed,
        :start,
        :drag,
        :drop,
        :delay,
        :life,
        :width,
        :height,
        :sway,
        :swayRate,
        :phase,
        :flipStart,
        :flipRate,
        :flipThrow,
        :turnStart,
        :turnRate,
        :turnThrow,
      ) = piece;
      final age = time - delay;
      if (age <= 0 || age >= life) continue;

      final fall = drop * (0.7 + 0.3 * depth);
      final carried = (1 - exp(-drag * age)) / drag;
      final settled = 1 - exp(-2.2 * age);
      final flip = cos(flipStart + flipRate * age + flipThrow * carried);
      final face = max(0.14, flip.abs());
      final scale = depth * min(1, 0.25 + age / 0.08);
      final fade = pow(((age / life - 0.68) / 0.32).clamp(0, 1), 1.4);
      final (front, back) = papers[(i * 7 + i ~/ 4) % papers.length];
      final paint = Paint()
        ..color = (flip > 0 ? front : back).withValues(alpha: 1.0 - fade);
      canvas
        ..save()
        ..translate(
          origin.dx +
              start.dx +
              sin(lean) * speed * carried +
              sway * (sin(swayRate * age + phase) - sin(phase)) * settled,
          origin.dy +
              start.dy -
              ((cos(lean) * 0.4 + 0.12) * speed + fall) * carried +
              fall * age +
              2.5 * cos(2 * swayRate * age + phase) * settled,
        )
        ..rotate(
          turnStart +
              turnRate * age +
              turnThrow * carried +
              0.35 * cos(swayRate * age + phase) * settled,
        );
      switch (i % 5) {
        case 3:
          canvas
            ..scale(
              scale * (0.45 + 0.55 * face) * width * 0.78,
              scale * width * 0.78,
            )
            ..drawPath(_star, paint);
        case 1 || 4:
          canvas
            ..scale(scale, scale * face)
            ..drawCircle(Offset.zero, height * 0.62, paint);
        default:
          canvas
            ..scale(scale, scale * face)
            ..drawRRect(
              RRect.fromRectAndRadius(
                Rect.fromCenter(
                  center: Offset.zero,
                  width: width,
                  height: height,
                ),
                const Radius.circular(0.8),
              ),
              paint,
            );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ConfettiPainter oldDelegate) =>
      time != oldDelegate.time || origin != oldDelegate.origin;
}
