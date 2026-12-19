import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

String _normalizedPath(String path) =>
    File(path).absolute.uri.normalizePath().toFilePath();

class NativeVideoEditorException implements Exception {
  NativeVideoEditorException(
    this.message, {
    this.code,
    this.details,
    this.cause,
  });

  final String message;
  final String? code;
  final Object? details;
  final Object? cause;

  @override
  String toString() =>
      'NativeVideoEditorException(message: $message, code: $code, details: $details)';
}

class VideoEditResult {
  final String outputPath;
  final bool isReEncoded;

  const VideoEditResult({required this.outputPath, required this.isReEncoded});
}

enum VideoFramePolicy { precise, nearestSync }

class NativeVideoInfo {
  const NativeVideoInfo({
    required this.duration,
    required this.width,
    required this.height,
    required this.displayWidth,
    required this.displayHeight,
    required this.rotationDegrees,
    this.presentationAspectRatio,
    this.bitrate,
    this.frameRate,
  });

  factory NativeVideoInfo.fromMap(Map<dynamic, dynamic> map) {
    int requiredInt(String key) {
      final value = map[key];
      if (value is! num) {
        throw FormatException('Missing numeric video metadata: $key');
      }
      return value.toInt();
    }

    int? positiveInt(String key) {
      final value = map[key];
      if (value is! num || value <= 0) return null;
      return value.toInt();
    }

    double? positiveDouble(String key) {
      final value = map[key];
      if (value is! num || value <= 0) return null;
      return value.toDouble();
    }

    final rotation = requiredInt('rotation') % 360;
    final normalizedRotation = rotation < 0 ? rotation + 360 : rotation;
    final durationMs = requiredInt('duration');
    final width = requiredInt('width');
    final height = requiredInt('height');
    final displayWidth = requiredInt('displayWidth');
    final displayHeight = requiredInt('displayHeight');
    if (durationMs < 0 ||
        width <= 0 ||
        height <= 0 ||
        displayWidth <= 0 ||
        displayHeight <= 0) {
      throw const FormatException('Video metadata contains invalid dimensions');
    }
    if (!const {0, 90, 180, 270}.contains(normalizedRotation)) {
      throw const FormatException('Video metadata has unsupported rotation');
    }
    return NativeVideoInfo(
      duration: Duration(milliseconds: durationMs),
      width: width,
      height: height,
      displayWidth: displayWidth,
      displayHeight: displayHeight,
      rotationDegrees: normalizedRotation,
      presentationAspectRatio: positiveDouble('presentationAspectRatio'),
      bitrate: positiveInt('bitrate'),
      frameRate: positiveDouble('frameRate'),
    );
  }

  final Duration duration;
  final int width;
  final int height;
  final int displayWidth;
  final int displayHeight;

  // Clockwise quarter-turn rotation required to display encoded pixels.
  final int rotationDegrees;
  final double? presentationAspectRatio;
  final int? bitrate;
  final double? frameRate;
}

class VideoFrameRequest {
  const VideoFrameRequest({
    required this.inputPath,
    required this.outputPath,
    required this.position,
    required this.maxWidth,
    required this.maxHeight,
    this.quality = 80,
    this.policy = VideoFramePolicy.nearestSync,
  });

  final String inputPath;
  final String outputPath;
  final Duration position;
  final int maxWidth;
  final int maxHeight;
  final int quality;
  final VideoFramePolicy policy;

  Map<String, dynamic> toMap() => {
    'inputPath': inputPath,
    'outputPath': outputPath,
    'positionMs': position.inMilliseconds,
    'maxWidth': maxWidth,
    'maxHeight': maxHeight,
    'quality': quality,
    'policy': policy.name,
  };
}

class VideoFrameResult {
  const VideoFrameResult({
    required this.outputPath,
    required this.width,
    required this.height,
  });

