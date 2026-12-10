import "dart:convert";
import "dart:io";
import "dart:math";
import "dart:typed_data";
import "dart:ui";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:logging/logging.dart";
import "package:native_video_editor/native_video_editor.dart";
import "package:photos/core/configuration.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/memories/memory_music_track.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/services/memories/memory_music_service.dart";
import "package:photos/services/memories/memory_video_ending.dart";
import "package:photos/services/memories/memory_video_opening.dart";
import "package:photos/services/remote_assets_service.dart";
import "package:photos/src/rust/api/memories_api.dart";
import "package:photos/src/rust/api/metadata_api.dart";
import "package:photos/utils/device_info.dart";
import "package:photos/utils/image_util.dart";
import "package:uuid/uuid.dart";

typedef SlideshowExport =
    Future<String> Function(
      SlideshowExportRequest request, {
      void Function(double progress)? onProgress,
    });

class MemoryVideoExportException implements Exception {
  final String message;

  const MemoryVideoExportException(this.message);

  @override
  String toString() => "MemoryVideoExportException: $message";
}

class MemoryVideoExportCancelled implements Exception {
  const MemoryVideoExportCancelled();

  @override
  String toString() => "MemoryVideoExportCancelled";
}

class MemoryVideoExporter {
  static const frameWidth = 1080;
  static const frameHeight = 1920;
  static const frameRate = 30;
  static const photoDuration = Duration(seconds: 5);
  static const videoClipDuration = Duration(seconds: 8);
  static const crossfade = Duration(milliseconds: 600);
  static const musicFadeIn = Duration(milliseconds: 900);
  static const musicFadeOut = Duration(milliseconds: 1500);
  static const musicDuckedVolume = 0.25;
  static const musicDuckFade = Duration(milliseconds: 500);
  static const _defaultVideoBitrate = 4_500_000;
  static const _photoTransitionBitrate = 7_500_000;
  static const _nearScale = 1.15;
  static const _farScale = 1.05;
  static const _maxPanFraction = 0.0125;
  static const _downloadProgressShare = 0.2;
  static const _endingProgressShare = 0.35;
  static const _resolveConcurrency = 3;
  static const _maxFileNameBytes = 120;
  static final _unsafeFileNameCharacters = RegExp(r'[\\/:*?"<>|\x00-\x1F]');

  static final _logger = Logger("MemoryVideoExporter");

  final Future<File?> Function(EnteFile file) _resolveFile;
  final Future<File?> Function(EnteFile file) _resolveFileFromServer;
  final Future<Uint8List?> Function(EnteFile file) _resolveThumbnail;
  final Future<Uint8List?> Function(EnteFile file) _resolveThumbnailFromServer;
  final Future<File> Function(MemoryMusicTrack track) _resolveMusic;
  final SlideshowExport _export;
  final Future<void> Function() _cancelExport;
  final String Function() _outputDirectory;
  final Random _random;
  Future<void>? _cancellation;

  MemoryVideoExporter({
    Future<File?> Function(EnteFile file)? resolveFile,
    Future<File?> Function(EnteFile file)? resolveFileFromServer,
    Future<Uint8List?> Function(EnteFile file)? resolveThumbnail,
    Future<Uint8List?> Function(EnteFile file)? resolveThumbnailFromServer,
    Future<File> Function(MemoryMusicTrack track)? resolveMusic,
    SlideshowExport? export,
    Future<void> Function()? cancelExport,
    String Function()? outputDirectory,
    Random? random,
  }) : _resolveFile = resolveFile ?? getFile,
       _resolveFileFromServer = resolveFileFromServer ?? getFileFromServer,
       _resolveThumbnail = resolveThumbnail ?? getThumbnail,
       _resolveThumbnailFromServer =
           resolveThumbnailFromServer ?? getThumbnailFromServer,
       _resolveMusic = resolveMusic ?? _cachedMusicFile,
       _export = export ?? NativeVideoEditor.exportSlideshow,
       _cancelExport = cancelExport ?? NativeVideoEditor.cancelProcessing,
       _outputDirectory =
           outputDirectory ?? Configuration.instance.getTempDirectory,
       _random = random ?? Random();

  static Future<File> _cachedMusicFile(MemoryMusicTrack track) {
    return RemoteAssetsService.instance.getAsset(
      track.url,
      cacheFileName: memoryMusicCacheFileName(track.url),
    );
  }

