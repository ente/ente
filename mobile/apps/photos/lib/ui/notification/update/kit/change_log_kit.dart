import "dart:async";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/kit/change_log_art.dart";

typedef ChangeLogIcon = List<List<dynamic>>;

enum ChangeLogTone { green, blue, purple, pink }

class ChangeLogRelease {
  const ChangeLogRelease({
    required this.summary,
    required this.stories,
    required this.notes,
    this.offer,
  });

  final String summary;
  final List<ChangeLogStory> stories;
  final List<ChangeLogNote> notes;
  final ChangeLogOffer? offer;

  ChangeLogRelease? forAudience({required bool isAndroid}) {
    bool visible(ChangeLogAudience audience) =>
        audience.includes(isAndroid: isAndroid);
    final release = ChangeLogRelease(
      summary: summary,
      offer: offer,
      stories: [
        for (final story in stories)
          if (visible(story.audience)) story,
      ],
      notes: [
        for (final note in notes)
          if (visible(note.audience)) note,
      ],
    );
    return release.stories.isEmpty && release.notes.isEmpty ? null : release;
  }
}

class ChangeLogAudience {
  const ChangeLogAudience({this.isAndroidOnly = false, this.isIOSOnly = false})
    : assert(!(isAndroidOnly && isIOSOnly));

  static const everyone = ChangeLogAudience();

  final bool isAndroidOnly;
  final bool isIOSOnly;

  bool includes({required bool isAndroid}) =>
      (!isAndroidOnly || isAndroid) && (!isIOSOnly || !isAndroid);
}

class ChangeLogOffer {
  const ChangeLogOffer({
    required this.label,
    required this.icon,
    required this.onTap,
    this.badge,
  });

  final String label;
  final String? badge;
  final ChangeLogIcon icon;
  final Future<void> Function(BuildContext context) onTap;
}

class ChangeLogStory {
  const ChangeLogStory({
    required this.title,
    required this.description,
    required this.tone,
    required this.visual,
    this.onTakeALook,
    this.audience = ChangeLogAudience.everyone,
  });

  final String title;
  final String description;
  final ChangeLogTone tone;
  final Widget visual;
  final Future<void> Function(BuildContext context)? onTakeALook;
  final ChangeLogAudience audience;
}

class ChangeLogNote {
  const ChangeLogNote({
    required this.title,
    required this.description,
    required this.icon,
    this.audience = ChangeLogAudience.everyone,
  });

  final String title;
  final String description;
  final ChangeLogIcon icon;
  final ChangeLogAudience audience;
}

const changeLogExpoOut = Cubic(0.16, 1, 0.3, 1);

double changeLogSpan(
  double t,
  double from,
  double to, [
  Curve curve = Curves.linear,
]) => curve.transform(((t - from) / (to - from)).clamp(0.0, 1.0));

List<double> _easedStops(double start, double end, int steps) => [
  for (var i = 0; i <= steps; i++) start + (end - start) * i / steps,
];

List<Color> _easedColors(Color from, Color to, int steps) => [
  for (var i = 0; i <= steps; i++)
    Color.lerp(from, to, (1 - math.cos(math.pi * i / steps)) / 2)!,
];

Gradient changeLogRadialGradient({
  required Color inner,
  required Color outer,
  required Alignment center,
  required double radius,
}) {
  const steps = 8;
  return RadialGradient(
    center: center,
    radius: radius,
    colors: _easedColors(inner, outer, steps),
    stops: _easedStops(0, 1, steps),
  );
}

class ChangeLogStage extends StatelessWidget {
  const ChangeLogStage({required this.child, super.key});

  static const size = Size(390, 844);

  static const _minScale = 0.9;

  static double _stageScale(BuildContext context) {
    final view = MediaQuery.sizeOf(context);
    if (view.isEmpty) return 1;
    return math.min(view.width / size.width, view.height / size.height);
  }

  static bool usesScrollableLayout(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(14) > 14 ||
      _stageScale(context) < _minScale;

  static double scaleOf(BuildContext context) =>
      usesScrollableLayout(context) ? 1 : _stageScale(context);

  final Widget child;

  @override
  Widget build(BuildContext context) => FittedBox(
    child: SizedBox.fromSize(size: size, child: child),
  );
}

class ChangeLogTheme extends InheritedWidget {
  const ChangeLogTheme({
    required this.appTheme,
    required this.samples,
    required super.child,
    super.key,
  });

  final ThemeData appTheme;

  final Map<(int, ChangeLogSampleShape), ui.Image> samples;

  static ChangeLogTheme of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChangeLogTheme>()!;

  @override
  bool updateShouldNotify(ChangeLogTheme oldWidget) =>
      oldWidget.appTheme != appTheme || oldWidget.samples != samples;
}

enum ChangeLogSampleShape {
  square(Size(360, 360)),
  tall(Size(720, 1080)),
  wide(Size(720, 480));

  const ChangeLogSampleShape(this.size);

  final Size size;
}

class ChangeLogSample extends StatelessWidget {
  const ChangeLogSample(
    this.index, {
    this.shape = ChangeLogSampleShape.square,
    super.key,
  });

  final int index;
  final ChangeLogSampleShape shape;

  @override
  Widget build(BuildContext context) {
    return RawImage(
      image: ChangeLogTheme.of(context).samples[(index, shape)] ??=
          paintChangeLogArt(index, shape.size),
      fit: BoxFit.cover,
    );
  }
}

class ChangeLogPhotoGrid extends StatelessWidget {
  const ChangeLogPhotoGrid({super.key});

