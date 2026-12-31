import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/service_locator.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/map_gallery_tile_badge.dart";
import "package:photos/ui/map/map_live_photo_preview.dart";
import "package:photos/ui/viewer/file/hero_image.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";

const _compactGap = 6.0;
const _compactBead = 3.0;
const _focusedGap = 9.0;

class PhotoMapMarker extends StatelessWidget {
  static const heroTagPrefix = "map_pin_";
  static const _compactSide = 46.0;
  static const _previewSize = Size(72, 48);
  static const _maxPreviewScale = 2.0;
  static const markerSize = Size(174, 148 + _focusedGap);
  static const compactBounds = Rect.fromLTRB(
    -_compactSide / 2,
    -_compactSide - _compactGap,
    _compactSide / 2,
    _compactBead,
  );

  final EnteFile file;
  final int count;
  final bool focused;
  final bool preview;
  final ValueChanged<BuildContext>? onTap;

  const PhotoMapMarker({
    super.key,
    required this.file,
    required this.count,
    this.focused = false,
    this.preview = false,
    this.onTap,
  });

  static Size previewSize(BuildContext context, EnteFile file) {
    if (file.fileType != FileType.video || file.isTrash) return _previewSize;
    final hasBottomLabel =
        file.debugCaption != null ||
        (file.localID != null && localSettings.showLocalIDOverThumbnails);
    if (!hasBottomLabel) return _previewSize;

    // Leave room for both the duration and the thumbnail's bottom label.
    final fontSize = getEnteTextTheme(context).tinyBold.fontSize!;
    final scale = MediaQuery.textScalerOf(context).scale(fontSize) / fontSize;
    return _previewSize * scale.clamp(1.0, _maxPreviewScale);
  }

  Size _focusedSize(BuildContext context) {
    final ratio = file.width > 0 && file.height > 0
        ? (file.width / file.height).clamp(0.76, 1.58)
        : 1.35;
    var height = math.min(148.0, math.sqrt(19000 / ratio));
    if (MediaQuery.sizeOf(context).height < 500) height *= 0.72;
    return Size(height * ratio, height);
  }

  @override
  Widget build(BuildContext context) {
    if (file.fileType == FileType.video &&
        (file.duration ?? 0) <= 0 &&
        file.localID != null &&
        !file.isSharedMediaToAppSandbox) {
      return _LocalVideoPin(
        key: ValueKey((file.localID, file.modificationTime)),
        pin: this,
      );
    }
    return _buildPin(context, file.duration);
  }

