import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";

class ChangeLogApprovalDemo extends StatelessWidget {
  const ChangeLogApprovalDemo({super.key});

  static const _uploads = [26, 42, 37];
  static const _approved = [true, false];
  static const _openAt = 1.5;
  static const _cardsAt = 2.4;
  static const _swipeAt = [2.85, 3.85];
  static const _backAt = 5.7;
  static const _aspect = 312.9 / 503;
  static const _backScale = 273 / 312.9;

  static double _pull(double t, int index) =>
      changeLogSpan(t, _swipeAt[index], _swipeAt[index] + 0.35, Curves.easeOut);

  static double _fly(double t, int index) => changeLogSpan(
    t,
    _swipeAt[index] + 0.35,
    _swipeAt[index] + 0.6,
    Curves.easeIn,
  );

  static ({double opacity, double scale}) _hold(double t, double at) {
    if (t < at - 0.35 || t > at + 0.55) return (opacity: 0, scale: 1);
    if (t < at) {
      final press = changeLogSpan(t, at - 0.35, at, Curves.easeOutCubic);
      return (opacity: press, scale: 1.3 - 0.4 * press);
    }
    final release = changeLogSpan(t, at + 0.35, at + 0.55);
    return (opacity: 1 - release, scale: 0.9 + 0.1 * release);
  }