  static const _columns = 3;

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      itemCount: _columns * 6,
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: _columns,
        mainAxisSpacing: 1,
        crossAxisSpacing: 1,
      ),
      itemBuilder: (context, index) => ChangeLogSample(index),
    );
  }
}

class ChangeLogDeviceFrame extends StatelessWidget {
  const ChangeLogDeviceFrame({required this.child, super.key});

  static const screenWidth = 375.0;
  static const _width = 342.0;
  static const _bezel = 6.0;
  static const _scale = (_width - _bezel * 2) / screenWidth;
  static const _bleed = 120.0;
  static const overflow = _bleed / _scale;
  static const _screenPadding = EdgeInsets.only(top: 20, bottom: 34);

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return ExcludeSemantics(
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight + _bleed;
            final screen = Size(screenWidth, (height - _bezel) / _scale);
            return OverflowBox(
              alignment: Alignment.topCenter,
              minWidth: 0,
              minHeight: 0,
              maxWidth: double.infinity,
              maxHeight: double.infinity,
              child: Container(
                width: _width,
                height: height,
                padding: const EdgeInsets.fromLTRB(_bezel, _bezel, _bezel, 0),
                decoration: BoxDecoration(
                  color: colors.specialWhiteOverlay,
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(44),
                  ),
                ),
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(38),
                  ),
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: SizedBox.fromSize(
                      size: screen,
                      child: Theme(
                        data: ChangeLogTheme.of(context).appTheme,
                        child: MediaQuery(
                          data: MediaQuery.of(context).copyWith(
                            size: screen,
                            padding: _screenPadding,
                            viewPadding: _screenPadding,
                            viewInsets: EdgeInsets.zero,
                            textScaler: TextScaler.noScaling,
                          ),
                          child: Builder(
                            builder: (context) => Material(
                              color: context.componentColors.backgroundBase,
                              child: child,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

class ChangeLogTimeline extends StatefulWidget {
  const ChangeLogTimeline({
    required this.seconds,
    required this.builder,
    this.restAt = 0,
    super.key,
  });

  final double seconds;
  final double restAt;
  final Widget Function(BuildContext context, double t) builder;

  @override
  State<ChangeLogTimeline> createState() => _ChangeLogTimelineState();
}

class _ChangeLogTimelineState extends State<ChangeLogTimeline>
    with SingleTickerProviderStateMixin {
  late final _loop = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: (widget.seconds * 1000).round()),
  );
  bool _running = false;
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final running = !_still && TickerMode.valuesOf(context).enabled;
    if (running == _running) return;
    _running = running;
    if (running) {
      _loop.value = 0;
      unawaited(_loop.repeat());
    } else {
      _loop.stop();
    }
  }

  @override
  void dispose() {
    _loop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _loop,
      builder: (context, _) => widget.builder(
        context,
        _still ? widget.restAt : _loop.value * widget.seconds,
      ),
    );
  }
}

class ChangeLogTouchDot extends StatelessWidget {
  const ChangeLogTouchDot({required this.opacity, this.scale = 1, super.key});

  static const size = 44.0;

  final double opacity;
  final double scale;

  static ({double opacity, double scale}) tap(double t, double at) {
    if (t < at - 0.4 || t > at + 0.3) return (opacity: 0, scale: 1);
    if (t < at) {
      final press = changeLogSpan(t, at - 0.4, at, Curves.easeOutCubic);
      return (opacity: press, scale: 1.3 - 0.4 * press);
    }
    final release = changeLogSpan(t, at, at + 0.3);
    return (opacity: 1 - release, scale: 0.9 + 0.1 * release);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    if (opacity <= 0) return const SizedBox.square(dimension: size);
    return Transform.scale(
      scale: scale,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: colors.specialScrim.withValues(
            alpha: colors.specialScrim.a * opacity,
          ),
          border: Border.all(
            color: colors.specialWhite.withValues(alpha: opacity),
            width: 2.5,
          ),
        ),
      ),
    );
  }
}

class ChangeLogMenuCard extends StatelessWidget {
  const ChangeLogMenuCard({required this.items, this.touch, super.key});

  static const width = 196.0;
  static const _rowHeight = 52.0;

  final List<(ChangeLogIcon icon, String label)> items;
  final ({int index, double opacity, double scale})? touch;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final touch = this.touch;
    return Container(
      width: width,
      decoration: BoxDecoration(
        color: colors.fillLight,
        borderRadius: Radii.buttonBorder,
        border: Border.all(color: colors.strokeFaint),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1F000000),
            offset: Offset(0, 8),
            blurRadius: 24,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (index, (icon, label)) in items.indexed)
            Container(
              height: _rowHeight,
              decoration: BoxDecoration(
                border: index == items.length - 1
                    ? null
                    : Border(bottom: BorderSide(color: colors.strokeFaint)),
              ),
              child: Stack(
                clipBehavior: Clip.none,
                alignment: Alignment.center,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
                    child: Row(
                      children: [
                        SizedBox.square(
                          dimension: 24,
                          child: Center(
                            child: HugeIcon(
                              icon: icon,
                              size: IconSizes.small,
                              color: colors.textLight,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyles.mini.copyWith(
                              color: colors.textBase,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (touch != null && touch.index == index)
                    OverflowBox(
                      minWidth: 0,
                      minHeight: 0,
                      maxWidth: ChangeLogTouchDot.size,
                      maxHeight: ChangeLogTouchDot.size,
                      child: ChangeLogTouchDot(
                        opacity: touch.opacity,
                        scale: touch.scale,
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