  factory VideoFrameResult.fromMap(
    Map<dynamic, dynamic> map, {
    required String expectedOutputPath,
    required int maxWidth,
    required int maxHeight,
  }) {
    final outputPath = map['outputPath'];
    final width = map['width'];
    final height = map['height'];
    if (outputPath is! String || width is! num || height is! num) {
      throw const FormatException('Frame result is missing required values');
    }
    final parsedWidth = width.toInt();
    final parsedHeight = height.toInt();
    if (_normalizedPath(outputPath) != _normalizedPath(expectedOutputPath)) {
      throw const FormatException('Frame result has an unexpected output path');
    }
    if (parsedWidth <= 0 ||
        parsedHeight <= 0 ||
        parsedWidth > maxWidth ||
        parsedHeight > maxHeight) {
      throw const FormatException('Frame result has invalid dimensions');
    }
    return VideoFrameResult(
      outputPath: outputPath,
      width: parsedWidth,
      height: parsedHeight,
    );
  }

  final String outputPath;
  final int width;
  final int height;
}

class VideoFrameExtractionResult {
  const VideoFrameExtractionResult({
    required this.videoInfo,
    required this.frames,
  });

  factory VideoFrameExtractionResult.fromMap(
    Map<dynamic, dynamic> map, {
    required List<String> expectedOutputPaths,
    required int maxWidth,
    required int maxHeight,
  }) {
    final frameMaps = map['frames'];
    final videoInfo = map['videoInfo'];
    if (frameMaps is! List<dynamic> ||
        frameMaps.length != expectedOutputPaths.length ||
        videoInfo is! Map<dynamic, dynamic>) {
      throw const FormatException(
        'Frame extraction returned an invalid result',
      );
    }
    return VideoFrameExtractionResult(
      videoInfo: NativeVideoInfo.fromMap(videoInfo),
      frames: [
        for (var index = 0; index < frameMaps.length; index++)
          VideoFrameResult.fromMap(
            frameMaps[index] as Map<dynamic, dynamic>,
            expectedOutputPath: expectedOutputPaths[index],
            maxWidth: maxWidth,
            maxHeight: maxHeight,
          ),
      ],
    );
  }

  final NativeVideoInfo videoInfo;
  final List<VideoFrameResult> frames;
}

class VideoTimelineRequest {
  const VideoTimelineRequest({
    required this.requestId,
    required this.inputPath,
    required this.outputPaths,
    required this.positions,
    required this.maxWidth,
    required this.maxHeight,
    this.quality = 70,
    this.policy = VideoFramePolicy.nearestSync,
  });

  final String requestId;
  final String inputPath;
  final List<String> outputPaths;
  final List<Duration> positions;
  final int maxWidth;
  final int maxHeight;
  final int quality;
  final VideoFramePolicy policy;

  Map<String, dynamic> toMap() => {
    'requestId': requestId,
    'inputPath': inputPath,
    'outputPaths': outputPaths,
    'positionsMs': positions
        .map((position) => position.inMilliseconds)
        .toList(),
    'maxWidth': maxWidth,
    'maxHeight': maxHeight,
    'quality': quality,
    'policy': policy.name,
  };
}

enum SlideshowItemType { photo, video }

class SlideshowMotion {
  const SlideshowMotion({
    required this.startScale,
    required this.endScale,
    required this.startOffset,
    required this.endOffset,
    this.hold,
  });

  final double startScale;
  final double endScale;
  final Offset startOffset;
  final Offset endOffset;
  final Duration? hold;

  Map<String, dynamic> toMap() => {
    'startScale': startScale,
    'endScale': endScale,
    'startX': startOffset.dx,
    'startY': startOffset.dy,
    'endX': endOffset.dx,
    'endY': endOffset.dy,
    'holdMs': ?hold?.inMilliseconds,
  };
}

class SlideshowItem {
  const SlideshowItem.photo({
    required this.path,
    required Duration this.duration,
    required SlideshowMotion this.motion,
    this.useViewerFraming = false,
    this.backgroundPath,
  }) : type = SlideshowItemType.photo,
       isMuted = false,
       maxDuration = null,
       scale = null,
       displayAspect = null;

  const SlideshowItem.video({
    required this.path,
    this.isMuted = false,
    this.maxDuration,
    this.useViewerFraming = false,
    this.scale,
    this.displayAspect,
  }) : type = SlideshowItemType.video,
       duration = null,
       motion = null,
       backgroundPath = null;

