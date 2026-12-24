import "dart:io";
import "dart:math" as math;
import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:flutter/painting.dart";
import "package:flutter/services.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:native_video_editor/native_video_editor.dart";
import "package:photos/services/memories/memory_video_end_card_animation.dart";
import "package:photos/services/memories/memory_video_image.dart";

class MemoryVideoEnding {
  const MemoryVideoEnding({
    required this.headline,
    required this.textDirection,
  });

  final String headline;
  final TextDirection textDirection;

  Future<void> writeTo({
    required List<int> photoIndices,
    required Map<int, File> photos,
    required VideoFrameStreamRequest streamRequest,
    required Future<Uint8List?> Function(int index) photoThumbnail,
    required void Function() checkCancellation,
    void Function(double progress)? onProgress,
  }) async {
    const frameCount = MemoryVideoEndCardAnimation.frameCount;
    final animation = MemoryVideoEndCardAnimation(photoIndices);
    final artwork = _EndCardArtwork(
      headline,
      textDirection,
      photoIndices.first,
    );
    VideoFrameStream? stream;
    try {
      await artwork.load(photos, photoThumbnail, checkCancellation);
      checkCancellation();
      stream = await NativeVideoEditor.openFrameStream(streamRequest);
      Future<ByteData> rasterize(int index) async {
        final image = await artwork.render(
          animation.frame(index),
          streamRequest,
        );
        try {
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          if (bytes == null) {
            throw StateError("Could not rasterize the Memories end card");
          }
          return bytes;
        } finally {
          image.dispose();
        }
      }

      ByteData? preparedFrame;
      for (var index = 1; index < frameCount; index++) {
        checkCancellation();
        final bytes = preparedFrame ?? await rasterize(index);
        checkCancellation();
        if (Platform.isAndroid && index + 1 < frameCount) {
          await Future.wait<void>([
            stream.add(bytes),
            rasterize(index + 1).then((next) => preparedFrame = next),
          ]);
        } else {
          await stream.add(bytes);
        }
        onProgress?.call(index / (frameCount - 1));
      }
      checkCancellation();
      await stream.finish();
    } finally {
      try {
        await stream?.cancel();
      } finally {
        artwork.dispose();
      }
    }
  }
}

class _EndCardArtwork {
  _EndCardArtwork(this.headline, this.textDirection, this.heroIndex);

  static const _stage = Size(
    MemoryVideoEndCardAnimation.width,
    MemoryVideoEndCardAnimation.height,
  );
  static const _assetDirectory = "assets/memories";
  static const _markCenter = Offset(
    MemoryVideoEndCardAnimation.markCenterX,
    MemoryVideoEndCardAnimation.markCenterY,
  );
  static const _white = Color(0xFFFFFFFF);
  static const _clear = Color(0x00FFFFFF);
  static const _wordMargin = 0.12 * 52;
  static const _headlineTop = 1010.0;
  static const _headlineClipHeight = 1.14 * 52;

  final String headline;
  final TextDirection textDirection;
  final int heroIndex;
  final _photos = <int, ui.Image>{};
  final _words = <TextPainter>[];
  final _disposers = <void Function()>[];
  late final ui.Image _mark;
  late final ui.Image _star;
  late final PictureInfo _heart;
  late final PictureInfo _wordmark;

