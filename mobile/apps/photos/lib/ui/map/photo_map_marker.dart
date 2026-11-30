import "dart:math" as math;

import "package:ente_components/theme/motion.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/map/map_gallery_tile_badge.dart";
import "package:photos/ui/map/map_live_photo_preview.dart";
import "package:photos/ui/viewer/file/hero_image.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";

class PhotoMapMarker extends StatelessWidget {
  static const heroTagPrefix = "map_pin_";
  static const _compactSide = 46.0;
  static const _anchorHeight = 10.0;
  static const markerSize = Size(174, 148 + _anchorHeight);
  static const compactSize = Size(_compactSide, _compactSide + _anchorHeight);

  final EnteFile file;
  final int count;
  final bool focused;
  final ValueChanged<BuildContext>? onTap;

  const PhotoMapMarker({
    super.key,
    required this.file,
    required this.count,
    this.focused = false,
    this.onTap,
  });

  Size _photoSize(BuildContext context) {
    if (!focused) return const Size.square(_compactSide);
    final ratio = file.width > 0 && file.height > 0
        ? (file.width / file.height).clamp(0.76, 1.58)
        : 1.35;
    var height = math.min(148.0, math.sqrt(19000 / ratio));
    if (MediaQuery.sizeOf(context).height < 500) height *= 0.72;
    return Size(height * ratio, height);
  }

  @override
  Widget build(BuildContext context) {
    final colors = getEnteColorScheme(context);
    final frame = EnteTheme.isDark(context)
        ? Color.alphaBlend(colors.strokeMuted, colors.backgroundElevated2)
        : colors.backgroundElevated;
    final callback = onTap;
    final name = file.displayName;
    final label = [
      if (name.isNotEmpty) name,
      if (count > 1 || name.isEmpty) context.strings.itemCount(count: count),
    ].join(", ");
    final thumbnail = ThumbnailWidget(file, rawThumbnail: true);
    final image = callback == null
        ? thumbnail
        : Hero(
            tag: heroTagPrefix + file.tag,
            createRectTween: imageHeroRectTween,
            placeholderBuilder: imageHeroPlaceholderBuilder,
            flightShuttleBuilder: imageHeroFlightShuttleBuilder,
            transitionOnUserGestures: true,
            child: thumbnail,
          );
    final pin = TweenAnimationBuilder<Size?>(
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : Motion.standard,
      curve: Curves.easeOutCubic,
      tween: SizeTween(end: _photoSize(context)),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(focused ? 13 : 9),
        child: Stack(
          fit: StackFit.expand,
          children: [
            image,
            if (focused &&
                file.isLiveOrMotionPhoto &&
                !MediaQuery.disableAnimationsOf(context) &&
                TickerMode.valuesOf(context).enabled &&
                (ModalRoute.isCurrentOf(context) ?? true))
              MapLivePhotoPreview(file, key: ValueKey(file.tag)),
            if (count > 1)
              PositionedDirectional(
                top: 4,
                end: 4,
                child: _PhotoCount(count, showIcon: focused),
              ),
            if (focused && count == 1 && file.fileType == FileType.video)
              const PositionedDirectional(
                start: 6,
                bottom: 6,
                child: Icon(
                  Icons.play_circle_fill_rounded,
                  size: 25,
                  color: Colors.white,
                  shadows: [Shadow(blurRadius: 5, color: Colors.black54)],
                ),
              ),
          ],
        ),
      ),
      builder: (context, size, photo) => Semantics(
        button: callback != null,
        selected: focused,
        excludeSemantics: true,
        label: label,
        onTap: callback == null ? null : () => callback(context),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: callback == null ? null : () => callback(context),
          child: SizedBox(
            width: size!.width,
            height: size.height + _anchorHeight,
            child: Stack(
              alignment: Alignment.bottomCenter,
              children: [
                Positioned(
                  bottom: 2,
                  child: ColoredBox(
                    color: frame,
                    child: const SizedBox(width: 2, height: _anchorHeight),
                  ),
                ),
                Positioned.fill(
                  bottom: _anchorHeight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: frame,
                      borderRadius: BorderRadius.circular(focused ? 16 : 11),
                      boxShadow: const [
                        BoxShadow(
                          color: Color(0x33000000),
                          blurRadius: 7,
                          offset: Offset(0, 2),
                        ),
                      ],
                    ),
                    child: Padding(
                      padding: EdgeInsets.all(focused ? 3 : 2),
                      child: photo,
                    ),
                  ),
                ),
                Container(
                  width: focused ? 9 : 7,
                  height: focused ? 9 : 7,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: focused ? colors.greenDark : frame,
                    border: Border.all(color: frame, width: 1.5),
                    boxShadow: const [
                      BoxShadow(color: Colors.black26, blurRadius: 2),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Align(
      alignment: Alignment.bottomCenter,
      child: RepaintBoundary(
        child: TweenAnimationBuilder<double>(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : Motion.standard,
          curve: Curves.easeOutCubic,
          tween: Tween(begin: 0, end: 1),
          child: pin,
          builder: (context, shown, child) => Opacity(
            opacity: shown,
            child: Transform.scale(
              scale: 0.8 + 0.2 * shown,
              alignment: Alignment.bottomCenter,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

class _PhotoCount extends StatelessWidget {
  const _PhotoCount(this.count, {required this.showIcon});

  final int count;
  final bool showIcon;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const ShapeDecoration(
        color: Color(0xD1212422),
        shape: StadiumBorder(),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showIcon) ...[
              const Icon(Icons.layers_outlined, size: 12, color: Colors.white),
              const SizedBox(width: 3),
            ],
            Text(
              MapGalleryTileBadge.formatNumber(count),
              textScaler: TextScaler.noScaling,
              style: getEnteTextTheme(
                context,
              ).tinyBold.copyWith(color: Colors.white, height: 1.2),
            ),
          ],
        ),
      ),
    );
  }
}