  final SlideshowItemType type;
  final String path;
  final Duration? duration;
  final SlideshowMotion? motion;
  final bool isMuted;
  final Duration? maxDuration;

  final bool useViewerFraming;
  final String? backgroundPath;
  final double? scale;
  final double? displayAspect;

  Map<String, dynamic> toMap() => {
    'type': type.name,
    'path': path,
    'durationMs': ?duration?.inMilliseconds,
    ...?motion?.toMap(),
    'isMuted': isMuted,
    'maxDurationMs': ?maxDuration?.inMilliseconds,
    if (useViewerFraming) 'useViewerFraming': true,
    'backgroundPath': ?backgroundPath,
    'scale': ?scale,
    'displayAspect': ?displayAspect,
  };
}

class SlideshowMusic {
  const SlideshowMusic({
    required this.path,
    required this.fadeIn,
    required this.fadeOut,
    required this.duckedVolume,
    required this.duckFade,
  });

  final String path;
  final Duration fadeIn;
  final Duration fadeOut;
  final double duckedVolume;
  final Duration duckFade;

  Map<String, dynamic> toMap() => {
    'path': path,
    'fadeInMs': fadeIn.inMilliseconds,
    'fadeOutMs': fadeOut.inMilliseconds,
    'duckedVolume': duckedVolume,
    'duckFadeMs': duckFade.inMilliseconds,
  };
}

class SlideshowOpening {
  const SlideshowOpening({
    required this.path,
    required this.hold,
    required this.fade,
    this.subtitlePath,
    this.titleOpacity,
    this.subtitleOpacity,
    this.arrivalOffsetY,
  });

  final String path;
  final Duration hold;
  final Duration fade;
  final String? subtitlePath;
  final List<double>? titleOpacity;
  final List<double>? subtitleOpacity;
  final double? arrivalOffsetY;

  Map<String, dynamic> toMap() => {
    'path': path,
    'holdMs': hold.inMilliseconds,
    'fadeMs': fade.inMilliseconds,
    'subtitlePath': ?subtitlePath,
    'titleOpacity': ?titleOpacity,
    'subtitleOpacity': ?subtitleOpacity,
    'arrivalOffsetY': ?arrivalOffsetY,
  };
}

class SlideshowExportRequest {
  const SlideshowExportRequest({
    required this.outputPath,
    required this.width,
    required this.height,
    required this.frameRate,
    required this.crossfade,
    required this.videoBitrate,
    required this.items,
    this.music,
    this.opening,
    this.endingPath,
  });

  final String outputPath;
  final int width;
  final int height;
  final int frameRate;
  final Duration crossfade;
  final int videoBitrate;
  final List<SlideshowItem> items;
  final SlideshowMusic? music;
  final SlideshowOpening? opening;
  final String? endingPath;

  Map<String, dynamic> toMap() => {
    'outputPath': outputPath,
    'width': width,
    'height': height,
    'frameRate': frameRate,
    'crossfadeMs': crossfade.inMilliseconds,
    'videoBitrate': videoBitrate,
    'items': items.map((item) => item.toMap()).toList(),
    'music': ?music?.toMap(),
    'opening': ?opening?.toMap(),
    'endingPath': ?endingPath,
  };
}

class VideoFrameStreamRequest {
  const VideoFrameStreamRequest({
    required this.outputPath,
    required this.width,
    required this.height,
    required this.frameRate,
    required this.bitrate,
  });

  final String outputPath;
  final int width;
  final int height;
  final int frameRate;
  final int bitrate;

  Map<String, dynamic> toMap() => {
    'outputPath': outputPath,
    'width': width,
    'height': height,
    'frameRate': frameRate,
    'bitrate': bitrate,
  };
}

class VideoFrameStream {
  VideoFrameStream._(this.request);

  final VideoFrameStreamRequest request;
  var _isClosed = false;

