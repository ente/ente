import "dart:io";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:flutter/widgets.dart";
import "package:photos/ui/common/offscreen_widget_tree.dart";

Future<ui.Image> decodeMemoryVideoImage(
  Future<ui.ImmutableBuffer> input,
  int maxSide,
) async {
  final buffer = await input;
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      final scale = math.min(
        1.0,
        maxSide / math.max(descriptor.width, descriptor.height),
      );
      final codec = await descriptor.instantiateCodec(
        targetWidth: math.max(1, (descriptor.width * scale).round()),
        targetHeight: math.max(1, (descriptor.height * scale).round()),
      );
      try {
        return (await codec.getNextFrame()).image;
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Future<void> writeMemoryVideoImage(
  File file, {
  required Size size,
  required Rect viewport,
  required Widget child,
  Color? background,
}) async {
  final tree = OffscreenWidgetTree(
    size: size,
    pixelRatio: 1,
    frameRate: 1,
    child: Stack(
      fit: StackFit.expand,
      textDirection: TextDirection.ltr,
      children: [
        if (background != null) ColoredBox(color: background),
        Positioned.fromRect(rect: viewport, child: child),
      ],
    ),
  );
  try {
    await tree.advance();
    final image = await tree.capture();
    try {
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw StateError("Could not encode memory video frame");
      await file.writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  } finally {
    tree.dispose();
  }
}