  Future<File> export({
    required List<EnteFile> files,
    required MemoryMusicTrack? musicTrack,
    required bool muteVideos,
    String? title,
    MemoryVideoOpening? opening,
    MemoryVideoEnding? ending,
    void Function(double progress)? onProgress,
  }) async {
    if (files.isEmpty) {
      throw const MemoryVideoExportException("No memory items to export");
    }
    final scratchFiles = <File>[];
    final outputDirectory = Directory(
      "${_outputDirectory()}memory-${const Uuid().v4()}",
    );
    var isExported = false;
    try {
      await outputDirectory.create(recursive: true);
      final video = await _render(
        files: files,
        musicTrack: musicTrack,
        muteVideos: muteVideos,
        opening: opening,
        ending: ending,
        outputPath: "${outputDirectory.path}/${_videoFileName(title)}",
        scratchFiles: scratchFiles,
        onProgress: onProgress,
      );
      isExported = true;
      return video;
    } on MemoryVideoExportCancelled {
      _logger.info("Memory video export cancelled");
      rethrow;
    } catch (e, s) {
      _logger.severe("Failed to export memory video", e, s);
      rethrow;
    } finally {
      for (final file in scratchFiles) {
        await deleteFileSystemEntityIfPresent(file);
      }
      if (!isExported) {
        await deleteFileSystemEntityIfPresent(outputDirectory, recursive: true);
      }
    }
  }

  Future<void> cancel() => _cancellation ??= _cancelExport();

  void _throwIfCancelled() {
    if (_cancellation != null) throw const MemoryVideoExportCancelled();
  }

  static String _videoFileName(String? title) {
    final cleaned = (title ?? "")
        .replaceAll(_unsafeFileNameCharacters, " ")
        .replaceAll(RegExp(r"\s+"), " ")
        .replaceFirst(RegExp(r"^[.\s]+"), "");
    final name = StringBuffer();
    var byteCount = 0;
    for (final rune in cleaned.runes) {
      byteCount += utf8.encode(String.fromCharCode(rune)).length;
      if (byteCount > _maxFileNameBytes) break;
      name.writeCharCode(rune);
    }
    final stem = name.toString().trim();
    return "${stem.isEmpty ? "memory" : stem}.mp4";
  }

  Future<File> _render({
    required List<EnteFile> files,
    required MemoryMusicTrack? musicTrack,
    required bool muteVideos,
    required MemoryVideoOpening? opening,
    required MemoryVideoEnding? ending,
    required String outputPath,
    required List<File> scratchFiles,
    void Function(double progress)? onProgress,
  }) async {
    final resolvedFiles = <File>[];
    var resolvedCount = 0;
    for (var start = 0; start < files.length; start += _resolveConcurrency) {
      _throwIfCancelled();
      final end = min(start + _resolveConcurrency, files.length);
      resolvedFiles.addAll(
        await Future.wait([
          for (var index = start; index < end; index++)
            _resolveItem(files[index], scratchFiles).then((resolved) {
              if (resolved == null) {
                throw MemoryVideoExportException(
                  "Could not load ${files[index].tag}",
                );
              }
              resolvedCount++;
              onProgress?.call(
                _downloadProgressShare * resolvedCount / files.length,
              );
              return resolved;
            }),
        ]),
      );
    }
    final items = <SlideshowItem>[];
    for (var index = 0; index < files.length; index++) {
      final file = files[index];
      final resolved = resolvedFiles[index];
      items.add(
        file.fileType == FileType.video
            ? SlideshowItem.video(
                path: resolved.path,
                isMuted: muteVideos,
                maxDuration: videoClipDuration,
              )
            : SlideshowItem.photo(
                path: resolved.path,
                duration: photoDuration,
                motion: _motionFor(index),
              ),
      );
    }
    SlideshowMusic? music;
    if (musicTrack != null) {
      final musicFile = await _resolveMusic(musicTrack);
      music = SlideshowMusic(
        path: musicFile.path,
        fadeIn: musicFadeIn,
        fadeOut: musicFadeOut,
        duckedVolume: musicDuckedVolume,
        duckFade: musicDuckFade,
      );
    }
    SlideshowOpening? openingOverlay;
    if (opening != null) {
      _throwIfCancelled();
      try {
        final firstFile = files.first;
        final timestamp = firstFile.creationTime;
        final plan = planMemoryVideoOpening(
          firstPhotoDurationMs: items.first.duration?.inMilliseconds,
          dateTime: firstFile.pubMagicMetadata?.dateTime,
          creationTime: timestamp,
          utcOffsetSeconds: _utcOffsetSeconds(timestamp),
        );
        if (plan != null) {
          final frame = File("${File(outputPath).parent.path}/opening.png");
          scratchFiles.add(frame);
          await opening.writeTo(
            frame,
            width: frameWidth,
            height: frameHeight,
            captureDayMicros: plan.captureDayMicros?.toInt(),
          );
          openingOverlay = SlideshowOpening(
            path: frame.path,
            hold: Duration(milliseconds: plan.holdMs),
            fade: Duration(milliseconds: plan.fadeMs),
          );
        }
      } on MemoryVideoExportCancelled {
        rethrow;
      } catch (error, stackTrace) {
        _logger.warning(
          "Could not render memory opening overlay",
          error,
          stackTrace,
        );
      }
    }
    String? endingPath;
    var exportStart = _downloadProgressShare;
    if (ending != null) {
      try {
        _throwIfCancelled();
        final photoIndices = await selectMemoryVideoEndCardPhotos(
          photoSlots: [
            for (final item in items) item.type == SlideshowItemType.photo,
          ],
        );
        _throwIfCancelled();
        if (photoIndices != null) {
          final directory = File(outputPath).parent.path;
          final hero = File("$directory/ending-hero.png");
          final clip = File("$directory/.ending.mp4");
          scratchFiles.addAll([hero, clip]);
          await NativeVideoEditor.renderSlideshowPhotoEnd(
            photo: items.last,
            outputPath: hero.path,
            width: frameWidth,
            height: frameHeight,
            frameRate: frameRate,
          );
          _throwIfCancelled();
          await ending.writeTo(
            photoIndices: photoIndices,
            photos: {
              for (final index in photoIndices)
                index: index == items.length - 1 ? hero : resolvedFiles[index],
            },
            streamRequest: VideoFrameStreamRequest(
              outputPath: clip.path,
              width: frameWidth,
              height: frameHeight,
              frameRate: frameRate,
              bitrate: _photoTransitionBitrate,
            ),
            photoThumbnail: (index) => _resolveThumbnail(files[index]),
            checkCancellation: _throwIfCancelled,
            onProgress: (progress) {
              exportStart =
                  _downloadProgressShare +
                  (_endingProgressShare - _downloadProgressShare) * progress;
              onProgress?.call(exportStart);
            },
          );
          endingPath = clip.path;
        }
      } catch (error, stackTrace) {
        _throwIfCancelled();
        _logger.warning("Could not render memory end card", error, stackTrace);
      }
    }
    final hasPhotoTransitions =
        items.length > 1 &&
        items.any((item) => item.type == SlideshowItemType.photo);
    final request = SlideshowExportRequest(
      outputPath: outputPath,
      width: frameWidth,
      height: frameHeight,
      frameRate: frameRate,
      crossfade: crossfade,
      videoBitrate: hasPhotoTransitions || endingPath != null
          ? _photoTransitionBitrate
          : _defaultVideoBitrate,
      items: items,
      music: music,
      opening: openingOverlay,
      endingPath: endingPath,
    );
    _throwIfCancelled();
    _logger.info(
      "Exporting memory video with ${items.length} items"
      "${music == null ? "" : " and music"}",
    );
    final String exportedPath;
    try {
      exportedPath = await _export(
        request,
        onProgress: (progress) =>
            onProgress?.call(exportStart + (1 - exportStart) * progress),
      );
    } catch (_) {
      _throwIfCancelled();
      rethrow;
    }
    _throwIfCancelled();
    return File(exportedPath);
  }