  Future<void> add(ByteData rgba) async {
    _throwIfClosed();
    final reply = await ServicesBinding.instance.defaultBinaryMessenger.send(
      NativeVideoEditor._framesChannel,
      rgba,
    );
    if (reply != null && reply.lengthInBytes > 0 && reply.getUint8(0) == 1) {
      return;
    }
    final reason = reply == null || reply.lengthInBytes < 2
        ? 'no reply'
        : utf8.decode(Uint8List.sublistView(reply, 1));
    throw NativeVideoEditorException('Failed to add video frame: $reason');
  }

  Future<String> finish() async {
    _throwIfClosed();
    _isClosed = true;
    final result = await NativeVideoEditor._invokeMap(
      'finishFrameStream',
      const <String, dynamic>{},
      operation: 'finish frame stream',
    );
    if (result['outputPath'] is! String) {
      throw const FormatException('Frame stream returned an invalid result');
    }
    return request.outputPath;
  }

  Future<void> cancel() async {
    if (_isClosed) return;
    _isClosed = true;
    await NativeVideoEditor._invokeVoid(
      'cancelFrameStream',
      null,
      operation: 'cancel frame stream',
    );
  }

  void _throwIfClosed() {
    if (_isClosed) {
      throw NativeVideoEditorException('The video frame stream is closed');
    }
  }
}

class NativeVideoEditor {
  static const MethodChannel _channel = MethodChannel('native_video_editor');
  static const EventChannel _progressChannel = EventChannel(
    'native_video_editor/progress',
  );
  static const _framesChannel = 'native_video_editor/frames';

  static Future<void> renderSlideshowPhotoEnd({
    required SlideshowItem photo,
    required String outputPath,
    required int width,
    required int height,
    required int frameRate,
  }) {
    if (photo.type != SlideshowItemType.photo) {
      throw ArgumentError('A photo is required');
    }
    _ensureInputPathExists(photo.path);
    _ensureOutputDirectoryExists(outputPath);
    _validateOutputPath(inputPath: photo.path, outputPath: outputPath);
    _validateSlideshowPlacement(photo, outputPath);
    return _invokeVoid('renderSlideshowPhotoEnd', {
      'photo': photo.toMap(),
      'outputPath': outputPath,
      'width': width,
      'height': height,
      'frameRate': frameRate,
    }, operation: 'render slideshow photo end');
  }

  static Future<VideoFrameStream> openFrameStream(
    VideoFrameStreamRequest request,
  ) async {
    if (request.width <= 0 ||
        request.height <= 0 ||
        request.width.isOdd ||
        request.height.isOdd) {
      throw ArgumentError('width and height must be positive even numbers');
    }
    if (request.frameRate < 1 || request.frameRate > 60) {
      throw RangeError.range(request.frameRate, 1, 60, 'frameRate');
    }
    if (request.bitrate <= 0) {
      throw ArgumentError.value(request.bitrate, 'bitrate', 'is not positive');
    }
    _ensureOutputDirectoryExists(request.outputPath);
    await _invokeVoid(
      'openFrameStream',
      request.toMap(),
      operation: 'open frame stream',
    );
    return VideoFrameStream._(request);
  }

