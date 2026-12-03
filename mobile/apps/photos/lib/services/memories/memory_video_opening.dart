import "dart:ffi" show Pointer, Uint8, Uint8Pointer;
import "dart:io";
import "dart:math" as math;
import "dart:typed_data" show ByteData;
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:flutter/foundation.dart" show listEquals;
import "package:flutter/painting.dart";
import "package:photos/src/rust/api/image_processing_api.dart" as rust_image;

class MemoryVideoOpening {
  const MemoryVideoOpening({
    required this.title,
    required this.locale,
    required this.textDirection,
    this.dateCaption,
  });

  final String title;
  final Locale locale;
  final TextDirection textDirection;
  final String? dateCaption;

  static const _sampleSize = 256;
  static const _decodeLimit = 4 * 1024 * 1024;
  static const _maxSourceBytes = 16 * 1024 * 1024;

  static Future<ui.Image?> decodeBackground(File source) async {
    final sourceBytes = await source.length();
    if (sourceBytes > _maxSourceBytes) return null;
    // Flutter may copy the encoded file and decode at full size before resizing.
    if (sourceBytes <= _decodeLimit) {
      final image = await _decodeSmallImage(
        await ui.ImmutableBuffer.fromFilePath(source.path),
      );
      if (image != null) return image;
    }
    if (!await _canSampleAsRgb(source, sourceBytes)) return null;
    final rgba = await rust_image.decodeToRgba(
      imagePath: source.path,
      maxSide: _sampleSize,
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

  static Future<bool> _canSampleAsRgb(File source, int sourceBytes) async {
    final input = await source.open();
    try {
      const pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];
      if (!listEquals(await input.read(pngSignature.length), pngSignature)) {
        return true;
      }

      // The title card needs to confirm opacity before using the existing
      // RGB-only bridge. PNG declares transparency in IHDR or before IDAT.
      final header = await input.read(25);
      if (header.length != 25 ||
          ByteData.sublistView(header).getUint32(0) != 13 ||
          String.fromCharCodes(header, 4, 8) != "IHDR") {
        return false;
      }
      final colorType = header[17];
      if (colorType != 0 && colorType != 2 && colorType != 3) return false;

      var offset = pngSignature.length + header.length;
      for (var index = 0; index < 64 && offset + 12 <= sourceBytes; index++) {
        final chunk = await input.read(8);
        if (chunk.length != 8) return false;
        offset += 12 + ByteData.sublistView(chunk).getUint32(0);
        if (offset > sourceBytes) return false;
        final type = String.fromCharCodes(chunk, 4);
        if (type == "IDAT") return true;
        if (type == "tRNS" || type == "IEND") return false;
        await input.setPosition(offset);
      }
      return false;
    } finally {
      await input.close();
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
    ui.Image? background,
  }) async {
    const colors = ColorTokens.dark;
    final scale = width / 360;
    final size = Size(width / scale, height / scale);
    final maxTextWidth = size.width - 2 * Spacing.xxl;
    final titlePainter = TextPainter(
      text: TextSpan(
        text: title,
        style: TextStyles.display1.copyWith(color: colors.specialWhite),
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
            sigmaX: 16,
            sigmaY: 16,
            tileMode: TileMode.clamp,
          ),
      );
      canvas.drawRect(
        bounds,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset.zero,
            Offset(0, size.height),
            [
              colors.specialScrim,
              colors.specialScrim.withValues(alpha: 0.64),
              colors.specialScrim,
            ],
            [0, 0.5, 1],
          ),
      );
    }
    final dateHeight = datePainter == null
        ? 0.0
        : Spacing.md + datePainter.height;
    final titleTop = (size.height - titlePainter.height - dateHeight) / 2;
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