  Widget _buildPin(
    BuildContext context,
    int? seconds, [
    ValueChanged<int?>? onDuration,
  ]) {
    final scheme = Theme.of(context).colorScheme;
    final callback = onTap;
    final name = file.mapDisplayName;
    final video = count == 1 && file.fileType == FileType.video;
    final trashPreview = preview && file.isTrash;
    final time = video && seconds != null && seconds > 0
        ? secondsToDuration(seconds)
        : null;
    final label = [
      if (name.isNotEmpty) name,
      if (video) context.strings.video,
      ?time,
      if (count > 1 || name.isEmpty) context.strings.itemCount(count: count),
    ].join(", ");
    final thumbnail = ThumbnailWidget(
      file,
      rawThumbnail: !preview,
      shouldShowVideoOverlayIcon: false,
      onLocalVideoDuration: onDuration,
      onThumbnailLoaded: onDuration == null ? null : (_) => onDuration(null),
      onLoadFailed: onDuration == null ? null : () => onDuration(null),
    );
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
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    final duration = disableAnimations ? Duration.zero : Motion.standard;
    final content = <Widget>[
      image,
      if (focused &&
          file.hasMapPreview &&
          !disableAnimations &&
          TickerMode.valuesOf(context).enabled &&
          (ModalRoute.isCurrentOf(context) ?? true))
        MapLivePhotoPreview(file, key: ValueKey(file.tag)),
      if (count > 1)
        PositionedDirectional(
          top: 4,
          end: 4,
          child: _PhotoCount(count, showIcon: focused),
        ),
    ];
    final pin = TweenAnimationBuilder<double>(
      duration: duration,
      curve: Curves.easeOutCubic,
      tween: Tween(end: focused ? 1.0 : 0.0),
      builder: (context, focus, _) {
        const compact = Size.square(_compactSide);
        final size = preview
            ? previewSize(context, file)
            : focus == 0
            ? compact
            : Size.lerp(compact, _focusedSize(context), focus)!;
        final frame = _PinFrame(scheme, focus, preview: preview);
        final rim = preview ? 2.25 : 2 + focus;
        final card = Container(
          width: size.width,
          height: size.height,
          margin: EdgeInsets.only(bottom: frame.gap + frame.bead),
          padding: EdgeInsets.all(rim),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(frame.corner - rim),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ...content,
                if (video && !trashPreview)
                  ExcludeSemantics(
                    child: _VideoDuration(
                      time: time,
                      focus: focus,
                      preview: preview,
                    ),
                  ),
              ],
            ),
          ),
        );
        return Padding(
          padding: EdgeInsets.only(
            bottom: size.height + frame.gap - frame.bead,
          ),
          child: Semantics(
            button: callback != null,
            selected: preview ? null : focused,
            excludeSemantics: !preview,
            label: label,
            onTap: callback == null ? null : () => callback(context),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              excludeFromSemantics: true,
              onTap: callback == null ? null : () => callback(context),
              child: CustomPaint(
                painter: frame,
                child: preview && size != _previewSize
                    ? MediaQuery.withClampedTextScaling(
                        maxScaleFactor: _maxPreviewScale,
                        child: card,
                      )
                    : card,
              ),
            ),
          ),
        );
      },
    );
    return Center(
      child: RepaintBoundary(
        child: TweenAnimationBuilder<double>(
          duration: duration,
          curve: Curves.easeOutCubic,
          tween: Tween(begin: 0, end: 1),
          child: pin,
          builder: (context, shown, child) => Opacity(
            opacity: shown,
            child: Transform.scale(scale: 0.8 + 0.2 * shown, child: child),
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

class _LocalVideoPin extends StatefulWidget {
  const _LocalVideoPin({required super.key, required this.pin});

  final PhotoMapMarker pin;

  @override
  State<_LocalVideoPin> createState() => _LocalVideoPinState();
}

class _LocalVideoPinState extends State<_LocalVideoPin> {
  final _thumbnail = Completer<int?>();
  late final _duration = _thumbnail.future.then((seconds) async {
    if (seconds != null || !mounted) return seconds;
    return (await widget.pin.file.getAsset)?.duration;
  });

  void _resolve(int? seconds) {
    if (!_thumbnail.isCompleted) _thumbnail.complete(seconds);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: widget.pin.count == 1 ? _duration : null,
    builder: (context, snapshot) =>
        widget.pin._buildPin(context, snapshot.data, _resolve),
  );
}

class _PinFrame extends CustomPainter {
  const _PinFrame(this.scheme, this.focus, {required this.preview});

  final ColorScheme scheme;
  final double focus;
  final bool preview;

  double get corner =>
      preview ? 14 : Radii.md + (Radii.button - Radii.md) * focus;
  double get bead => preview ? 4 : _compactBead + 2 * focus;
  double get gap =>
      preview ? 7.5 : _compactGap + (_focusedGap - _compactGap) * focus;

  @override
  void paint(Canvas canvas, Size size) {
    final theme = scheme.enteTheme;
    final colors = theme.colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    final frame = dark
        ? Color.alphaBlend(colors.strokeFainter, colors.backgroundElevated2)
        : colors.backgroundElevated;
    final edge = dark ? colors.strokeMuted : colors.strokeFaint;
    final accent = dark ? colors.primary400 : colors.greenDark;
    final dot = preview ? accent : Color.lerp(frame, accent, focus)!;
    final x = size.width / 2;
    final top = bead - size.height;
    final radius = Radius.circular(corner);
    canvas.translate(x, -top);
    final path = Path()
      ..moveTo(-x + corner, top)
      ..lineTo(x - corner, top)
      ..arcToPoint(Offset(x, top + corner), radius: radius)
      ..lineTo(x, -gap - corner)
      ..arcToPoint(Offset(x - corner, -gap), radius: radius)
      ..lineTo(2.6 * bead, -gap)
      ..cubicTo(bead, -gap, 0.4 * bead, -gap, 0.4 * bead, -1.2 * bead)
      ..cubicTo(0.4 * bead, -0.9 * bead, bead, -0.75 * bead, bead, 0)
      ..arcToPoint(Offset(-bead, 0), radius: Radius.circular(bead))
      ..cubicTo(
        -bead,
        -0.75 * bead,
        -0.4 * bead,
        -0.9 * bead,
        -0.4 * bead,
        -1.2 * bead,
      )
      ..cubicTo(-0.4 * bead, -gap, -bead, -gap, -2.6 * bead, -gap)
      ..lineTo(-x + corner, -gap)
      ..arcToPoint(Offset(-x, -gap - corner), radius: radius)
      ..lineTo(-x, top + corner)
      ..arcToPoint(Offset(-x + corner, top), radius: radius)
      ..close();
    for (final shadow in theme.shadowMenu) {
      canvas.drawPath(path.shift(shadow.offset), shadow.toPaint());
    }
    final paint = Paint()..color = frame;
    canvas.drawPath(path, paint);
    canvas.drawCircle(Offset.zero, bead * 0.64, paint..color = dot);
    canvas.drawPath(
      path,
      paint
        ..color = edge
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.6,
    );
  }

  @override
  bool shouldRepaint(_PinFrame oldDelegate) =>
      scheme != oldDelegate.scheme ||
      focus != oldDelegate.focus ||
      preview != oldDelegate.preview;
}

class _VideoDuration extends StatelessWidget {
  const _VideoDuration({
    required this.time,
    required this.focus,
    required this.preview,
  });

  final String? time;
  final double focus;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final text = getEnteTextTheme(context);
    final style = TextStyle.lerp(text.tinyBold, text.miniBold, focus)!;
    return Padding(
      padding: preview
          ? const EdgeInsets.fromLTRB(Spacing.xl, 3, 3, 3)
          : EdgeInsets.all(3 + (Spacing.sm - 3) * focus),
      child: Align(
        alignment: preview ? Alignment.topRight : Alignment.bottomRight,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            padding: EdgeInsets.symmetric(
              horizontal: Spacing.xs + 2 * focus,
              vertical: preview ? 1 : 2,
            ),
            decoration: BoxDecoration(
              color: colors.specialScrim.withValues(alpha: 0.56),
              borderRadius: BorderRadius.circular(Radii.sm),
            ),
            child: Text(
              time ?? "–:––",
              textDirection: TextDirection.ltr,
              style: style.copyWith(color: colors.specialWhite),
            ),
          ),
        ),
      ),
    );
  }
}