  static Future<VideoEditResult> processVideo({
    required String inputPath,
    required String outputPath,
    Duration? trimStart,
    Duration? trimEnd,
    int? rotateDegrees,
    Rect? cropRect,
    double speed = 1.0,
    void Function(double progress)? onProgress,
  }) async {
    _ensureInputPathExists(inputPath);
    _validateOutputPath(inputPath: inputPath, outputPath: outputPath);
    _ensureOutputDirectoryExists(outputPath);
    if ((trimStart == null) != (trimEnd == null)) {
      throw ArgumentError('trimStart and trimEnd must be provided together');
    }
    if (trimStart != null && (trimStart.isNegative || trimStart >= trimEnd!)) {
      throw ArgumentError(
        'trimStart must be non-negative and earlier than trimEnd',
      );
    }
    if (rotateDegrees != null && rotateDegrees != 0) {
      _validateRotationDegrees(rotateDegrees);
    }
    if (!speed.isFinite || speed <= 0) {
      throw ArgumentError.value(speed, 'speed');
    }
    if (cropRect != null &&
        (!cropRect.left.isFinite ||
            !cropRect.top.isFinite ||
            !cropRect.width.isFinite ||
            !cropRect.height.isFinite ||
            cropRect.left < 0 ||
            cropRect.top < 0 ||
            cropRect.width < 1 ||
            cropRect.height < 1 ||
            cropRect.left != cropRect.left.truncateToDouble() ||
            cropRect.top != cropRect.top.truncateToDouble() ||
            cropRect.width != cropRect.width.truncateToDouble() ||
            cropRect.height != cropRect.height.truncateToDouble())) {
      throw ArgumentError('cropRect must contain positive whole pixels');
    }

    final params = <String, dynamic>{
      'inputPath': inputPath,
      'outputPath': outputPath,
      if (trimStart != null) ...{
        'trimStartMs': trimStart.inMilliseconds,
        'trimEndMs': trimEnd!.inMilliseconds,
      },
      'rotateDegrees': ?rotateDegrees,
      'speed': speed,
      if (cropRect != null) ...{
        'cropX': cropRect.left.toInt(),
        'cropY': cropRect.top.toInt(),
        'cropWidth': cropRect.width.toInt(),
        'cropHeight': cropRect.height.toInt(),
      },
    };
    final progressSubscription = onProgress == null
        ? null
        : _progressChannel.receiveBroadcastStream().listen((dynamic event) {
            if (event is num) onProgress(event.toDouble());
          }, onError: (_) {});
    try {
      final result = await _invokeMap(
        'processVideo',
        params,
        operation: 'process video',
      );
      final resultOutputPath = result['outputPath'];
      final isReEncoded = result['isReEncoded'];
      if (resultOutputPath is! String ||
          isReEncoded is! bool ||
          _normalizedPath(resultOutputPath) != _normalizedPath(outputPath)) {
        throw const FormatException(
          'Video processing returned an invalid result',
        );
      }
      return VideoEditResult(
        outputPath: resultOutputPath,
        isReEncoded: isReEncoded,
      );
    } finally {
      await progressSubscription?.cancel();
    }
  }

  static Future<String> exportSlideshow(
    SlideshowExportRequest request, {
    void Function(double progress)? onProgress,
  }) async {
    _validateSlideshowRequest(request);
    final progressSubscription = onProgress == null
        ? null
        : _progressChannel.receiveBroadcastStream().listen((dynamic event) {
            if (event is num) onProgress(event.toDouble());
          }, onError: (_) {});
    try {
      final result = await _invokeMap(
        'exportSlideshow',
        request.toMap(),
        operation: 'export slideshow',
      );
      final outputPath = result['outputPath'];
      if (outputPath is! String ||
          _normalizedPath(outputPath) != _normalizedPath(request.outputPath)) {
        throw const FormatException(
          'Slideshow export returned an invalid result',
        );
      }
      return outputPath;
    } finally {
      await progressSubscription?.cancel();
    }
  }

  static Future<VideoFrameExtractionResult> extractFrame(
    VideoFrameRequest request,
  ) async {
    _validateFrameRequest(request);
    final result = await _invokeMap(
      'extractFrame',
      request.toMap(),
      operation: 'extract video frame',
    );
    return VideoFrameExtractionResult.fromMap(
      result,
      expectedOutputPaths: [request.outputPath],
      maxWidth: request.maxWidth,
      maxHeight: request.maxHeight,
    );
  }

