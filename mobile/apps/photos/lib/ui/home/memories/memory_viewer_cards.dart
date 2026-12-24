import "dart:math";
import "dart:typed_data";
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:intl/intl.dart" show DateFormat, toBeginningOfSentenceCase;
import "package:material_ui/material_ui.dart";
import "package:photos/core/constants.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/src/rust/api/memories_api.dart"
    show selectMemoryCollagePhotos;
import "package:photos/ui/common/offscreen_widget_tree.dart";
import "package:photos/ui/home/memories/memory_viewer_constants.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/utils/dialog_util.dart";

String memoryDateRange(BuildContext context, List<Memory> memories) {
  final dates = memories.map((m) => m.file.captureDateTime).toList();
  final start = dates.reduce((a, b) => a.isBefore(b) ? a : b);
  final end = dates.reduce((a, b) => a.isAfter(b) ? a : b);
  final locale = Localizations.localeOf(context).languageCode;
  if (DateUtils.isSameDay(start, end)) {
    final day = locale == "en"
        ? DateFormat("d MMM y", locale)
        : DateFormat.yMMMd(locale);
    return day.format(start);
  }
  if (start.year != end.year) {
    final year = DateFormat.y(locale);
    return "${year.format(start)} – ${year.format(end)}";
  }
  final monthAndYear = DateFormat.yMMM(locale).format(end);
  if (DateUtils.isSameMonth(start, end)) return monthAndYear;
  return "${DateFormat.MMM(locale).format(start)} – $monthAndYear";
}

const memoryOpeningHold = Duration(seconds: 2);
const memoryOpeningFade = Duration(milliseconds: 880);
const memoryOpeningDateDelayMs = 150;
const memoryCardArrivalMs = 540;
const memoryCardArrivalOffset = 12.0;
const memoryOpeningDissolve = Interval(0.3, 1, curve: Curves.easeInOutSine);

Curve memoryCardArrivalCurve(int delayMs) => Interval(
  delayMs / (delayMs + memoryCardArrivalMs),
  1,
  curve: Curves.easeOutCubic,
);

Widget _arrive(
  BuildContext context,
  int delayMs,
  Widget child, {
  bool visible = true,
}) {
  if (!visible) return Opacity(opacity: 0, child: child);
  if (MediaQuery.disableAnimationsOf(context)) return child;
  final duration = delayMs + memoryCardArrivalMs;
  return TweenAnimationBuilder<double>(
    tween: Tween(begin: 0, end: 1),
    duration: Duration(milliseconds: duration),
    curve: memoryCardArrivalCurve(delayMs),
    child: child,
    builder: (_, t, child) => Opacity(
      opacity: t,
      child: Transform.translate(
        offset: Offset(0, memoryCardArrivalOffset * (1 - t)),
        child: child,
      ),
    ),
  );
}

Widget memoryViewerBottomScrim(double height) => Positioned(
  bottom: 0,
  left: 0,
  right: 0,
  height: max(kMemorySocialScrimHeight, height * 0.46),
  child: const IgnorePointer(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Colors.transparent, Color(0x6B000000)],
        ),
      ),
    ),
  ),
);

class MemoryOpeningTitle extends StatelessWidget {
  static final _wordStart = RegExp(
    r"((?:^|[\s\p{Pd}/])\p{P}*)(\p{L})",
    unicode: true,
  );

  const MemoryOpeningTitle({
    required this.title,
    required this.dateCaption,
    this.locale,
    this.showTitle = true,
    this.showDate = true,
    super.key,
  });