  Future<File?> _resolveItem(EnteFile file, List<File> scratchFiles) async {
    final isLocal = file.localID != null;
    final extension = file.displayName.split(".").last.toLowerCase();
    final useThumbnail =
        isRawImageExtension(extension) ||
        (Platform.isAndroid &&
            const {"tif", "tiff", "jp2", "psd"}.contains(extension)) ||
        (const {"heic", "heif"}.contains(extension) &&
            await isAndroidSDKVersionLowerThan(28));
    if (file.fileType == FileType.video || !useThumbnail) {
      final resolved = await _resolveFile(file);
      if (isLocal &&
          file.isUploaded &&
          (resolved == null || !await resolved.exists())) {
        return _resolveFileFromServer(file);
      }
      return resolved;
    }
    Uint8List? thumbnail;
    try {
      thumbnail = await _resolveThumbnail(file);
    } catch (e, s) {
      if (!isLocal || !file.isUploaded) rethrow;
      _logger.warning("Failed to load local thumbnail for ${file.tag}", e, s);
    }
    if (thumbnail == null && isLocal && file.isUploaded) {
      thumbnail = await _resolveThumbnailFromServer(file);
    }
    if (thumbnail == null) return null;
    _logger.info("Using the thumbnail of file ${file.tag}");
    final raster = File("${_outputDirectory()}memory-${const Uuid().v4()}.jpg");
    scratchFiles.add(raster);
    await raster.writeAsBytes(thumbnail, flush: true);
    return raster;
  }

  static int? _utcOffsetSeconds(int? timestamp) {
    if (timestamp == null) return null;
    try {
      return DateTime.fromMicrosecondsSinceEpoch(
        timestamp,
      ).timeZoneOffset.inSeconds;
    } on ArgumentError {
      return null;
    }
  }

  SlideshowMotion _motionFor(int index) {
    final zoomIn = index.isEven;
    return SlideshowMotion(
      startScale: zoomIn ? _farScale : _nearScale,
      endScale: zoomIn ? _nearScale : _farScale,
      startOffset: _randomPan(),
      endOffset: _randomPan(),
    );
  }

  Offset _randomPan() {
    double component() => (_random.nextDouble() - 0.5) * 2 * _maxPanFraction;
    return Offset(component(), component());
  }
}