  Future<void> load(
    Map<int, File> files,
    Future<Uint8List?> Function(int) thumbnail,
    void Function() checkCancellation,
  ) async {
    for (final entry in files.entries) {
      checkCancellation();
      final isHero = entry.key == heroIndex;
      final size = isHero ? _stage.height.toInt() : 720;
      ui.Image photo;
      try {
        photo = await decodeMemoryVideoImage(
          ui.ImmutableBuffer.fromFilePath(entry.value.path),
          size,
        );
      } catch (_) {
        if (isHero) rethrow;
        checkCancellation();
        final bytes = await thumbnail(entry.key);
        if (bytes == null) rethrow;
        photo = await decodeMemoryVideoImage(
          ui.ImmutableBuffer.fromUint8List(bytes),
          size,
        );
      }
      _photos[entry.key] = photo;
      _disposers.add(photo.dispose);
    }
    final markBytes = await rootBundle.load(
      "assets/launcher_icon/icon-foreground.png",
    );
    _mark = await decodeMemoryVideoImage(
      ui.ImmutableBuffer.fromUint8List(Uint8List.sublistView(markBytes)),
      512,
    );
    _disposers.add(_mark.dispose);
    _heart = await vg.loadPicture(
      const SvgAssetLoader("$_assetDirectory/end_card_heart.svg"),
      null,
    );
    _disposers.add(_heart.picture.dispose);
    _wordmark = await vg.loadPicture(
      const SvgAssetLoader("$_assetDirectory/end_card_wordmark.svg"),
      null,
    );
    _disposers.add(_wordmark.picture.dispose);
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.saveLayer(
      const Rect.fromLTWH(0, 0, 64, 64),
      Paint()
        ..colorFilter = const ColorFilter.mode(_white, BlendMode.srcIn)
        ..imageFilter = ui.ImageFilter.blur(sigmaX: 2.5, sigmaY: 2.5),
    );
    canvas.translate(8, 9);
    canvas.scale(48 / _heart.size.width, 44 / _heart.size.height);
    canvas.drawPicture(_heart.picture);
    canvas.restore();
    final picture = recorder.endRecording();
    try {
      _star = await picture.toImage(64, 64);
      _disposers.add(_star.dispose);
    } finally {
      picture.dispose();
    }

    final words = headline.trim().split(RegExp(r"\s+"));
    for (var index = 0; index < math.min(3, words.length); index++) {
      final painter = TextPainter(
        text: TextSpan(
          text: index == 2 ? words.skip(index).join(" ") : words[index],
          style: TextStyles.display1.copyWith(
            color: _white,
            fontSize: 52,
            height: 1,
            letterSpacing: -0.02 * 52,
          ),
        ),
        textDirection: textDirection,
        maxLines: 1,
      );
      _disposers.add(painter.dispose);
      painter.layout();
      _words.add(painter);
    }
  }

