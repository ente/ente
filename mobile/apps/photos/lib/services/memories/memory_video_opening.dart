import "dart:ffi" show Pointer, Uint8, Uint8Pointer;
import "dart:io";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:flutter/painting.dart";
import "package:intl/intl.dart" show DateFormat;
import "package:native_video_editor/native_video_editor.dart"
    show SlideshowMotion;
import "package:photos/models/file/file.dart";
import "package:photos/src/rust/api/image_processing_api.dart" as rust_image;
import "package:photos/src/rust/api/metadata_api.dart" as rust_metadata;

class MemoryVideoOpening {
  const MemoryVideoOpening({
    required this.title,
    required this.locale,
    required this.textDirection,
  });

  final String title;
  final Locale locale;
  final TextDirection textDirection;

  static const _sampleSize = 720;
  static const _decodeLimit = 4 * 1024 * 1024;
  static const _maxSourceBytes = 16 * 1024 * 1024;

  static String? dateCaptionFor(EnteFile file, Locale locale) {
    final timestamp = file.creationTime;
    int? utcOffsetSeconds;
    if (timestamp != null) {
      try {
        utcOffsetSeconds = DateTime.fromMicrosecondsSinceEpoch(
          timestamp,
        ).timeZoneOffset.inSeconds;
      } on ArgumentError {
        utcOffsetSeconds = null;
      }
    }
    final captureDay = rust_metadata.captureDayMicros(
      dateTime: file.pubMagicMetadata?.dateTime,
      creationTime: timestamp,
      utcOffsetSeconds: utcOffsetSeconds,
    );
    if (captureDay == null) return null;
    final DateTime date;
    try {
      date = DateTime.fromMicrosecondsSinceEpoch(
        captureDay.toInt(),
        isUtc: true,
      );
    } on ArgumentError {
      return null;
    }
    final localeName = locale.toString();
    return localeName == "en"
        ? DateFormat("d MMM y", localeName).format(date).toUpperCase()
        : DateFormat.yMMMd(localeName).format(date);
  }

  static Future<ui.Image?> decodeBackground(File source) async {
    final sourceBytes = await source.length();
    if (sourceBytes > _maxSourceBytes) return null;
    if (sourceBytes <= _decodeLimit) {
      final image = await _decodeSmallImage(
        await ui.ImmutableBuffer.fromFilePath(source.path),
      );
      if (image != null) return image;
    }
    final rgba = await rust_image.decodeToRgba(
      imagePath: source.path,
      maxSide: _sampleSize,
      maxMemoryBytes: 64 * 1024 * 1024,
      opaqueOnly: true,
    );
    final width = rgba.width();
    final height = rgba.height();
    final ui.ImmutableBuffer buffer;
    try {
      buffer = await ui.ImmutableBuffer.fromUint8List(
        Pointer<Uint8>.fromAddress(
          rgba.pixelsAddress(),
        ).asTypedList(width * height * 4),
      );
    } finally {
      rgba.dispose();
    }
    try {
      return await _decode(
        ui.ImageDescriptor.raw(
          buffer,
          width: width,
          height: height,
          pixelFormat: ui.PixelFormat.rgba8888,
        ),
      );
    } finally {
      buffer.dispose();
    }
  }

