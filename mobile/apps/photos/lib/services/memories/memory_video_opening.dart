import "dart:io";
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:flutter/painting.dart";
import "package:intl/intl.dart" show DateFormat;

class MemoryVideoOpening {
  const MemoryVideoOpening({
    required this.title,
    required this.locale,
    required this.textDirection,
  });

  final String title;
  final Locale locale;
  final TextDirection textDirection;

  String? formatCaptureDay(int? captureDayMicros) {
    if (captureDayMicros == null) return null;
    try {
      final date = DateTime.fromMicrosecondsSinceEpoch(
        captureDayMicros,
        isUtc: true,
      );
      final localeName = locale.toString();
      final format = localeName == "en"
          ? DateFormat("d MMM y", localeName)
          : DateFormat.yMMMd(localeName);
      var caption = format.format(date);
      if (locale.languageCode == "tr") {
        caption = caption.replaceAll("i", "İ");
      }
      return caption.toUpperCase();
    } on ArgumentError {
      return null;
    } on Exception {
      return null;
    }
  }

  Future<void> writeTo(
    File file, {
    required int width,
    required int height,
    required int? captureDayMicros,
  }) async {
    final dateCaption = formatCaptureDay(captureDayMicros);
    const colors = ColorTokens.dark;
    final scale = width / 360;
    final size = Size(width / scale, height / scale);
    final maxTextWidth = size.width - 2 * Spacing.xxl;
    TextPainter captionPainter(String text, TextStyle style, int maxLines) =>
        TextPainter(
          text: TextSpan(text: text, style: style),
          textAlign: TextAlign.center,
          textDirection: textDirection,
          locale: locale,
          maxLines: maxLines,
          ellipsis: "…",
        )..layout(maxWidth: maxTextWidth);
    final titlePainter = captionPainter(
      title,
      TextStyles.display1.copyWith(
        color: colors.specialWhite,
        fontFamily: "Gochi Hand",
        fontFamilyFallback: const [TextStyles.outfitFontFamily],
        fontWeight: FontWeight.w400,
      ),
      3,
    );
    final datePainter = dateCaption == null
        ? null
        : captionPainter(
            dateCaption,
            TextStyles.mini.copyWith(
              color: colors.specialWhite.withValues(alpha: 0.82),
            ),
            1,
          );

    final dateHeight = datePainter == null
        ? 0.0
        : Spacing.md + datePainter.height;
    final textHeight = titlePainter.height + dateHeight;
    final titleTop = (size.height - textHeight) * 0.67;
    const fade = Spacing.xxl * 4;
    final fadeStop = fade / (textHeight + 2 * fade);
    final clear = colors.specialScrim.withValues(alpha: 0);
    final scrim = colors.specialScrim.withValues(alpha: 0.68);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..scale(scale)
      ..drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, titleTop - fade),
            Offset(0, titleTop + textHeight + fade),
            [clear, scrim, scrim, clear],
            [0, fadeStop, 1 - fadeStop, 1],
          ),
      );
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
          throw StateError("Could not encode the memory opening overlay");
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