  static Future<VideoFrameExtractionResult> extractTimeline(
    VideoTimelineRequest request,
  ) async {
    _ensureInputPathExists(request.inputPath);
    if (request.requestId.isEmpty) {
      throw ArgumentError.value(request.requestId, 'requestId', 'is empty');
    }
    if (request.positions.isEmpty) {
      throw ArgumentError.value(request.positions, 'positions', 'is empty');
    }
    if (request.positions.length != request.outputPaths.length) {
      throw ArgumentError('positions and outputPaths must have equal lengths');
    }
    _validateFrameOptions(
      maxWidth: request.maxWidth,
      maxHeight: request.maxHeight,
      quality: request.quality,
    );
    final outputPaths = <String>{};
    for (var index = 0; index < request.positions.length; index++) {
      if (request.positions[index].isNegative) {
        throw ArgumentError.value(
          request.positions[index],
          'positions[$index]',
          'is negative',
        );
      }
      _validateOutputPath(
        inputPath: request.inputPath,
        outputPath: request.outputPaths[index],
      );
      final absoluteOutputPath = _normalizedPath(request.outputPaths[index]);
      if (!outputPaths.add(absoluteOutputPath)) {
        throw ArgumentError.value(
          request.outputPaths[index],
          'outputPaths[$index]',
          'is duplicated',
        );
      }
      _ensureOutputDirectoryExists(request.outputPaths[index]);
    }

    final result = await _invokeMap(
      'extractTimeline',
      request.toMap(),
      operation: 'extract video timeline',
    );
    return VideoFrameExtractionResult.fromMap(
      result,
      expectedOutputPaths: request.outputPaths,
      maxWidth: request.maxWidth,
      maxHeight: request.maxHeight,
    );
  }

  static Future<void> cancelFrameExtraction(String requestId) async {
    if (requestId.isEmpty) return;
    await _invokeVoid('cancelFrameExtraction', {
      'requestId': requestId,
    }, operation: 'cancel frame extraction');
  }

  static Future<NativeVideoInfo> inspectVideo(
    String videoPath, {
    bool includePresentationAspect = false,
  }) async {
    _ensureInputPathExists(videoPath);
    final result = await _invokeMap('getVideoInfo', {
      'videoPath': videoPath,
      if (includePresentationAspect) 'includePresentationAspect': true,
    }, operation: 'inspect video');
    return NativeVideoInfo.fromMap(result);
  }

  static Future<void> cancelProcessing() async {
    await _invokeVoid('cancelProcessing', null, operation: 'cancel processing');
  }

  static Future<Map<dynamic, dynamic>> _invokeMap(
    String method,
    Map<String, dynamic> arguments, {
    required String operation,
  }) async {
    try {
      final result = await _channel.invokeMethod<Map<dynamic, dynamic>>(
        method,
        arguments,
      );
      if (result == null) {
        throw NativeVideoEditorException('Failed to $operation: no result');
      }
      return result;
    } on PlatformException catch (error) {
      throw _platformException(operation, error);
    }
  }

