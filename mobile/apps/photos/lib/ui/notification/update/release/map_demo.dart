import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";

class ChangeLogMapDemo extends StatelessWidget {
  const ChangeLogMapDemo({super.key});

  static const _focusAt = 2.6;
  static const _barHeight = 104.0;
  static const _places = [
    (lon: 13.4, lat: 52.52, sample: 8, count: 10),
    (lon: -6.26, lat: 53.35, sample: 7, count: 10),
    (lon: 12.5, lat: 41.9, sample: 9, count: 10),
    (lon: 2.17, lat: 41.39, sample: 6, count: 30),
    (lon: -9.14, lat: 38.72, sample: 2, count: 10),
  ];
  static final _pins = [
    for (final place in _places)
      (
        position: _MapPainter.place(
          const Size(ChangeLogDeviceFrame.screenWidth, 0),
          place.lon,
          place.lat,
        ),
        sample: place.sample,
        count: place.count,
      ),
  ];
  static const _focused = 3;

  @override
  Widget build(BuildContext context) {
    return ChangeLogDeviceFrame(
      child: ChangeLogTimeline(
        seconds: 7,
        restAt: 4,
        builder: (context, t) {
          final colors = context.componentColors;
          final strings = context.strings;
          final focus =
              changeLogSpan(t, _focusAt, _focusAt + 0.5, changeLogExpoOut) -
              changeLogSpan(t, 5.8, 6.2, Curves.easeInOut);
          final touch = ChangeLogTouchDot.tap(t, _focusAt);
          final reset = 1 - changeLogSpan(t, 6.5, 7);
          final focusedPin = _pins[_focused];
          final top = MediaQuery.paddingOf(context).top;
          return ColoredBox(
            color: colors.backgroundBase,
            child: Padding(
              padding: const EdgeInsets.only(
                bottom: ChangeLogDeviceFrame.overflow,
              ),
              child: Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  const Positioned.fill(
                    child: RepaintBoundary(
                      child: CustomPaint(
                        painter: _MapPainter(label: TextStyles.mini),
                      ),
                    ),
                  ),
                  for (final (index, pin) in _pins.indexed)
                    if (index != _focused)
                      Positioned(
                        left: pin.position.dx - _Pin.side / 2,
                        bottom: -pin.position.dy,
                        child: Transform.scale(
                          alignment: Alignment.bottomCenter,
                          scale:
                              reset *
                              changeLogSpan(
                                t,
                                0.3 + index * 0.14,
                                0.8 + index * 0.14,
                                Curves.easeOutBack,
                              ),
                          child: _Pin(sample: pin.sample, count: pin.count),
                        ),
                      ),
                  Positioned(
                    left: focusedPin.position.dx - (_Pin.side + 64 * focus) / 2,
                    bottom: -focusedPin.position.dy,
                    child: Transform.scale(
                      alignment: Alignment.bottomCenter,
                      scale:
                          reset *
                          changeLogSpan(t, 0.72, 1.22, Curves.easeOutBack),
                      child: _Pin(
                        sample: focusedPin.sample,
                        count: focusedPin.count,
                        focus: focus.clamp(0.0, 1.0),
                      ),
                    ),
                  ),
                  Positioned(
                    left: focusedPin.position.dx - ChangeLogTouchDot.size / 2,
                    bottom: -focusedPin.position.dy + 8,
                    child: ChangeLogTouchDot(
                      opacity: touch.opacity,
                      scale: touch.scale,
                    ),
                  ),
                  Positioned(
                    left: Spacing.lg,
                    top: top + Spacing.sm,
                    child: const _MapButton(Icons.arrow_back),
                  ),
                  Positioned(
                    right: Spacing.lg,
                    top: top + Spacing.sm,
                    child: const _MapButton(Icons.navigation_outlined),
                  ),
                  const Positioned(
                    right: Spacing.md,
                    bottom: _barHeight + 150,
                    child: _ZoomRail(),
                  ),
                  Positioned(
                    left: Spacing.lg,
                    bottom: _barHeight + 28,
                    child: HugeIcon(
                      icon: HugeIcons.strokeRoundedInformationCircle,
                      size: 20,
                      color: colors.textLight,
                    ),
                  ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: _barHeight - 1,
                    height: 72,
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
                    left: 0,
                    right: 0,
                    bottom: 0,
                    height: _barHeight,
                    child: ColoredBox(
                      color: colors.backgroundBase,
                      child: Column(
                        children: [
                          Container(
                            width: 36,
                            height: 5,
                            decoration: BoxDecoration(
                              color: colors.textLighter,
                              borderRadius: BorderRadius.circular(3),
                            ),
                          ),
                          const SizedBox(height: Spacing.sm),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Spacing.lg,
                            ),
                            child: SizedBox(
                              height: 56,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: Spacing.xs,
                                      ),
                                      child: Column(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Text(
                                                strings.yourMap,
                                                style: TextStyles.h2.copyWith(
                                                  color: colors.textBase,
                                                ),
                                              ),
                                              const SizedBox(width: Spacing.xs),
                                              HugeIcon(
                                                icon: HugeIcons
                                                    .strokeRoundedArrowDown01,
                                                size: IconSizes.small,
                                                color: colors.textBase,
                                              ),
                                            ],
                                          ),
                                          Text(
                                            strings.countriesCount(count: 17),
                                            style: TextStyles.mini.copyWith(
                                              color: colors.textLight,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                  Container(
                                    height: 56,
                                    padding: const EdgeInsetsDirectional.only(
                                      start: 10,
                                      end: Spacing.lg,
                                    ),
                                    decoration: BoxDecoration(
                                      color: colors.fillLight,
                                      borderRadius: BorderRadius.circular(
                                        Radii.lg,
                                      ),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SizedBox(
                                          width: 36 + 14.0 * 2,
                                          height: 36,
                                          child: Stack(
                                            children: [
                                              for (var i = 2; i >= 0; i--)
                                                Positioned(
                                                  left: 14.0 * i,
                                                  child: Container(
                                                    width: 36,
                                                    height: 36,
                                                    padding:
                                                        const EdgeInsets.all(2),
                                                    decoration: BoxDecoration(
                                                      color: colors.fillLight,
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            10,
                                                          ),
                                                    ),
                                                    child: ClipRRect(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                            8,
                                                          ),
                                                      child: ChangeLogSample(i),
                                                    ),
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(width: 10),
                                        Column(
                                          mainAxisAlignment:
                                              MainAxisAlignment.center,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              focus > 0.5 ? "30" : "70",
                                              style: TextStyles.bodyBold
                                                  .copyWith(
                                                    color: colors.textBase,
                                                  ),
                                            ),
                                            Text(
                                              strings.photos.toLowerCase(),
                                              style: TextStyles.mini.copyWith(
                                                color: colors.textLight,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

class _Pin extends StatelessWidget {
  const _Pin({required this.sample, required this.count, this.focus = 0});

  static const side = 46.0;
  static const _stem = 10.0;

  final int sample;
  final int count;
  final double focus;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final frame = colors.specialWhite;
    final width = side + 64 * focus;
    final height = side + 96 * focus;
    return SizedBox(
      width: width,
      height: height + _stem,
      child: Stack(
        alignment: Alignment.topCenter,
        clipBehavior: Clip.none,
        children: [
          Positioned(
            bottom: 0,
            child: ColoredBox(
              color: frame,
              child: const SizedBox(width: 2, height: _stem),
            ),
          ),
          Container(
            width: width,
            height: height,
            padding: EdgeInsets.all(2 + focus),
            decoration: BoxDecoration(
              color: frame,
              borderRadius: BorderRadius.circular(11 + 5 * focus),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x33000000),
                  offset: Offset(0, 2),
                  blurRadius: 6,
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(9 + 4 * focus),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ChangeLogSample(sample),
                  Align(
                    alignment: Alignment.topRight,
                    child: Container(
                      margin: EdgeInsets.all(3 + 3 * focus),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xD1212422),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        "$count",
                        style: TextStyles.tiny.copyWith(
                          fontWeight: FontWeight.w700,
                          height: 1.2,
                          color: colors.specialWhite,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Positioned(
            bottom: -3.5,
            child: Container(
              width: 7 + 2 * focus,
              height: 7 + 2 * focus,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Color.lerp(frame, colors.greenDark, focus),
                border: Border.all(color: frame, width: 1.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _MapButton extends StatelessWidget {
  const _MapButton(this.icon);

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: colors.fillLight,
        borderRadius: BorderRadius.circular(Radii.md),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1F000000),
            offset: Offset(0, 2),
            blurRadius: 8,
          ),
        ],
      ),
      child: Icon(icon, size: 22, color: colors.textBase),
    );
  }
}

class _ZoomRail extends StatelessWidget {
  const _ZoomRail();

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Container(
      width: 34,
      padding: const EdgeInsets.symmetric(vertical: Spacing.sm),
      decoration: BoxDecoration(
        color: colors.fillLight,
        borderRadius: BorderRadius.circular(Radii.md),
        boxShadow: const [
          BoxShadow(
            color: Color(0x1F000000),
            offset: Offset(0, 2),
            blurRadius: 8,
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          HugeIcon(
            icon: HugeIcons.strokeRoundedPlusSign,
            size: 16,
            color: colors.textBase,
          ),
          const SizedBox(height: Spacing.sm),
          for (var index = 0; index < 9; index++)
            Container(
              width: 12,
              height: index == 6 ? 3 : 1.5,
              margin: const EdgeInsets.symmetric(vertical: 2.5),
              color: index == 6 ? colors.textBase : colors.textLight,
            ),
          const SizedBox(height: Spacing.sm),
          HugeIcon(
            icon: HugeIcons.strokeRoundedMinusSign,
            size: 16,
            color: colors.textBase,
          ),
        ],
      ),
    );
  }
}

class _MapPainter extends CustomPainter {
  const _MapPainter({required this.label});

  final TextStyle label;

  static const _west = -14.0;
  static const _degrees = 36.0;
  static const _south = 0.4526;

  static const _land = <List<double>>[
    [
      -9.0,
      37.0,
      -8.8,
      38.0,
      -9.5,
      38.8,
      -9.3,
      39.4,
      -8.9,
      40.2,
      -8.7,
      41.2,
      -8.9,
      42.1,
      -9.3,
      43.0,
      -8.3,
      43.6,
      -7.0,
      43.7,
      -5.8,
      43.6,
      -4.5,
      43.4,
      -3.0,
      43.4,
      -1.8,
      43.4,
      -1.4,
      44.6,
      -1.2,
      45.7,
      -1.5,
      46.3,
      -2.2,
      47.1,
      -2.8,
      47.5,
      -4.3,
      47.8,
      -4.8,
      48.4,
      -3.5,
      48.8,
      -2.0,
      48.6,
      -1.6,
      49.6,
      -1.2,
      49.4,
      0.1,
      49.5,
      1.4,
      50.1,
      1.6,
      50.9,
      2.5,
      51.1,
      3.6,
      51.4,
      4.0,
      52.0,
      4.7,
      52.9,
      5.4,
      53.3,
      7.0,
      53.5,
      8.2,
      53.6,
      8.9,
      54.4,
      8.6,
      55.0,
      8.1,
      55.6,
      8.1,
      56.6,
      8.6,
      57.1,
      9.9,
      57.6,
      10.6,
      57.7,
      10.3,
      56.6,
      10.9,
      56.3,
      10.2,
      55.8,
      9.6,
      55.2,
      10.0,
      54.6,
      10.9,
      54.3,
      11.0,
      54.0,
      12.1,
      54.2,
      13.4,
      54.7,
      14.2,
      53.9,
      16.2,
      54.3,
      18.0,
      54.8,
      18.7,
      54.4,
      19.9,
      54.5,
      21.0,
      55.3,
      21.1,
      56.1,
      21.0,
      57.0,
      21.6,
      57.6,
      26.0,
      57.5,
      26.0,
      36.5,
      23.0,
      36.4,
      21.7,
      36.8,
      21.0,
      38.3,
      19.9,
      39.7,
      19.4,
      41.3,
      19.0,
      42.2,
      17.5,
      43.0,
      16.0,
      43.6,
      15.2,
      44.3,
      14.5,
      45.2,
      13.9,
      44.8,
      13.6,
      45.6,
      12.4,
      45.4,
      12.3,
      44.3,
      13.5,
      43.6,
      14.2,
      42.4,
      16.1,
      41.9,
      16.0,
      41.4,
      17.0,
      41.0,
      18.5,
      40.0,
      18.3,
      39.8,
      17.0,
      40.5,
      16.6,
      39.6,
      17.1,
      39.0,
      16.5,
      38.4,
      15.7,
      37.9,
      15.7,
      38.3,
      16.0,
      39.3,
      15.3,
      40.0,
      14.4,
      40.6,
      14.1,
      40.8,
      13.0,
      41.3,
      12.2,
      41.7,
      11.1,
      42.4,
      10.5,
      42.9,
      10.3,
      43.5,
      9.8,
      44.1,
      8.9,
      44.4,
      8.2,
      44.0,
      7.5,
      43.8,
      6.6,
      43.2,
      5.4,
      43.3,
      4.6,
      43.4,
      3.9,
      43.5,
      3.1,
      43.1,
      3.2,
      42.4,
      2.2,
      41.4,
      0.9,
      41.0,
      0.0,
      39.9,
      -0.3,
      39.4,
      0.2,
      38.8,
      -0.5,
      38.3,
      -0.7,
      37.6,
      -1.9,
      36.9,
      -2.3,
      36.7,
      -3.5,
      36.7,
      -4.4,
      36.7,
      -5.3,
      36.1,
      -5.6,
      36.0,
      -6.3,
      36.5,
      -6.4,
      37.0,
      -7.0,
      37.2,
      -7.9,
      37.0,
    ],
    [
      -5.7,
      50.1,
      -4.9,
      50.55,
      -4.5,
      51.0,
      -3.0,
      51.2,
      -2.7,
      51.5,
      -3.2,
      51.4,
      -4.0,
      51.6,
      -5.3,
      51.9,
      -4.7,
      52.1,
      -4.1,
      52.5,
      -4.1,
      52.9,
      -4.7,
      52.8,
      -4.6,
      53.3,
      -3.8,
      53.3,
      -3.0,
      53.4,
      -2.9,
      54.1,
      -3.6,
      54.5,
      -3.1,
      54.9,
      -4.0,
      54.8,
      -4.9,
      54.7,
      -5.1,
      55.0,
      -4.7,
      55.5,
      -4.9,
      55.9,
      -5.7,
      55.4,
      -5.5,
      56.3,
      -6.2,
      56.7,
      -5.7,
      57.3,
      -5.8,
      57.9,
      -5.0,
      58.6,
      -3.4,
      58.6,
      -3.0,
      58.6,
      -4.0,
      57.9,
      -4.2,
      57.5,
      -2.0,
      57.7,
      -1.8,
      57.4,
      -2.1,
      57.1,
      -2.5,
      56.6,
      -2.8,
      56.3,
      -3.3,
      56.0,
      -2.0,
      55.8,
      -1.6,
      55.0,
      -0.8,
      54.5,
      -0.1,
      54.1,
      0.1,
      53.6,
      0.3,
      53.1,
      0.2,
      52.9,
      1.3,
      52.9,
      1.7,
      52.6,
      1.3,
      51.9,
      0.9,
      51.5,
      1.4,
      51.4,
      1.4,
      51.1,
      0.9,
      50.9,
      0.3,
      50.75,
      -0.8,
      50.75,
      -2.0,
      50.6,
      -2.5,
      50.55,
      -3.0,
      50.7,
      -3.6,
      50.2,
      -4.2,
      50.35,
      -5.2,
      49.96,
    ],
    [
      -9.8,
      51.45,
      -10.4,
      52.1,
      -9.8,
      52.6,
      -9.4,
      53.0,
      -9.0,
      53.2,
      -10.2,
      53.4,
      -10.0,
      54.0,
      -9.9,
      54.3,
      -8.5,
      54.3,
      -8.3,
      54.6,
      -8.8,
      54.7,
      -8.3,
      55.2,
      -7.4,
      55.4,
      -6.5,
      55.2,
      -6.1,
      55.2,
      -5.8,
      54.85,
      -5.5,
      54.4,
      -6.2,
      54.0,
      -6.1,
      53.3,
      -6.0,
      52.9,
      -6.4,
      52.2,
      -7.0,
      52.1,
      -8.0,
      51.8,
      -8.5,
      51.6,
    ],
    [
      11.2,
      59.0,
      11.3,
      58.3,
      11.9,
      57.7,
      12.3,
      56.9,
      12.7,
      56.1,
      13.0,
      55.6,
      13.2,
      55.35,
      13.8,
      55.4,
      14.3,
      55.6,
      14.7,
      56.2,
      15.6,
      56.2,
      16.4,
      56.7,
      16.7,
      57.8,
      17.2,
      58.7,
      18.5,
      59.3,
      26.0,
      60.0,
      26.0,
      70.0,
      14.0,
      67.0,
      10.0,
      64.0,
      7.5,
      63.0,
      6.0,
      62.5,
      5.1,
      62.0,
      5.0,
      61.0,
      5.0,
      60.4,
      5.3,
      59.6,
      5.6,
      59.0,
      6.0,
      58.4,
      7.0,
      58.0,
      8.0,
      58.1,
      9.0,
      58.5,
      9.8,
      59.0,
      10.5,
      59.4,
      10.6,
      59.9,
      10.9,
      59.2,
    ],
    [
      -16.0,
      27.9,
      -11.5,
      28.5,
      -9.7,
      30.4,
      -9.8,
      31.5,
      -9.3,
      32.5,
      -8.5,
      33.3,
      -7.6,
      33.6,
      -6.8,
      34.0,
      -6.3,
      35.0,
      -5.9,
      35.8,
      -5.3,
      35.9,
      -4.4,
      35.2,
      -3.0,
      35.3,
      -2.0,
      35.1,
      -0.6,
      35.7,
      0.9,
      36.4,
      3.0,
      36.8,
      5.1,
      36.8,
      7.8,
      36.9,
      9.9,
      37.3,
      11.0,
      37.0,
      10.6,
      36.4,
      10.6,
      35.8,
      11.1,
      35.2,
      10.8,
      34.7,
      10.1,
      33.9,
      11.1,
      33.2,
      13.2,
      32.9,
      15.2,
      32.4,
      15.7,
      31.4,
      17.5,
      30.9,
      26.0,
      31.0,
      26.0,
      20.0,
      -16.0,
      20.0,
    ],
    [
      11.1,
      55.7,
      11.7,
      55.95,
      12.3,
      56.1,
      12.6,
      55.7,
      12.3,
      55.25,
      12.0,
      54.95,
      11.3,
      55.2,
    ],
    [9.8, 55.5, 10.3, 55.6, 10.8, 55.3, 10.6, 55.05, 10.0, 55.1],
    [
      9.4,
      43.0,
      9.55,
      42.2,
      9.4,
      41.7,
      9.2,
      41.4,
      8.8,
      41.6,
      8.6,
      42.3,
      8.7,
      42.6,
      9.3,
      42.8,
    ],
    [
      9.2,
      41.25,
      9.8,
      40.5,
      9.6,
      39.2,
      9.0,
      39.0,
      8.4,
      39.0,
      8.4,
      40.3,
      8.2,
      40.9,
      8.8,
      41.2,
    ],
    [
      15.65,
      38.25,
      15.1,
      37.5,
      15.3,
      37.0,
      15.1,
      36.65,
      14.3,
      37.0,
      13.0,
      37.5,
      12.45,
      37.8,
      12.7,
      38.1,
      13.4,
      38.2,
      14.3,
      38.0,
    ],
    [2.4, 39.6, 3.1, 39.95, 3.45, 39.7, 3.1, 39.3, 2.6, 39.4],
    [1.3, 38.9, 1.6, 39.1, 1.6, 38.85],
    [-6.2, 58.5, -7.0, 58.2, -7.1, 57.7, -6.4, 57.9],
  ];

  static const _borders = <List<double>>[
    [
      -8.9,
      41.9,
      -8.2,
      42.1,
      -6.6,
      41.9,
      -6.2,
      41.6,
      -6.9,
      41.0,
      -7.0,
      39.7,
      -7.5,
      39.6,
      -7.0,
      39.0,
      -7.3,
      38.4,
      -7.0,
      38.2,
      -7.5,
      37.5,
      -7.4,
      37.2,
    ],
    [-1.8, 43.4, -1.4, 43.0, -0.7, 42.9, 0.7, 42.8, 1.7, 42.5, 3.2, 42.4],
    [
      2.5,
      51.1,
      3.2,
      50.7,
      4.2,
      50.3,
      4.8,
      50.0,
      5.8,
      49.5,
      6.4,
      49.5,
      7.5,
      49.1,
      8.2,
      49.0,
      7.6,
      47.6,
      7.0,
      47.3,
      6.1,
      46.3,
      6.8,
      46.4,
      6.9,
      45.9,
      7.0,
      45.2,
      6.9,
      44.4,
      7.5,
      43.8,
    ],
    [
      6.9,
      45.9,
      8.0,
      46.0,
      8.9,
      45.9,
      9.3,
      46.4,
      10.4,
      46.6,
      12.2,
      47.0,
      13.7,
      46.5,
    ],
    [7.6, 47.6, 8.6, 47.7, 9.6, 47.5, 10.4, 46.9, 10.4, 46.6],
    [
      9.6,
      47.5,
      10.5,
      47.5,
      12.0,
      47.6,
      13.0,
      47.5,
      12.8,
      48.2,
      13.8,
      48.7,
      12.3,
      50.3,
      14.7,
      51.0,
      14.6,
      52.6,
      14.2,
      53.9,
    ],
    [7.0, 53.4, 7.2, 52.4, 6.0, 51.8, 6.0, 50.8, 6.2, 50.1, 6.4, 49.5],
    [3.4, 51.4, 4.5, 51.4, 5.9, 51.0, 6.0, 50.8],
    [8.6, 54.9, 9.8, 54.8],
    [11.2, 59.0, 11.8, 59.8, 12.5, 61.0, 12.2, 62.5],
    [-7.4, 55.1, -8.1, 54.5, -7.3, 54.1, -6.3, 54.1],
    [-2.0, 35.1, -1.5, 33.0, -1.2, 32.1],
    [8.6, 36.9, 8.3, 35.0, 7.6, 33.5],
    [13.7, 46.5, 13.6, 45.6],
    [13.7, 46.5, 16.1, 46.7, 17.0, 48.0, 16.9, 48.7, 13.8, 48.7],
  ];

  static const _greens = [
    (-4.5, 57.0, 2.2, 1.3),
    (-3.7, 52.4, 0.9, 1.1),
    (-8.0, 53.2, 1.9, 1.6),
    (0.3, 42.7, 2.8, 0.6),
    (-5.5, 43.0, 3.6, 0.6),
    (-8.0, 41.3, 0.9, 1.4),
    (3.0, 45.0, 1.6, 1.4),
    (-0.7, 44.3, 0.8, 0.9),
    (9.5, 46.6, 4.6, 1.1),
    (10.3, 48.7, 3.0, 1.2),
    (10.0, 51.0, 2.6, 1.3),
    (14.5, 49.6, 2.0, 0.9),
    (8.0, 60.5, 3.0, 2.6),
    (14.0, 58.5, 2.4, 2.6),
    (13.0, 42.8, 1.1, 2.2),
    (17.5, 44.5, 2.2, 1.8),
    (-4.0, 33.5, 4.0, 1.2),
  ];

  static const _countries = [
    ("Éire", -8.0, 53.2),
    ("France", 2.3, 46.35),
    ("España", -3.9, 39.6),
    ("Deutschland", 11.3, 50.9),
    ("Norge", 8.6, 60.6),
    ("Danmark", 9.6, 56.2),
    ("Sverige", 14.6, 58.3),
  ];

  static const _cities = [
    ("Manchester", -2.24, 53.48),
    ("Edinburgh", -3.19, 55.95),
    ("Dublin", -6.26, 53.35),
    ("Cork", -8.47, 51.9),
    ("Paris", 2.35, 48.86),
    ("Nantes", -1.55, 47.22),
    ("Lyon", 4.84, 45.76),
    ("Madrid", -3.7, 40.42),
    ("Barcelona", 2.17, 41.39),
    ("Sevilla", -5.98, 37.39),
    ("Lisboa", -9.14, 38.72),
    ("Roma", 12.5, 41.9),
    ("Napoli", 14.27, 40.85),
    ("München", 11.58, 48.14),
    ("Berlin", 13.4, 52.52),
    ("Oslo", 10.75, 59.91),
    ("Praha", 14.42, 50.08),
  ];

  static Offset place(Size size, double lon, double lat) {
    final scale = size.width / (_degrees * math.pi / 180);
    final mercator = math.log(math.tan(math.pi / 4 + lat * math.pi / 360));
    return Offset(
      (lon - _west) * math.pi / 180 * scale,
      size.height - (mercator - _south) * scale,
    );
  }

  Path _trace(Size size, List<double> points, {required bool closed}) {
    final spots = [
      for (var index = 0; index < points.length; index += 2)
        place(size, points[index], points[index + 1]),
    ];
    final path = Path();
    final count = spots.length;
    if (closed) {
      final start = (spots.last + spots.first) / 2;
      path.moveTo(start.dx, start.dy);
      for (var index = 0; index < count; index++) {
        final middle = (spots[index] + spots[(index + 1) % count]) / 2;
        path.quadraticBezierTo(
          spots[index].dx,
          spots[index].dy,
          middle.dx,
          middle.dy,
        );
      }
      return path..close();
    }
    path.moveTo(spots.first.dx, spots.first.dy);
    for (var index = 1; index < count - 1; index++) {
      final middle = (spots[index] + spots[index + 1]) / 2;
      path.quadraticBezierTo(
        spots[index].dx,
        spots[index].dy,
        middle.dx,
        middle.dy,
      );
    }
    return path..lineTo(spots.last.dx, spots.last.dy);
  }

  void _write(
    Canvas canvas,
    String text,
    Offset at,
    TextStyle style, {
    required bool centered,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    painter.paint(
      canvas,
      at - Offset(centered ? painter.width / 2 : 0, painter.height / 2),
    );
    painter.dispose();
  }

  @override
  void paint(Canvas canvas, Size size) {
    const sea = Color(0xFFAAD3DF);
    const ground = Color(0xFFF2EFE9);
    const green = Color(0xFFCDE5BD);
    const shore = Color(0xFF8FBFD0);
    const line = Color(0xFFC9B0CC);
    const country = Color(0xFF8A7696);
    const city = Color(0xFF4F4F4F);
    final degree = size.width / _degrees;
    canvas.drawRect(Offset.zero & size, Paint()..color = sea);
    final land = Path();
    for (final shape in _land) {
      land.addPath(_trace(size, shape, closed: true), Offset.zero);
    }
    canvas.drawPath(land, Paint()..color = ground);
    canvas.save();
    canvas.clipPath(land);
    final patch = Paint()
      ..shader = RadialGradient(
        colors: [green.withValues(alpha: 0.8), green.withValues(alpha: 0)],
        stops: const [0.4, 1],
      ).createShader(Rect.fromCircle(center: Offset.zero, radius: 1));
    for (final (lon, lat, wide, tall) in _greens) {
      final center = place(size, lon, lat);
      canvas
        ..save()
        ..translate(center.dx, center.dy)
        ..scale((wide + 0.7) * degree, (tall * 1.5 + 0.7) * degree)
        ..drawCircle(Offset.zero, 1, patch)
        ..restore();
    }
    canvas.restore();
    canvas.drawPath(
      land,
      Paint()
        ..color = shore
        ..style = PaintingStyle.stroke
        ..strokeJoin = StrokeJoin.round
        ..strokeWidth = 0.9,
    );
    final border = Paint()
      ..color = line
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 0.9;
    for (final shape in _borders) {
      canvas.drawPath(_trace(size, shape, closed: false), border);
    }
    final countryStyle = label.copyWith(
      color: country,
      fontSize: 10.5,
      height: 1,
      fontWeight: FontWeight.w500,
      letterSpacing: 0.3,
    );
    for (final (name, lon, lat) in _countries) {
      _write(canvas, name, place(size, lon, lat), countryStyle, centered: true);
    }
    final cityStyle = label.copyWith(
      color: city,
      fontSize: 8.5,
      height: 1,
      fontWeight: FontWeight.w400,
    );
    final dot = Paint()..color = city.withValues(alpha: 0.8);
    for (final (name, lon, lat) in _cities) {
      final at = place(size, lon, lat);
      canvas.drawCircle(at, 1.4, dot);
      _write(canvas, name, at + const Offset(4, 0), cityStyle, centered: false);
    }
  }

  @override
  bool shouldRepaint(_MapPainter oldDelegate) => oldDelegate.label != label;
}