  Future<ui.Image> render(
    MemoryVideoEndCardFrame frame,
    VideoFrameStreamRequest output,
  ) async {
    final size = Size(output.width.toDouble(), output.height.toDouble());
    final scale = math.min(
      size.width / _stage.width,
      size.height / _stage.height,
    );
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder)
      ..drawColor(const Color(0xFF000000), BlendMode.src)
      ..translate(size.width / 2, size.height / 2)
      ..scale(scale)
      ..translate(-_stage.width / 2, -_stage.height / 2);
    final starPaint = Paint()..filterQuality = FilterQuality.low;
    for (var index = 0; index < frame.stars.length; index += 4) {
      final size = frame.stars[index + 2];
      canvas.drawImageRect(
        _star,
        const Rect.fromLTWH(0, 0, 64, 64),
        Rect.fromLTWH(frame.stars[index], frame.stars[index + 1], size, size),
        starPaint..color = _white.withValues(alpha: frame.stars[index + 3]),
      );
    }
    final viewport = size / scale;
    for (final photo in frame.photos) {
      _paintPhoto(canvas, photo, viewport);
    }
    for (final heart in frame.hearts) {
      canvas
        ..save()
        ..translate(heart.centerX, heart.centerY)
        ..rotate(heart.rotationDegrees * math.pi / 180)
        ..scale(heart.scale)
        ..translate(-22, -20)
        ..drawPicture(_heart.picture)
        ..restore();
    }
    if (frame.markScale > 0) {
      _paintMark(canvas, frame.markScale, frame.markShinePosition);
    }
    _paintHeadline(canvas, frame.headlineOffsets);
    if (frame.wordmarkOpacity > 0) {
      final scale = 220 / _wordmark.size.width;
      final height = _wordmark.size.height * scale;
      final rect = Rect.fromLTWH(
        430,
        1792 - height + frame.wordmarkOffsetY,
        220,
        height,
      );
      canvas
        ..saveLayer(
          rect,
          Paint()..color = _white.withValues(alpha: frame.wordmarkOpacity),
        )
        ..translate(rect.left, rect.top)
        ..scale(scale)
        ..drawPicture(_wordmark.picture)
        ..restore();
    }
    final picture = recorder.endRecording();
    try {
      return await picture.toImage(output.width, output.height);
    } finally {
      picture.dispose();
    }
  }

  void _paintPhoto(
    Canvas canvas,
    MemoryVideoEndCardPhoto photo,
    Size viewport,
  ) {
    final image = _photos[photo.sourceIndex]!;
    final size = photo.sourceIndex == heroIndex
        ? viewport * (photo.width / _stage.width)
        : Size(photo.width, photo.height);
    final rect = Rect.fromCenter(
      center: Offset(photo.centerX, photo.centerY),
      width: size.width,
      height: size.height,
    );
    final imageSize = Size(image.width.toDouble(), image.height.toDouble());
    final crop = applyBoxFit(BoxFit.cover, imageSize, rect.size).source;
    final source = Alignment.center.inscribe(crop, Offset.zero & imageSize);
    final paint = Paint()..filterQuality = FilterQuality.low;
    final shade = photo.brightness;
    final brightness = ColorFilter.matrix([
      shade,
      0,
      0,
      0,
      0,
      0,
      shade,
      0,
      0,
      0,
      0,
      0,
      shade,
      0,
      0,
      0,
      0,
      0,
      1,
      0,
    ]);
    canvas
      ..save()
      ..clipRRect(
        RRect.fromRectAndRadius(rect, Radius.circular(photo.cornerRadius)),
      );
    if (photo.sheenPosition case final double position) {
      canvas
        ..saveLayer(rect, Paint()..colorFilter = brightness)
        ..drawImageRect(image, source, rect, paint)
        ..drawRect(
          rect,
          Paint()
            ..blendMode = BlendMode.screen
            ..shader = _shine(
              rect,
              position,
              const [
                _clear,
                Color(0x40FFFFFF),
                Color(0x70FFFFFF),
                Color(0x40FFFFFF),
                _clear,
              ],
              const [0.38, 0.47, 0.5, 0.53, 0.62],
            ),
        )
        ..restore();
    } else {
      canvas.drawImageRect(
        image,
        source,
        rect,
        paint..colorFilter = brightness,
      );
    }
    canvas.restore();
  }

  void _paintMark(Canvas canvas, double scale, double? shine) {
    final rect = Rect.fromCenter(
      center: _markCenter,
      width: 160 * scale,
      height: 156 * scale,
    );
    const source = Rect.fromLTRB(129.5, 139, 369, 373);
    final fit = applyBoxFit(BoxFit.contain, source.size, rect.size).destination;
    final destination = Alignment.center.inscribe(fit, rect);
    canvas.drawImageRect(
      _mark,
      source,
      destination,
      Paint()..filterQuality = FilterQuality.low,
    );
    if (shine != null) {
      canvas
        ..saveLayer(rect, Paint()..blendMode = BlendMode.screen)
        ..drawRect(
          rect,
          Paint()
            ..shader = _shine(
              rect,
              shine,
              const [_clear, Color(0xD0FFFFFF), Color(0xFFB8FFD0), _clear],
              const [0.35, 0.48, 0.52, 0.65],
            ),
        )
        ..drawImageRect(
          _mark,
          source,
          destination,
          Paint()
            ..blendMode = BlendMode.dstIn
            ..filterQuality = FilterQuality.low,
        )
        ..restore();
    }
  }

  static ui.Shader _shine(
    Rect rect,
    double position,
    List<Color> colors,
    List<double> stops,
  ) {
    const angle = 115 * math.pi / 180;
    final direction = Offset(math.sin(angle), -math.cos(angle));
    final center = rect.center.translate(rect.width * (1 - position / 50), 0);
    final radius =
        (3 * rect.width * direction.dx.abs() +
            rect.height * direction.dy.abs()) /
        2;
    return ui.Gradient.linear(
      center - direction * radius,
      center + direction * radius,
      colors,
      stops,
    );
  }

  void _paintHeadline(Canvas canvas, List<double> offsets) {
    final width = _words.fold(
      0.0,
      (width, word) => width + word.width + 2 * _wordMargin,
    );
    final scale = math.min(1.0, 960 / width);
    canvas
      ..save()
      ..translate((_stage.width - width * scale) / 2, _headlineTop)
      ..scale(scale);
    var left = 0.0;
    var right = width;
    for (var index = 0; index < _words.length; index++) {
      final word = _words[index];
      final cellWidth = word.width + 2 * _wordMargin;
      right -= cellWidth;
      final x = textDirection == TextDirection.ltr ? left : right;
      canvas
        ..save()
        ..clipRect(Rect.fromLTWH(x, 0, cellWidth, _headlineClipHeight));
      word.paint(canvas, Offset(x + _wordMargin, offsets[index] * word.height));
      canvas.restore();
      left += cellWidth;
    }
    canvas.restore();
  }

  void dispose() {
    for (final dispose in _disposers.reversed) {
      dispose();
    }
  }
}
