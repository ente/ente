import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";

class ChangeLogPictureInPictureDemo extends StatelessWidget {
  const ChangeLogPictureInPictureDemo({super.key});

  static const _video = 0;
  static const _openAt = 1.1;
  static const _pickAt = 2.7;
  static const _barHeight = 48.0;

  @override
  Widget build(BuildContext context) {
    return ChangeLogDeviceFrame(
      child: LayoutBuilder(
        builder: (context, constraints) => ChangeLogTimeline(
          seconds: 8,
          restAt: 5,
          builder: (context, t) {
            final colors = context.componentColors;
            final strings = context.strings;
            final top = MediaQuery.paddingOf(context).top;
            final width = constraints.maxWidth;
            final menu =
                changeLogSpan(t, _openAt, _openAt + 0.3, changeLogExpoOut) -
                changeLogSpan(t, _pickAt + 0.15, _pickAt + 0.4);
            final float =
                changeLogSpan(
                  t,
                  _pickAt + 0.3,
                  _pickAt + 1.2,
                  Curves.easeInOutCubicEmphasized,
                ) -
                changeLogSpan(t, 7.1, 7.7, Curves.easeInOutCubic);
            final open = ChangeLogTouchDot.tap(t, _openAt);
            final choose = ChangeLogTouchDot.tap(t, _pickAt);
            final player = Rect.fromLTWH(0, top + 150, width, 236);
            final window = Rect.fromLTWH(width - 188, top + 6, 176, 110);
            final rect = Rect.lerp(player, window, float)!;
            return Stack(
              children: [
                Positioned.fill(child: _Home(top: top)),
                if (float < 1)
                  Positioned.fill(
                    child: Opacity(
                      opacity: 1 - float,
                      child: ColoredBox(
                        color: Colors.black,
                        child: Stack(
                          children: [
                            Positioned(
                              left: Spacing.lg,
                              right: Spacing.lg,
                              top: top,
                              height: _barHeight,
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.arrow_back,
                                    color: Colors.white,
                                    size: 22,
                                  ),
                                  const Spacer(),
                                  SizedBox.square(
                                    dimension: 24,
                                    child: Stack(
                                      clipBehavior: Clip.none,
                                      alignment: Alignment.center,
                                      children: [
                                        const Icon(
                                          Icons.more_vert,
                                          color: Colors.white,
                                          size: 22,
                                        ),
                                        OverflowBox(
                                          minWidth: 0,
                                          minHeight: 0,
                                          maxWidth: ChangeLogTouchDot.size,
                                          maxHeight: ChangeLogTouchDot.size,
                                          child: ChangeLogTouchDot(
                                            opacity: open.opacity,
                                            scale: open.scale,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Positioned(
                              left: Spacing.lg,
                              right: Spacing.lg,
                              top: player.bottom + 96,
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Stack(
                                      alignment: Alignment.centerLeft,
                                      children: [
                                        Container(
                                          height: 2,
                                          color: Colors.white24,
                                        ),
                                        FractionallySizedBox(
                                          widthFactor: 0.18 + 0.04 * t,
                                          child: Container(
                                            height: 2,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: Spacing.md),
                                  Text(
                                    "0:${(7 + t.floor()).toString().padLeft(2, "0")} / 0:40",
                                    style: TextStyles.mini.copyWith(
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                Positioned.fromRect(
                  rect: rect,
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: Colors.black,
                      borderRadius: BorderRadius.circular(14 * float),
                      boxShadow: [
                        BoxShadow(
                          color: Color.fromRGBO(0, 0, 0, 0.3 * float),
                          offset: const Offset(0, 8),
                          blurRadius: 24,
                        ),
                      ],
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        const ChangeLogSample(
                          _video,
                          shape: ChangeLogSampleShape.wide,
                        ),
                        if (float < 0.5)
                          Center(
                            child: Container(
                              width: 44,
                              height: 44,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: colors.specialScrim,
                                shape: BoxShape.circle,
                              ),
                              child: HugeIcon(
                                icon: HugeIcons.strokeRoundedPause,
                                size: 22,
                                color: colors.specialWhite,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                PositionedDirectional(
                  top: top + _barHeight - Spacing.xs,
                  end: Spacing.md,
                  child: Opacity(
                    opacity: menu.clamp(0.0, 1.0),
                    child: ChangeLogMenuCard(
                      items: [
                        (
                          HugeIcons.strokeRoundedSlidersHorizontal,
                          strings.edit,
                        ),
                        (HugeIcons.strokeRoundedIncognito, strings.guestView),
                        (
                          HugeIcons.strokeRoundedInformationCircle,
                          strings.info,
                        ),
                        (
                          HugeIcons.strokeRoundedPictureInPictureOn,
                          strings.pictureInPicture,
                        ),
                        (
                          HugeIcons.strokeRoundedDashboardSpeed02,
                          strings.playbackSpeed,
                        ),
                        (HugeIcons.strokeRoundedRepeat, strings.loopVideoOn),
                      ],
                      touch: (
                        index: 3,
                        opacity: choose.opacity,
                        scale: choose.scale,
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _Home extends StatelessWidget {
  const _Home({required this.top});

  final double top;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Column(
      children: [
        SizedBox(height: top),
        SizedBox(
          height: 48,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: Spacing.lg),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                HugeIcon(
                  icon: HugeIcons.strokeRoundedMenu01,
                  color: colors.textBase,
                ),
                SvgPicture.asset(
                  "packages/ente_components/assets/ente_wordmark.svg",
                  width: 50,
                  colorFilter: ColorFilter.mode(
                    colors.textBase,
                    BlendMode.srcIn,
                  ),
                ),
                HugeIcon(
                  icon: HugeIcons.strokeRoundedUpload01,
                  color: colors.textBase,
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(Spacing.md, 10, Spacing.md, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  context.strings.dayToday,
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