  static Future<void> _invokeVoid(
    String method,
    Map<String, dynamic>? arguments, {
    required String operation,
  }) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on PlatformException catch (error) {
      throw _platformException(operation, error);
    }
  }

  static NativeVideoEditorException _platformException(
    String operation,
    PlatformException error,
  ) => NativeVideoEditorException(
    'Failed to $operation: ${error.message}',
    code: error.code,
    details: error.details,
    cause: error,
  );

  static void _ensureInputPathExists(String inputPath) {
    if (!File(inputPath).existsSync()) {
      throw ArgumentError('Input file does not exist: $inputPath');
    }
  }

  static void _validateFrameRequest(VideoFrameRequest request) {
    _ensureInputPathExists(request.inputPath);
    if (request.position.isNegative) {
      throw ArgumentError.value(request.position, 'position', 'is negative');
    }
    _validateOutputPath(
      inputPath: request.inputPath,
      outputPath: request.outputPath,
    );
    _ensureOutputDirectoryExists(request.outputPath);
    _validateFrameOptions(
      maxWidth: request.maxWidth,
      maxHeight: request.maxHeight,
      quality: request.quality,
    );
  }

  static void _validateFrameOptions({
    required int maxWidth,
    required int maxHeight,
    required int quality,
  }) {
    if (maxWidth <= 0 || maxHeight <= 0) {
      throw ArgumentError('maxWidth and maxHeight must both be positive');
    }
    if (quality < 1 || quality > 100) {
      throw RangeError.range(quality, 1, 100, 'quality');
    }
  }

  static void _ensureOutputDirectoryExists(String outputPath) {
    final parent = File(outputPath).parent;
    if (!parent.existsSync()) {
      throw ArgumentError('Output directory does not exist: ${parent.path}');
    }
  }

  static void _validateOutputPath({
    required String inputPath,
    required String outputPath,
  }) {
    if (_normalizedPath(inputPath) == _normalizedPath(outputPath)) {
      throw ArgumentError('Output path must differ from the input path');
    }
  }

  static void _validateSlideshowPlacement(
    SlideshowItem item,
    String outputPath,
  ) {
    if (item.backgroundPath case final path?) {
      _ensureInputPathExists(path);
      _validateOutputPath(inputPath: path, outputPath: outputPath);
    }
    if (item.scale case final scale?) {
      if (!scale.isFinite || scale <= 0) {
        throw ArgumentError('Video scale must be finite and positive');
      }
    }
    if (item.displayAspect case final aspect?) {
      if (!aspect.isFinite || aspect <= 0) {
        throw ArgumentError('Video display aspect must be finite and positive');
      }
    }
    if (item.motion?.hold?.isNegative ?? false) {
      throw ArgumentError('Photo motion hold must not be negative');
    }
  }

  static void _validateSlideshowRequest(SlideshowExportRequest request) {
    if (request.items.isEmpty) {
      throw ArgumentError.value(request.items, 'items', 'is empty');
    }
    if (request.width <= 0 ||
        request.height <= 0 ||
        request.width.isOdd ||
        request.height.isOdd) {
      throw ArgumentError('width and height must be positive even numbers');
    }
    if (request.frameRate < 1 || request.frameRate > 60) {
      throw RangeError.range(request.frameRate, 1, 60, 'frameRate');
    }
    if (request.crossfade.isNegative) {
      throw ArgumentError.value(request.crossfade, 'crossfade', 'is negative');
    }
    if (request.videoBitrate <= 0) {
      throw ArgumentError.value(
        request.videoBitrate,
        'videoBitrate',
        'must be positive',
      );
    }
    _ensureOutputDirectoryExists(request.outputPath);
    for (final item in request.items) {
      _ensureInputPathExists(item.path);
      _validateOutputPath(inputPath: item.path, outputPath: request.outputPath);
      _validateSlideshowPlacement(item, request.outputPath);
      if (item.type == SlideshowItemType.photo) {
        final duration = item.duration!;
        final motion = item.motion!;
        if (duration <= Duration.zero || request.crossfade > duration) {
          throw ArgumentError('Photo durations must exceed the crossfade');
        }
        final values = [
          motion.startScale,
          motion.endScale,
          motion.startOffset.dx,
          motion.startOffset.dy,
          motion.endOffset.dx,
          motion.endOffset.dy,
        ];
        if (values.any((value) => !value.isFinite) ||
            motion.startScale <= 0 ||
            motion.endScale <= 0) {
          throw ArgumentError('Photo motion must use finite positive scales');
        }
      }
      final maxDuration = item.maxDuration;
      if (maxDuration != null &&
          (maxDuration <= Duration.zero || request.crossfade > maxDuration)) {
        throw ArgumentError('Video clips must exceed the crossfade');
      }
    }
    if (request.endingPath case final String endingPath) {
      if (request.items.last.type != SlideshowItemType.photo) {
        throw ArgumentError('A slideshow ending requires a final photo');
      }
      _ensureInputPathExists(endingPath);
      _validateOutputPath(
        inputPath: endingPath,
        outputPath: request.outputPath,
      );
    }
    final music = request.music;
    if (music != null) {
      _ensureInputPathExists(music.path);
      _validateOutputPath(
        inputPath: music.path,
        outputPath: request.outputPath,
      );
      if (music.fadeIn.isNegative ||
          music.fadeOut.isNegative ||
          music.duckFade.isNegative) {
        throw ArgumentError('Music fades must not be negative');
      }
      if (!(music.duckedVolume >= 0 && music.duckedVolume <= 1)) {
        throw ArgumentError('Ducked music volume must be between 0 and 1');
      }
    }
  }

  static void _validateRotationDegrees(int degrees) {
    if (degrees != 90 && degrees != 180 && degrees != 270) {
      throw ArgumentError('Rotation degrees must be 90, 180, or 270');
    }
  }
}
