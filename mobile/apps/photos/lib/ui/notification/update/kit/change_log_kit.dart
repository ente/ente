import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/kit/change_log_art.dart";
import "package:photos/ui/notification/update/kit/change_log_phone.dart";
import "package:photos/ui/notification/update/kit/change_log_photos.dart";

export "package:photos/ui/notification/update/kit/change_log_photos.dart"
    show ChangeLogPhoto;

typedef ChangeLogIcon = List<List<dynamic>>;

enum ChangeLogTone { green, pink, indigo }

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
    this.photos = const [],
    this.onTakeALook,
    this.audience = ChangeLogAudience.everyone,
  });

  final String title;
  final String description;
  final ChangeLogTone tone;
  final Widget visual;
  final List<ChangeLogPhoto> photos;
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

RadialGradient changeLogRadialGradient({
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
    required this.art,
    required super.child,
    super.key,
  });

  final ThemeData appTheme;

  final ChangeLogArt art;

  static ChangeLogTheme of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ChangeLogTheme>()!;

  @override
  bool updateShouldNotify(ChangeLogTheme oldWidget) =>
      oldWidget.appTheme != appTheme || oldWidget.art != art;
}

class ChangeLogSample extends StatelessWidget {
  const ChangeLogSample(this.photo, {super.key});

  final ChangeLogPhoto photo;

  @override
  Widget build(BuildContext context) {
    final art = ChangeLogTheme.of(context).art;
    return ListenableBuilder(
      listenable: art,
      builder: (context, _) {
        final image = art.image(photo);
        return SizedBox.expand(
          child: image == null
              ? DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: photo.tint,
                    ),
                  ),
                )
              : RawImage(image: image, fit: BoxFit.cover),
        );
      },
    );
  }
}

class ChangeLogPhotoGrid extends StatelessWidget {
  const ChangeLogPhotoGrid({required this.photos, super.key});

  static const _columns = 3;

  final List<ChangeLogPhoto> photos;

  @override
  Widget build(BuildContext context) {
    return GridView.count(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      crossAxisCount: _columns,
      mainAxisSpacing: 1,
      crossAxisSpacing: 1,
      children: [for (final photo in photos) ChangeLogSample(photo)],
    );
  }
}

class ChangeLogDeviceFrame extends StatelessWidget {
  const ChangeLogDeviceFrame({required this.child, super.key});

  static const screenWidth = 375.0;
  static const _width = 342.0;
  static const _scale = (_width - ChangeLogPhone.edge * 2) / screenWidth;
  static const _bleed = 120.0;
  static const overflow = _bleed / _scale;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: IgnorePointer(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight + _bleed;
            final padding = EdgeInsets.only(
              top: ChangeLogPhone.safeTop,
              bottom: 34,
            );
            final screen = Size(
              screenWidth,
              (height - ChangeLogPhone.edge) / _scale,
            );
            return OverflowBox(
              alignment: Alignment.topCenter,
              minWidth: 0,
              minHeight: 0,
              maxWidth: double.infinity,
              maxHeight: double.infinity,
              child: SizedBox(
                width: _width,
                height: height,
                child: ChangeLogPhone(
                  child: FittedBox(
                    fit: BoxFit.fill,
                    child: SizedBox.fromSize(
                      size: screen,
                      child: Theme(
                        data: ChangeLogTheme.of(context).appTheme,
                        child: MediaQuery(
                          data: MediaQuery.of(context).copyWith(
                            size: screen,
                            padding: padding,
                            viewPadding: padding,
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
    required this.child,
    this.restAt = 0,
    super.key,
  });

  final double seconds;
  final double restAt;
  final Widget child;

  @override
  State<ChangeLogTimeline> createState() => _ChangeLogTimelineState();
}

class _ChangeLogTimelineState extends State<ChangeLogTimeline>
    with SingleTickerProviderStateMixin {
  late final _loop = AnimationController(
    vsync: this,
    upperBound: widget.seconds,
    duration: Duration(milliseconds: (widget.seconds * 1000).round()),
  );
  bool _running = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final still =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.accessibleNavigationOf(context);
    final running = !still && TickerMode.valuesOf(context).enabled;
    if (still) _loop.value = widget.restAt;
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
  Widget build(BuildContext context) =>
      _ChangeLogClock(time: _loop, child: widget.child);
}

class _ChangeLogClock extends InheritedWidget {
  const _ChangeLogClock({required this.time, required super.child});

  final Animation<double> time;

  @override
  bool updateShouldNotify(_ChangeLogClock oldWidget) => oldWidget.time != time;
}

class ChangeLogTimed<T> extends StatefulWidget {
  const ChangeLogTimed({
    required this.value,
    required this.builder,
    this.child,
    super.key,
  });

  final T Function(double t) value;
  final Widget Function(BuildContext context, T value, Widget? child) builder;
  final Widget? child;

  @override
  State<ChangeLogTimed<T>> createState() => _ChangeLogTimedState<T>();
}

class _ChangeLogTimedState<T> extends State<ChangeLogTimed<T>> {
  Animation<double>? _time;
  late T _value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final time = context
        .dependOnInheritedWidgetOfExactType<_ChangeLogClock>()!
        .time;
    if (time == _time) return;
    _time?.removeListener(_onTick);
    _time = time..addListener(_onTick);
    _value = widget.value(time.value);
  }

  void _onTick() {
    final value = widget.value(_time!.value);
    if (value != _value) setState(() => _value = value);
  }

  @override
  void dispose() {
    _time?.removeListener(_onTick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _value, widget.child);
}

class ChangeLogSheetScene extends StatelessWidget {
  const ChangeLogSheetScene({
    required this.openAt,
    required this.closeAt,
    required this.sheet,
    required this.child,
    super.key,
  });

  final double openAt;
  final double closeAt;
  final Widget sheet;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scrim = context.componentColors.specialScrim;
    double shown(double t) =>
        changeLogSpan(t, openAt, openAt + 0.45, changeLogExpoOut) -
        changeLogSpan(t, closeAt, closeAt + 0.35, Curves.easeInCubic);
    return Stack(
      fit: StackFit.expand,
      children: [
        RepaintBoundary(child: child),
        ChangeLogTimed(
          value: shown,
          builder: (context, shown, _) =>
              ColoredBox(color: scrim.withValues(alpha: 0.55 * shown)),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: ChangeLogTimed(
            value: shown,
            child: RepaintBoundary(child: sheet),
            builder: (context, shown, child) => FractionalTranslation(
              translation: Offset(0, 1 - shown),
              child: child,
            ),
          ),
        ),
      ],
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
