import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/notification/update/change_log_strings.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";

class ChangeLogAlbumScreen extends StatelessWidget {
  const ChangeLogAlbumScreen({super.key});

  static const _cover = ChangeLogPhoto.lakeDusk;
  static const _grid = [
    ChangeLogPhoto.openSea,
    ChangeLogPhoto.goldenSea,
    ChangeLogPhoto.dune,
    ChangeLogPhoto.eveningClouds,
    ChangeLogPhoto.lakeDusk,
    ChangeLogPhoto.openSea,
  ];
  static const List<ChangeLogPhoto> photos = [_cover, ..._grid];
  static const _coverHeight = 441.0;
  static const _action = 48.0;
  static const _actionGap = 6.0;
  static const _barTop = 7.0;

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
              const ChangeLogSample(_cover),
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
                      ChangeLogStrings.of(
                        Localizations.localeOf(context),
                      ).albumName,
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
                        _coverAction(HugeIcons.strokeRoundedPlay, white),
                        _coverAction(
                          HugeIcons.strokeRoundedMapsLocation02,
                          white,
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
        const Expanded(child: ChangeLogPhotoGrid(photos: _grid)),
      ],
    );
  }

  Widget _coverAction(ChangeLogIcon icon, Color color) => Container(
    width: 42,
    height: 42,
    alignment: Alignment.center,
    decoration: const BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(colors: [Color(0x66000000), Color(0x33000000)]),
    ),
    child: HugeIcon(icon: icon, size: IconSizes.small, color: color),
  );
}