  final String title;
  final String dateCaption;
  final Locale? locale;
  final bool showTitle;
  final bool showDate;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final landscape = size.width > size.height;
    final languageCode =
        (locale ?? Localizations.localeOf(context)).languageCode;
    final openingTitle = title.replaceAllMapped(
      _wordStart,
      (match) =>
          "${match[1]}${toBeginningOfSentenceCase(match[2]!, languageCode)}",
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: Spacing.xxl),
      child: Column(
        children: [
          Flexible(child: SizedBox(height: size.height * 0.72)),
          _arrive(
            context,
            0,
            Text(
              openingTitle,
              locale: locale,
              textAlign: TextAlign.center,
              textScaler: landscape
                  ? MediaQuery.textScalerOf(context).clamp(maxScaleFactor: 2)
                  : null,
              maxLines: landscape ? 1 : 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.display1.copyWith(
                fontFamily: "Gochi Hand",
                fontFamilyFallback: const [TextStyles.outfitFontFamily],
                fontWeight: FontWeight.w400,
                color: Colors.white,
                shadows: const [
                  Shadow(
                    color: Color(0x59000000),
                    blurRadius: 24,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
            ),
            visible: showTitle,
          ),
          const SizedBox(height: Spacing.md),
          _arrive(
            context,
            memoryOpeningDateDelayMs,
            Text(
              dateCaption.toUpperCase(),
              locale: locale,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyles.mini.copyWith(
                color: Colors.white,
                shadows: const [
                  Shadow(
                    color: Colors.black54,
                    blurRadius: 6,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
            ),
            visible: showDate,
          ),
          SizedBox(height: MediaQuery.paddingOf(context).bottom + Spacing.xxl),
        ],
      ),
    );
  }
}

class MemoryEndCard extends StatelessWidget {
  const MemoryEndCard({
    required this.memories,
    required this.headerBottom,
    this.lastPhoto,
    super.key,
  });

  final List<Memory> memories;
  final double headerBottom;
  final Widget? lastPhoto;

  @override
  Widget build(BuildContext context) {
    if (memories.isEmpty) return const SizedBox.shrink();
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final last = memories.last.file;
    final collage = MemoryCollage(memories, landscape: landscape);
    const shade = DecoratedBox(
      decoration: BoxDecoration(
        gradient: RadialGradient(
          radius: 0.8,
          colors: [Colors.black26, Colors.black54, Colors.black87],
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        ImageFiltered(
          imageFilter: ui.ImageFilter.blur(
            sigmaX: 44,
            sigmaY: 44,
            tileMode: ui.TileMode.clamp,
          ),
          child: ThumbnailWidget(last, rawThumbnail: true),
        ),
        if (lastPhoto != null && !MediaQuery.disableAnimationsOf(context))
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 1, end: 0),
            duration: const Duration(milliseconds: 600),
            curve: Curves.easeInOut,
            child: ClipRect(child: lastPhoto),
            builder: (_, t, child) => Stack(
              fit: StackFit.expand,
              children: [
                Opacity(opacity: 1 - t, child: shade),
                if (t > 0) Opacity(opacity: t, child: child),
              ],
            ),
          )
        else
          shade,
        SafeArea(
          minimum: EdgeInsets.only(top: headerBottom),
          child: Padding(
            padding: landscape
                ? const EdgeInsets.fromLTRB(72, Spacing.md, 72, Spacing.lg)
                : const EdgeInsets.fromLTRB(22, Spacing.md, 22, 80),
            child: Center(
              child: AspectRatio(
                aspectRatio: collage.size.aspectRatio,
                child: _arrive(context, 140, collage._card(animate: true)),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class MemoryCollage {
  MemoryCollage(List<Memory> memories, {required this.landscape}) {
    final ids = <EnteFile, int>{};
    final indices = selectMemoryCollagePhotos(
      items: [
        for (final Memory(:file) in memories)
          (
            ids.putIfAbsent(file, () => ids.length),
            file.hasDims ? file.width / file.height : 1.0,
          ),
      ],
    );
    _files = [for (final index in indices) memories[index].file];
  }

  final bool landscape;
  late final List<EnteFile> _files;

  Size get size => landscape ? const Size(480, 320) : const Size(360, 480);

  Widget get preview => Builder(
    builder: (context) => Semantics(
      label: context.strings.memoryCollage,
      child: SizedBox.expand(
        child: FittedBox(
          fit: BoxFit.cover,
          clipBehavior: Clip.hardEdge,
          child: SizedBox.fromSize(size: size, child: _card()),
        ),
      ),
    ),
  );

  Widget _card({bool animate = false, List<ui.Image>? images}) {
    final tiles = switch (_files.length) {
      1 => [(0, 0, 6, 6)],
      2 when !landscape => [(0, 0, 6, 3), (0, 3, 6, 3)],
      2 => [(0, 0, 3, 6), (3, 0, 3, 6)],
      3 => [(0, 0, 4, 6), (4, 0, 2, 3), (4, 3, 2, 3)],
      4 => [(0, 0, 4, 6), (4, 0, 2, 2), (4, 2, 2, 2), (4, 4, 2, 2)],
      _ => [
        (0, 0, 4, 4),
        (4, 0, 2, 2),
        (4, 2, 2, 2),
        (0, 4, 3, 2),
        (3, 4, 3, 2),
      ],
    };
    return Container(
      padding: const EdgeInsets.all(Spacing.md),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xfffbf9f4), Color(0xfff3efe6)],
        ),
        borderRadius: animate ? BorderRadius.circular(22) : null,
        boxShadow: animate ? Shadows.floating : null,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          const gap = 6.0;
          final dx = (constraints.maxWidth + gap) / 6;
          final dy = (constraints.maxHeight + gap) / 6;
          Widget tile(int i) {
            final (x, y, w, h) = tiles[i];
            final rect = Rect.fromLTWH(
              x * dx,
              y * dy,
              w * dx - gap,
              h * dy - gap,
            );
            final image = ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: images != null
                  ? RawImage(
                      image: images[i],
                      fit: BoxFit.cover,
                      filterQuality: FilterQuality.medium,
                    )
                  : ThumbnailWidget(
                      _files[i],
                      rawThumbnail: true,
                      thumbnailSize: thumbnailLargeSize,
                      useRequestedThumbnailSizeForLocalCache: true,
                      useCachedThumbnailAsPlaceholder: true,
                    ),
            );
            if (!animate ||
                _files.length == 1 ||
                MediaQuery.disableAnimationsOf(context)) {
              return Positioned.fromRect(rect: rect, child: image);
            }
            if (i != 0) {
              return Positioned.fromRect(
                rect: rect,
                child: _arrive(context, 300 + i * 55, image),
              );
            }
            return TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: 1),
              duration: const Duration(milliseconds: 1100),
              curve: const Interval(0.22, 1, curve: Cubic(0.22, 1, 0.36, 1)),
              child: image,
              builder: (_, t, child) => Positioned.fromRect(
                rect: Rect.lerp(Offset.zero & constraints.biggest, rect, t)!,
                child: child!,
              ),
            );
          }

          return Stack(
            children: [for (var i = _files.length - 1; i >= 0; i--) tile(i)],
          );
        },
      ),
    );
  }

  Future<Uint8List?> prepare(BuildContext context) async {
    final dialog = createProgressDialog(
      context,
      pendingTranslation("Preparing..."),
      isDismissible: true,
    );
    if (!await dialog.show()) return null;
    final Uint8List? poster;
    final bool completed;
    try {
      poster = await Future.any<Uint8List?>([
        render(() => context.mounted && dialog.isShowing()),
        dialog.dismissed.then((_) => null),
      ]);
    } finally {
      completed = await dialog.hide();
    }
    return completed ? poster : null;
  }

  Future<Uint8List?> render(bool Function() isActive) async {
    final images = <ui.Image>[];
    OffscreenWidgetTree? tree;
    try {
      for (final file in _files) {
        if (!isActive()) return null;
        images.add(await _decode(file, images.isEmpty ? 2400 : 1440));
      }
      if (!isActive()) return null;
      tree = OffscreenWidgetTree(
        size: size,
        pixelRatio: 4,
        frameRate: 1,
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: _card(images: images),
        ),
      );
      await tree.advance();
      final image = await tree.capture();
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        if (data == null) throw StateError("Could not encode the collage");
        return Uint8List.sublistView(data);
      } finally {
        image.dispose();
      }
    } finally {
      tree?.dispose();
      for (final image in images) {
        image.dispose();
      }
    }
  }

  Future<ui.Image> _decode(EnteFile file, int maxSide) async {
    if (file.fileType != FileType.video) {
      final source = await getFileForEditing(file);
      if (source != null) {
        ui.ImmutableBuffer? buffer;
        ui.ImageDescriptor? descriptor;
        ui.Codec? codec;
        try {
          buffer = await ui.ImmutableBuffer.fromFilePath(source.path);
          descriptor = await ui.ImageDescriptor.encoded(buffer);
          final wide = descriptor.width > descriptor.height;
          codec = await descriptor.instantiateCodec(
            targetWidth: wide ? min(descriptor.width, maxSide) : null,
            targetHeight: wide ? null : min(descriptor.height, maxSide),
          );
          return (await codec.getNextFrame()).image;
        } catch (_) {
        } finally {
          codec?.dispose();
          descriptor?.dispose();
          buffer?.dispose();
        }
      }
    }
    final canRetryFromServer = file.localID != null && file.isUploaded;
    Uint8List? bytes;
    try {
      bytes = await getThumbnail(file);
    } catch (_) {
      if (!canRetryFromServer) rethrow;
    }
    if (bytes == null && canRetryFromServer) {
      bytes = await getThumbnailFromServer(file);
    }
    if (bytes == null) throw StateError("Missing collage image");
    return decodeImageFromList(bytes);
  }
}
