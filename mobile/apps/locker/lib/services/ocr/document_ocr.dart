import "dart:async";
import "dart:io";
import "dart:math" as math;
import "dart:ui";

import "package:ente_pdf_renderer/ente_pdf_renderer.dart";
import "package:ente_ui/ocr/text_detection.dart";
import "package:ente_vision/ente_vision.dart";
import "package:flutter/widgets.dart"
    show Animation, AnimationStatus, AppLifecycleListener, WidgetsBinding;
import "package:locker/services/configuration.dart";
import "package:locker/src/rust/third_party/ente_frb_lib/ocr.dart";
import "package:logging/logging.dart";
import "package:path/path.dart" as p;
import "package:path_provider/path_provider.dart";

class DocumentOcr {
  DocumentOcr() {
    if (Platform.isAndroid) {
      _viewers++;
      _unloadTimer?.cancel();
      _unloadTimer = null;
      if (_lifecycle == null) {
        final state = WidgetsBinding.instance.lifecycleState;
        if (state != null) _onLifecycleChanged(state);
        _lifecycle = AppLifecycleListener(onStateChange: _onLifecycleChanged);
      }
    }
  }

  static final _logger = Logger("DocumentOcr");
  static AppLifecycleListener? _lifecycle;
  static Timer? _unloadTimer;
  static Future<OcrEngine>? _engine;
  static Future<void>? _unloading;
  static int _viewers = 0;
  static int _operations = 0;
  static bool _preloadRequested = false;
  static bool _backgrounded = false;

  Animation<double>? _openingAnimation;
  bool _closed = false;

  void preloadWhenOpened(Animation<double>? animation) {
    if (!Platform.isAndroid || _closed) return;
    if (animation == null || animation.status == AnimationStatus.completed) {
      unawaited(_preloadModels());
      return;
    }
    _openingAnimation = animation;
    animation.addStatusListener(_onOpeningStatus);
  }

  void _onOpeningStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _openingAnimation?.removeStatusListener(_onOpeningStatus);
    _openingAnimation = null;
    unawaited(_preloadModels());
  }

  static Future<void> _preloadModels() async {
    if (_viewers == 0) return;
    _preloadRequested = true;
    if (_backgrounded) return;
    _operations++;
    try {
      await _loadedEngine();
    } catch (error, stackTrace) {
      _logger.warning(
        "Could not preload OCR models",
        error.runtimeType,
        stackTrace,
      );
    } finally {
      _operations--;
      _releaseIfIdle();
    }
  }

  Future<TextDetectionResult> recognizeImageText(String imagePath) async {
    if (_closed) throw StateError("Document OCR is closed");
    if (Platform.isIOS) {
      final result = await VisionTextRecognizer.instance.detectText(
        imagePath: imagePath,
      );
      return TextDetectionResult.fromMap(result);
    }

    _operations++;
    try {
      final engine = await _loadedEngine();
      final result = await engine.detectText(
        imagePath: imagePath,
        includeAllConfidenceScores: false,
      );
      return _detectionFromRust(result);
    } finally {
      _operations--;
      _releaseIfIdle();
    }
  }

  Future<TextDetectionResult> recognizePdfPageText(
    EntePdfDocument document,
    int page,
  ) async {
    const longestSide = 2048;
    final reportedSize = document.pageSizes[page - 1];
    final size = reportedSize.isFinite && !reportedSize.isEmpty
        ? reportedSize
        : const Size(595, 842);
    final scale = longestSide / size.longestSide;
    final bytes = await document.render(
      page,
      width: math.max(1, (size.width * scale).round()),
      height: math.max(1, (size.height * scale).round()),
    );
    final cache = Directory(Configuration.instance.getTempDirectory());
    final temp = await cache.createTemp("locker_ocr_");
    try {
      final image = File(p.join(temp.path, "page.png"));
      await image.writeAsBytes(bytes);
      return await recognizeImageText(image.path);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _openingAnimation?.removeStatusListener(_onOpeningStatus);
    if (!Platform.isAndroid) return;
    _viewers--;
    if (_viewers > 0) return;
    _preloadRequested = false;
    if (!_backgrounded) {
      _unloadTimer = Timer(const Duration(seconds: 30), _releaseIfIdle);
    } else {
      _releaseIfIdle();
    }
  }

  static void _onLifecycleChanged(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        _backgrounded = true;
        _unloadTimer?.cancel();
        _releaseIfIdle();
      case AppLifecycleState.resumed:
        _backgrounded = false;
        if (_preloadRequested) unawaited(_preloadModels());
      case AppLifecycleState.inactive:
        break;
    }
  }

  static Future<OcrEngine> _loadedEngine() =>
      _engine ??= _loadEngine().onError((Object error, StackTrace stackTrace) {
        _engine = null;
        Error.throwWithStackTrace(error, stackTrace);
      });

  static Future<OcrEngine> _loadEngine() async {
    await _unloading;
    final support = await getApplicationSupportDirectory();
    final engine = await OcrEngine.create(
      assetsDir: p.join(support.path, "assets"),
      includeRecognizer: true,
    );
    try {
      await engine.loadModels();
    } catch (_) {
      engine.dispose();
      rethrow;
    }
    _logger.info("OCR models ready");
    return engine;
  }

  static void _releaseIfIdle() {
    if (_operations != 0 ||
        (!_backgrounded &&
            (_viewers > 0 || (_unloadTimer?.isActive ?? false)))) {
      return;
    }
    final pending = _engine;
    if (pending == null) return;
    _engine = null;
    _unloading = pending
        .then((engine) async {
          try {
            await engine.unloadModels();
          } finally {
            engine.dispose();
          }
        })
        .catchError((Object error, StackTrace stackTrace) {
          _logger.warning(
            "Could not unload OCR models",
            error.runtimeType,
            stackTrace,
          );
        });
  }
}

bool isOcrModelNetworkError(Object? error) {
  if (error is! RustOcrError_Other) return false;
  final cause = error.message
      .split("; range download fallback was used after:")
      .first;
  return cause.contains("ocr model download failed:") &&
      (cause.contains("network:") || cause.contains("HTTP "));
}

TextDetectionResult _detectionFromRust(RustTextDetectionResult result) {
  return TextDetectionResult(
    imageSize: Size(
      result.imageWidth.toDouble(),
      result.imageHeight.toDouble(),
    ),
    blocks: [
      for (final block in result.blocks)
        TextBlock(
          text: block.text,
          confidence: block.confidence,
          points: _offsets(block.points),
          characters: [
            for (final character in block.characters)
              CharacterBox(
                text: character.text,
                confidence: character.confidence,
                points: _offsets(character.points),
              ),
          ],
        ),
    ],
  );
}

List<Offset> _offsets(List<RustOcrPoint> points) => [
  for (final point in points) Offset(point.x, point.y),
];