  static Future<ui.Image?> _decodeSmallImage(ui.ImmutableBuffer buffer) async {
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      if (descriptor.width * descriptor.height > _decodeLimit) {
        descriptor.dispose();
        return null;
      }
      return await _decode(descriptor);
    } on Exception {
      return null;
    } finally {
      buffer.dispose();
    }
  }

  static Future<ui.Image> _decode(ui.ImageDescriptor descriptor) async {
    try {
      final landscape = descriptor.width >= descriptor.height;
      final codec = await descriptor.instantiateCodec(
        targetWidth: landscape ? math.min(descriptor.width, _sampleSize) : null,
        targetHeight: landscape
            ? null
            : math.min(descriptor.height, _sampleSize),
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  }

  Future<void> writeTo(
    File file, {
    required int width,
    required int height,
    required SlideshowMotion photoMotion,
    ui.Image? background,
    String? dateCaption,
  }) async {
    const colors = ColorTokens.dark;
    final scale = width / 360;
    final size = Size(width / scale, height / scale);
    final maxTextWidth = size.width - 2 * Spacing.xxl;
    final titlePainter = TextPainter(
      text: TextSpan(
        text: title,
        style: TextStyles.display1.copyWith(
          color: colors.specialWhite,
          fontFamily: "Gochi Hand",
          fontFamilyFallback: const [TextStyles.outfitFontFamily],
          fontWeight: FontWeight.w400,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: textDirection,
      locale: locale,
      maxLines: 3,
      ellipsis: "…",
    )..layout(maxWidth: maxTextWidth);
    final datePainter = dateCaption == null
        ? null
        : (TextPainter(
            text: TextSpan(
              text: dateCaption,
              style: TextStyles.mini.copyWith(
                color: colors.specialWhite.withValues(alpha: 0.82),
              ),
            ),
            textAlign: TextAlign.center,
            textDirection: textDirection,
            locale: locale,
            maxLines: 1,
            ellipsis: "…",
          )..layout(maxWidth: maxTextWidth));

    final dateHeight = datePainter == null
        ? 0.0
        : Spacing.md + datePainter.height;
    final textHeight = titlePainter.height + dateHeight;
    final titleTop = (size.height - textHeight) * 0.67;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(scale)
      ..drawColor(colors.backgroundBase, BlendMode.src);
    if (background != null) {
      final imageSize = Size(
        background.width.toDouble(),
        background.height.toDouble(),
      );
      final bounds = Offset.zero & size;
      canvas.drawImageRect(
        background,
        Alignment.center.inscribe(
          applyBoxFit(BoxFit.cover, imageSize, size).source,
          Offset.zero & imageSize,
        ),
        bounds,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: 8,
            sigmaY: 8,
            tileMode: TileMode.clamp,
          ),
      );
      final photoSize = applyBoxFit(
        BoxFit.contain,
        imageSize,
        size,
      ).destination;
      final photoBounds = Alignment.center
          .inscribe(photoSize * photoMotion.startScale, bounds)
          .shift(
            Offset(
              photoMotion.startOffset.dx * size.width,
              photoMotion.startOffset.dy * size.height,
            ),
          );
      canvas.drawImageRect(
        background,
        Offset.zero & imageSize,
        photoBounds,
        Paint()..filterQuality = FilterQuality.medium,
      );
      const fade = Spacing.xxl * 4;
      final fadeStop = fade / (textHeight + 2 * fade);
      final clear = colors.specialScrim.withValues(alpha: 0);
      final scrim = colors.specialScrim.withValues(alpha: 0.68);
      canvas.drawRect(
        bounds,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, titleTop - fade),
            Offset(0, titleTop + textHeight + fade),
            [clear, scrim, scrim, clear],
            [0, fadeStop, 1 - fadeStop, 1],
          ),
      );
    }
    titlePainter.paint(
      canvas,
      Offset((size.width - titlePainter.width) / 2, titleTop),
    );
    if (datePainter != null) {
      datePainter.paint(
        canvas,
        Offset(
          (size.width - datePainter.width) / 2,
          titleTop + titlePainter.height + Spacing.md,
        ),
      );
    }
    titlePainter.dispose();
    datePainter?.dispose();

    final picture = recorder.endRecording();
    try {
      final image = await picture.toImage(width, height);
      try {
        final png = await image.toByteData(format: ui.ImageByteFormat.png);
        if (png == null) {
          throw StateError("Could not encode the memory opening frame");
        }
        await file.writeAsBytes(
          png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
        );
      } finally {
        image.dispose();
      }
    } finally {
      picture.dispose();
    }
  }
}