  @override
  Widget build(BuildContext context) {
    return ChangeLogDeviceFrame(
      child: ChangeLogTimeline(
        seconds: 6.4,
        restAt: 3.2,
        builder: (context, t) {
          final colors = context.componentColors;
          final slide =
              changeLogSpan(
                t,
                _openAt + 0.05,
                _openAt + 0.5,
                changeLogExpoOut,
              ) -
              changeLogSpan(
                t,
                _backAt + 0.05,
                _backAt + 0.45,
                Curves.easeInOutCubic,
              );
          final open = ChangeLogTouchDot.tap(t, _openAt);
          return Padding(
            padding: const EdgeInsets.only(
              bottom: ChangeLogDeviceFrame.overflow,
            ),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (slide < 1) ...[
                  const _Album(),
                  PositionedDirectional(
                    end: _Album.reviewFromEnd - ChangeLogTouchDot.size / 2,
                    top:
                        MediaQuery.paddingOf(context).top +
                        _Album.reviewFromTop -
                        ChangeLogTouchDot.size / 2,
                    child: ChangeLogTouchDot(
                      opacity: open.opacity,
                      scale: open.scale,
                    ),
                  ),
                ],
                if (slide > 0 || t > _openAt - 0.3)
                  Transform.translate(
                    offset: Offset(
                      ChangeLogDeviceFrame.screenWidth * (1 - slide),
                      0,
                    ),
                    child: ColoredBox(
                      color: colors.backgroundBase,
                      child: _review(context, t),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _review(BuildContext context, double t) {
    final cards = changeLogSpan(t, _cardsAt + 0.05, _cardsAt + 0.25);
    return Stack(
      fit: StackFit.expand,
      children: [
        if (cards < 1) _pending(context, ChangeLogTouchDot.tap(t, _cardsAt)),
        if (cards > 0 || t > _cardsAt - 0.3)
          Opacity(
            opacity: cards,
            child: ColoredBox(
              color: context.componentColors.backgroundBase,
              child: _swipe(context, t),
            ),
          ),
      ],
    );
  }

  Widget _pending(
    BuildContext context,
    ({double opacity, double scale}) touch,
  ) {
    final colors = context.componentColors;
    final strings = context.strings;
    final material = MaterialLocalizations.of(context);
    final now = DateTime.now();
    return AppBarComponent(
      title: strings.reviewUploads,
      subtitle:
          "${strings.layoutTrip} · ${strings.photosCount(count: _uploads.length)}",
      physics: const NeverScrollableScrollPhysics(),
      actions: [
        IconButtonComponent(
          variant: IconButtonComponentVariant.primary,
          shouldSurfaceExecutionStates: false,
          icon: const HugeIcon(icon: HugeIcons.strokeRoundedRefresh),
          onTap: () {},
        ),
      ],
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 8, 12),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    "${material.formatShortMonthDay(now)}, ${material.formatTimeOfDay(TimeOfDay.fromDateTime(now))}",
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyles.body.copyWith(color: colors.textLight),
                  ),
                ),
                SizedBox.square(
                  dimension: kMinInteractiveDimension,
                  child: Center(
                    child: Container(
                      width: IconSizes.small,
                      height: IconSizes.small,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: colors.textLighter),
                      ),
                      child: HugeIcon(
                        icon: HugeIcons.strokeRoundedTick02,
                        color: colors.textLighter,
                        size: 14,
                        strokeWidth: 2,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        SliverGrid.count(
          crossAxisCount: 3,
          mainAxisSpacing: 2,
          crossAxisSpacing: 2,
          children: [
            for (final (index, upload) in _uploads.indexed)
              Stack(
                fit: StackFit.expand,
                children: [
                  ChangeLogSample(upload, shape: ChangeLogSampleShape.tall),
                  if (index == 0)
                    Center(
                      child: ChangeLogTouchDot(
                        opacity: touch.opacity,
                        scale: touch.scale,
                      ),
                    ),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _swipe(BuildContext context, double t) {
    final colors = context.componentColors;
    final queued = _swipeAt.where((at) => t >= at + 0.5).length;
    return AppBarComponent(
      title: context.strings.reviewUploads,
      physics: const NeverScrollableScrollPhysics(),
      actions: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            IconButtonComponent(
              variant: IconButtonComponentVariant.primary,
              shouldSurfaceExecutionStates: false,
              icon: const HugeIcon(icon: HugeIcons.strokeRoundedView),
              onTap: () {},
            ),
            if (queued > 0)
              Positioned(
                top: -5,
                right: -5,
                child: Container(
                  constraints: const BoxConstraints(
                    minWidth: 18,
                    minHeight: 18,
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: colors.warning,
                    borderRadius: BorderRadius.circular(19),
                  ),
                  child: Text(
                    "$queued",
                    style: TextStyles.tiny.copyWith(
                      fontWeight: FontWeight.w700,
                      height: null,
                      color: colors.specialWhite,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
      slivers: [
        SliverFillRemaining(
          child: Column(
            children: [
              const SizedBox(height: Spacing.xxl),
              Expanded(child: _cards(context, t)),
              const SizedBox(height: Spacing.xl),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _action(
                    size: 60,
                    color: colors.warning,
                    icon: HugeIcons.strokeRoundedDelete01,
                    iconColor: colors.specialWhite,
                  ),
                  const SizedBox(width: 40),
                  Opacity(
                    opacity: queued > 0 ? 1 : 0.5,
                    child: _action(
                      size: 46,
                      color: colors.fillLight,
                      icon: HugeIcons.strokeRoundedUndo03,
                      iconColor: colors.textBase,
                    ),
                  ),
                  const SizedBox(width: 40),
                  _action(
                    size: 60,
                    color: colors.primary,
                    icon: HugeIcons.strokeRoundedTick02,
                    iconColor: colors.specialWhite,
                  ),
                ],
              ),
              SizedBox(height: MediaQuery.paddingOf(context).bottom + 25),
            ],
          ),
        ),
      ],
    );
  }

  Widget _action({
    required double size,
    required Color color,
    required ChangeLogIcon icon,
    required Color iconColor,
  }) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    child: HugeIcon(
      icon: icon,
      size: size > 50 ? 28 : 20,
      strokeWidth: size > 50 ? 2 : null,
      color: iconColor,
    ),
  );

  Widget _cards(BuildContext context, double t) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final colors = context.componentColors;
        final width = math.min(
          constraints.maxWidth - 62,
          (constraints.maxHeight - 26) * _aspect,
        );
        final size = Size(width, width / _aspect);
        final left = (constraints.maxWidth - width) / 2;
        final top = _swipeAt.where((at) => t >= at + 0.6).length;
        final swiping = top < _swipeAt.length;
        final fly = swiping ? _fly(t, top) : 0.0;
        final shift = swiping
            ? (_approved[top] ? 1 : -1) *
                  (0.34 * width * _pull(t, top) +
                      (constraints.maxWidth + width) * fly)
            : 0.0;
        final glow = (shift / (width * 0.21)).clamp(-1.0, 1.0) * (1 - fly);
        final touch = swiping
            ? _hold(t, _swipeAt[top])
            : (opacity: 0.0, scale: 1.0);
        return Stack(
          clipBehavior: Clip.none,
          children: [
            for (final (color, amount, side) in [
              (colors.primary, glow, 1.2),
              (colors.warning, -glow, -1.2),
            ])
              if (amount > 0)
                Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: RadialGradient(
                        center: Alignment(side, 0),
                        radius:
                            0.46 *
                            constraints.maxHeight /
                            constraints.biggest.shortestSide,
                        colors: [
                          color.withValues(alpha: 0.6 * amount),
                          color.withValues(alpha: 0.2 * amount),
                          color.withValues(alpha: 0),
                        ],
                        stops: const [0, 0.55, 1],
                      ),
                    ),
                  ),
                ),
            for (var index = 2; index >= top; index--)
              Positioned(
                left: left,
                top: 0,
                child: _card(colors, size, index, t, index == top ? shift : 0),
              ),
            Positioned(
              left: left + width / 2 + shift - ChangeLogTouchDot.size / 2,
              top: 26 + size.height * 0.56,
              child: ChangeLogTouchDot(
                opacity: touch.opacity,
                scale: touch.scale,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _card(
    ColorTokens colors,
    Size size,
    int index,
    double t,
    double shift,
  ) {
    var depth = index.toDouble();
    for (var earlier = 0; earlier < index; earlier++) {
      depth -= changeLogSpan(
        t,
        _swipeAt[earlier] + 0.5,
        _swipeAt[earlier] + 0.76,
        Curves.easeOutCubic,
      );
    }
    final back = depth.clamp(0.0, 1.0);
    final lean = depth <= 1 ? depth : 1 - 2 * (depth - 1);
    final scale = 1 - (1 - _backScale) * back;
    final tilt =
        (lean * 4.06 + (shift / size.width * 12).clamp(-12.0, 12.0)) *
        math.pi /
        180;
    return Transform(
      transform: Matrix4.identity()
        ..translateByDouble(lean * 23 + shift, 26 - 53.5 * back, 0, 1)
        ..translateByDouble(size.width / 2, size.height / 2, 0, 1)
        ..rotateZ(tilt)
        ..scaleByDouble(scale, scale, 1, 1)
        ..translateByDouble(-size.width / 2, -size.height / 2, 0, 1),
      child: Container(
        width: size.width,
        height: size.height,
        decoration: BoxDecoration(
          color: colors.fillDark,
          borderRadius: BorderRadius.circular(21),
          border: Border.all(color: colors.specialWhite, width: 4.2),
          boxShadow: const [
            BoxShadow(
              color: Color(0x40000000),
              offset: Offset(0, 6.031),
              blurRadius: 14.7,
            ),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(21 - 4.2),
          child: ChangeLogSample(
            _uploads[index],
            shape: ChangeLogSampleShape.tall,
          ),
        ),
      ),
    );
  }
}

class _Album extends StatelessWidget {
  const _Album();

  static const _coverHeight = 441.0;
  static const _action = 48.0;
  static const _actionGap = 6.0;
  static const _barTop = 7.0;
  static const reviewFromEnd = Spacing.md + _action * 3.5 + _actionGap * 3;
  static const reviewFromTop = _barTop + kToolbarHeight / 2;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final strings = context.strings;
    final top = MediaQuery.paddingOf(context).top;
    final white = colors.specialWhite;
    const scrim = Color(0x33000000);
    return Column(
      children: [
        SizedBox(
          height: top + _coverHeight,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ChangeLogSample(41, shape: ChangeLogSampleShape.tall),
              const ColoredBox(color: Color(0x3D000000)),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: 100,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        colors.backgroundBase.withValues(alpha: 0),
                        colors.backgroundBase,
                      ],
                    ),
                  ),
                ),
              ),
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                height: top + 31,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [scrim, Color(0x00000000)],
                    ),
                  ),
                ),
              ),
              Positioned(
                top: top + kToolbarHeight,
                left: Spacing.lg,
                right: Spacing.lg,
                bottom: kToolbarHeight,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    DecoratedBox(
                      decoration: const ShapeDecoration(
                        color: Color(0x52000000),
                        shape: StadiumBorder(),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: Spacing.md,
                          vertical: Spacing.sm,
                        ),
                        child: Text(
                          MaterialLocalizations.of(
                            context,
                          ).formatShortDate(DateTime.now()).toUpperCase(),
                          maxLines: 1,
                          style: TextStyles.tiny.copyWith(
                            color: white.withValues(alpha: 0.82),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    Text(
                      strings.layoutTrip,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      textAlign: TextAlign.center,
                      style: TextStyles.display1.copyWith(color: white),
                    ),
                    const SizedBox(height: 22),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: Spacing.md,
                      children: [
                        for (final icon in [
                          HugeIcons.strokeRoundedPlay,
                          HugeIcons.strokeRoundedMapsLocation02,
                        ])
                          Container(
                            width: 42,
                            height: 42,
                            alignment: Alignment.center,
                            decoration: const BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: RadialGradient(
                                colors: [Color(0x66000000), scrim],
                              ),
                            ),
                            child: HugeIcon(
                              icon: icon,
                              size: IconSizes.small,
                              color: white,
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              Positioned(
                top: top + _barTop,
                left: Spacing.md,
                right: Spacing.md,
                height: kToolbarHeight,
                child: Row(
                  spacing: _actionGap,
                  children: [
                    SizedBox.square(
                      dimension: _action,
                      child: Icon(Icons.arrow_back, color: white),
                    ),
                    const Spacer(),
                    for (final icon in [
                      HugeIcons.strokeRoundedShield01,
                      HugeIcons.strokeRoundedImageAdd01,
                      HugeIcons.strokeRoundedShare08,
                      HugeIcons.strokeRoundedMoreVertical,
                    ])
                      IconButtonComponent(
                        variant: IconButtonComponentVariant.unfilled,
                        size: _action,
                        iconSize: IconSizes.medium,
                        shouldSurfaceExecutionStates: false,
                        icon: HugeIcon(icon: icon, color: white),
                        onTap: () {},
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Spacing.md, 10, Spacing.md, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  strings.dayToday,
                  style: TextStyles.body.copyWith(color: colors.textBase),
                ),
              ),
              HugeIcon(
                icon: HugeIcons.strokeRoundedCheckmarkCircle02,
                size: IconSizes.small,
                color: colors.textLight,
              ),
            ],
          ),
        ),
        const Expanded(child: ChangeLogPhotoGrid()),
      ],
    );
  }
}
