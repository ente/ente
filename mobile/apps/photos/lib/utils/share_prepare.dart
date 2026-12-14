import "dart:async";
import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:native_video_editor/native_video_editor.dart";
import "package:path/path.dart";
import "package:path_provider/path_provider.dart";
import "package:photos/models/ffmpeg/ffprobe_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/download/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/ffmpeg_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/share_api.dart" as share_api;
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/sharing/share_prepare_dialog.dart";
import "package:photos/utils/dialog_util.dart";
import "package:photos/utils/ffprobe_util.dart";
import "package:share_plus/share_plus.dart";
import "package:uuid/uuid.dart";

final _logger = Logger("SharePrepare");

const _shareCleanDirName = "share_clean";
const _shareCleanMaxAge = Duration(hours: 1);
const _fullSizeJpegQuality = 92;
const _smallerPhotoMaxLongEdge = 2048;
const _smallerPhotoQuality = 85;
const _smallerVideoMaxHeight = 720;
const _smallerVideoBitrate = 2000000;

Future<void> cleanupStaleShareCleanBatches() async {
  try {
    final tempDir = await getTemporaryDirectory();
    final cleanRoot = Directory(join(tempDir.path, _shareCleanDirName));
    if (!await cleanRoot.exists()) return;
    final cutoff = DateTime.now().subtract(_shareCleanMaxAge);
    await for (final entity in cleanRoot.list()) {
      try {
        final stat = await entity.stat();
        if (stat.modified.isBefore(cutoff)) {
          await entity.delete(recursive: true);
        }
      } catch (e, s) {
        _logger.warning(
          "Failed to delete stale share batch ${entity.path}",
          e,
          s,
        );
      }
    }
  } catch (e, s) {
    _logger.warning("Failed to clean stale share batches", e, s);
  }
}

Future<String?> resolveOriginalFilePath(EnteFile file) async {
  final fetchedFile = await getFile(file, isOrigin: true);
  final path = fetchedFile?.path;
  if (path == null && file.localID != null && file.isUploaded) {
    _logger.warning(
      "path was null for $file with localID: ${file.localID}. Getting file from server now",
    );
    final remoteFile = await getFileFromServer(file);
    return remoteFile?.path;
  }
  return path;
}

Future<void> sharePrepared(
  BuildContext context,
  List<EnteFile> files, {
  required ShareMode mode,
  required Rect shareOriginRect,
}) async {
  if (files.isEmpty) return;
  final navigator = Navigator.of(context);
  await cleanupStaleShareCleanBatches();
  final Directory batchDir;
  try {
    batchDir = await _createBatchDir();
  } catch (e, s) {
    _logger.severe("failed to create share batch directory ($mode)", e, s);
    if (!context.mounted) return;
    await showGenericErrorDialog(context: context, error: e);
    return;
  }
  if (!context.mounted) {
    await _deleteDirQuietly(batchDir);
    return;
  }

  final session = _SharePrepareSession(
    context: context,
    navigator: navigator,
    batchDir: batchDir,
    mode: mode,
    total: files.length,
  );
  final result = await session.prepareAll(files);
  if (result.cancelled || !context.mounted) {
    await _deleteDirQuietly(batchDir);
    return;
  }

  await _finishPreparedShare(
    context,
    batchDir: batchDir,
    preparedPaths: result.preparedPaths,
    failedCount: result.failedCount,
    mode: mode,
    shareOriginRect: shareOriginRect,
  );
}

class _SharePrepareSession {
  _SharePrepareSession({
    required BuildContext context,
    required NavigatorState navigator,
    required Directory batchDir,
    required ShareMode mode,
    required int total,
  }) : _context = context,
       _navigator = navigator,
       _batchDir = batchDir,
       _mode = mode,
       _total = total;

  final BuildContext _context;
  final NavigatorState _navigator;
  final Directory _batchDir;
  final ShareMode _mode;
  final int _total;
  final _progress = ValueNotifier<int>(0);
  final _status = ValueNotifier<String?>(null);
  var _cancelled = false;
  FfmpegJob? _activeFfmpegJob;
  var _activeNativeExport = false;
  var _photoIndex = 0;
  var _videoIndex = 0;
  DialogRoute<void>? _progressRoute;

  Future<({List<String> preparedPaths, int failedCount, bool cancelled})>
  prepareAll(List<EnteFile> files) async {
    _showProgressDialog();
    final preparedPaths = <String>[];
    var failedCount = 0;

    try {
      for (var i = 0; i < files.length; i++) {
        if (_cancelled) break;
        final outputPath = await _prepareFile(files[i], i);
        if (_cancelled) break;
        if (outputPath != null) {
          preparedPaths.add(outputPath);
        } else {
          failedCount++;
        }
        _progress.value = i + 1;
      }
    } finally {
      await _closeProgressDialog();
      _progress.dispose();
      _status.dispose();
    }

    return (
      preparedPaths: preparedPaths,
      failedCount: failedCount,
      cancelled: _cancelled,
    );
  }

  void _showProgressDialog() {
    final title = _mode == ShareMode.withoutMetadata
        ? pendingTranslation("Removing metadata")
        : pendingTranslation("Making smaller copies");
    final route = DialogRoute<void>(
      context: _context,
      barrierDismissible: false,
      barrierColor: _context.componentColors.specialScrim,
      builder: (_) => SharePrepareDialog(
        title: title,
        doneListenable: _progress,
        statusListenable: _status,
        total: _total,
        onCancel: _cancel,
      ),
    );
    _progressRoute = route;
    unawaited(_navigator.push(route));
  }

  Future<void> _closeProgressDialog() async {
    final route = _progressRoute;
    if (route == null) return;
    if (_navigator.mounted && route.isActive) {
      _navigator.removeRoute(route);
    }
    await route.completed;
  }

  void _cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _activeFfmpegJob?.cancel().ignore();
    if (_activeNativeExport) {
      NativeVideoEditor.cancelProcessing().ignore();
    }
    final route = _progressRoute;
    if (_navigator.mounted && route != null && route.isActive) {
      _navigator.removeRoute(route);
    }
  }

  void _showFfmpegFallbackToast() {
    if (flagService.internalUser && _context.mounted) {
      showShortToast(
        _context,
        pendingTranslation("Switching to FFmpeg fallback"),
      );
    }
  }

  Future<String?> _prepareFile(EnteFile file, int index) async {
    try {
      final inputPath = await _resolveInputPath(file, index);
      if (_cancelled || inputPath == null) return null;

      return switch (file.fileType) {
        FileType.image || FileType.livePhoto => await _preparePhoto(inputPath),
        FileType.video => await _prepareVideo(file, inputPath),
        FileType.other => _logUnsupportedFileType(file),
      };
    } catch (e, s) {
      if (!_cancelled) {
        _logger.warning(
          "share($_mode): failed to prepare file $index/$_total",
          e,
          s,
        );
      }
      return null;
    } finally {
      _status.value = null;
    }
  }

  String? _logUnsupportedFileType(EnteFile file) {
    _logger.warning("share($_mode): unsupported file type ${file.fileType}");
    return null;
  }

  Future<String?> _resolveInputPath(EnteFile file, int index) async {
    if (file.isRemoteOnlyFile) {
      _status.value = pendingTranslation("Downloading original");
    }
    try {
      final inputPath = await resolveOriginalFilePath(file);
      if (_cancelled) return null;
      if (inputPath == null) {
        _logger.warning("share($_mode): unable to resolve file $index/$_total");
      }
      return inputPath;
    } finally {
      _status.value = null;
    }
  }

  Future<String?> _preparePhoto(String inputPath) async {
    _photoIndex++;
    final stripExt = _mode == ShareMode.withoutMetadata
        ? await _detectSupportedImageExtension(inputPath)
        : null;
    if (_cancelled) return null;

    if (stripExt != null) {
      final outputPath = join(_batchDir.path, "Photo $_photoIndex$stripExt");
      await share_api.stripImageMetadata(
        inputPath: inputPath,
        outputPath: outputPath,
      );
      return outputPath;
    }

    final isSmaller = _mode == ShareMode.smaller;
    final outputPath = join(_batchDir.path, "Photo $_photoIndex.jpg");
    await share_api.convertToJpeg(
      inputPath: inputPath,
      outputPath: outputPath,
      maxLongEdge: isSmaller ? _smallerPhotoMaxLongEdge : null,
      quality: isSmaller ? _smallerPhotoQuality : _fullSizeJpegQuality,
    );
    return outputPath;
  }

  Future<String?> _prepareVideo(EnteFile file, String inputPath) async {
    _videoIndex++;
    if (_mode == ShareMode.withoutMetadata) {
      final ext = await _detectSupportedVideoExtension(inputPath, file.title);
      if (_cancelled) return null;
      if (ext == null) {
        _logger.warning(
          "share(withoutMetadata): unsupported video container for $inputPath",
        );
        return null;
      }
      return _remuxAndVerifyVideo(
        inputPath: inputPath,
        outputPath: join(_batchDir.path, "Video $_videoIndex$ext"),
      );
    }

    _status.value = pendingTranslation(
      "Converting video. This may take a while.",
    );
    return _prepareSmallerVideo(
      inputPath: inputPath,
      outputPath: join(_batchDir.path, "Video $_videoIndex.mp4"),
    );
  }

  Future<String?> _prepareSmallerVideo({
    required String inputPath,
    required String outputPath,
  }) async {
    if (Platform.isAndroid) {
      final encodedPath = join(_batchDir.path, "_encoded_$_videoIndex.mp4");
      try {
        final encoded = await _encodeSmallerVideoNative(
          inputPath: inputPath,
          outputPath: encodedPath,
        );
        if (_cancelled) return null;
        if (encoded) {
          final remuxed = await _remuxAndVerifyVideo(
            inputPath: encodedPath,
            outputPath: outputPath,
          );
          if (_cancelled || remuxed != null) return remuxed;
          _logger.warning(
            "Native smaller video remux/verification failed, attempting FFmpeg fallback",
          );
          _showFfmpegFallbackToast();
        }
      } finally {
        await _deleteFileQuietly(encodedPath);
      }
    }

    var verified = false;
    try {
      final encoded = await _encodeSmallerVideoWithFfmpeg(
        inputPath: inputPath,
        outputPath: outputPath,
      );
      if (_cancelled || !encoded) return null;
      if (!await _verifyVideoMetadata(outputPath)) return null;
      verified = true;
      return outputPath;
    } finally {
      if (!verified) {
        await _deleteFileQuietly(outputPath);
      }
    }
  }

  Future<bool> _encodeSmallerVideoNative({
    required String inputPath,
    required String outputPath,
  }) async {
    _activeNativeExport = true;
    try {
      await NativeVideoEditor.processVideo(
        inputPath: inputPath,
        outputPath: outputPath,
        maxHeight: _smallerVideoMaxHeight,
        videoBitrate: _smallerVideoBitrate,
      );
      return await _isNonEmptyFile(outputPath);
    } catch (error, stackTrace) {
      if (_cancelled) return false;
      if (error is NativeVideoEditorException) {
        _logger.warning(
          "Native smaller video export failed, attempting FFmpeg fallback "
          "(code=${error.code}, details=${error.details})",
          error,
        );
      } else {
        _logger.warning(
          "Native smaller video export failed, attempting FFmpeg fallback",
          error,
          stackTrace,
        );
      }
      await _deleteFileQuietly(outputPath);
      _showFfmpegFallbackToast();
      return false;
    } finally {
      _activeNativeExport = false;
    }
  }

  Future<bool> _encodeSmallerVideoWithFfmpeg({
    required String inputPath,
    required String outputPath,
  }) async {
    final info = await FfmpegService.instance.getVideoInfo(inputPath);
    if (_cancelled || info.isEmpty) return false;
    final props = FFProbeProps.parseData(info);
    final videoData = _firstVideoStream(props.propData);
    if (videoData == null) return false;

    final colorTransfer = videoData["color_transfer"]?.toString().toLowerCase();
    final isHDR =
        colorTransfer == "smpte2084" || colorTransfer == "arib-std-b67";
    final applyFPS = (double.tryParse(props.fps ?? "") ?? 100) > 30;

    final videoFilters = <String>[
      "scale='if(lt(iw,ih),min(720,iw),-2)':'if(lt(iw,ih),-2,min(720,ih))'",
      if (applyFPS) "fps=30",
      if (isHDR) ...[
        "zscale=transfer=linear",
        "tonemap=tonemap=hable:desat=0",
        "zscale=primaries=709:transfer=709:matrix=709",
      ],
      "format=yuv420p",
    ];

    final command = <String>[
      "-y",
      "-i",
      inputPath,
      "-map",
      "0:V:0",
      "-map",
      "0:a?",
      "-vf",
      videoFilters.join(","),
      "-c:v",
      "libx264",
      "-maxrate",
      "2000k",
      "-bufsize",
      "4000k",
      "-c:a",
      "aac",
      "-b:a",
      "128k",
      "-map_metadata",
      "-1",
      "-map_chapters",
      "-1",
      "-metadata:s",
      "encoder=",
      "-fflags",
      "+bitexact",
      outputPath,
    ];

    if (!await _runFfmpeg(command)) return false;
    return _isNonEmptyFile(outputPath);
  }

  Future<String?> _remuxAndVerifyVideo({
    required String inputPath,
    required String outputPath,
  }) async {
    final command = <String>[
      "-y",
      "-i",
      inputPath,
      "-map",
      "0:V:0",
      "-map",
      "0:a?",
      "-c",
      "copy",
      "-map_metadata",
      "-1",
      "-map_chapters",
      "-1",
      "-metadata:s",
      "encoder=",
      "-fflags",
      "+bitexact",
      outputPath,
    ];

    var verified = false;
    try {
      if (!await _runFfmpeg(command)) return null;
      if (!await _isNonEmptyFile(outputPath)) return null;
      if (!await _verifyVideoMetadata(outputPath)) return null;
      verified = true;
      return outputPath;
    } finally {
      if (!verified) {
        await _deleteFileQuietly(outputPath);
      }
    }
  }

  Future<bool> _verifyVideoMetadata(String path) async {
    final probed = await FfmpegService.instance.getVideoInfo(path);
    if (_cancelled) return false;
    final violations = FFProbeUtil.metadataViolations(probed);
    if (violations.isNotEmpty) {
      _logger.warning(
        "Stripped video failed ffprobe metadata check: ${violations.join(', ')}",
      );
      return false;
    }
    return true;
  }

  Future<bool> _runFfmpeg(List<String> command) async {
    final job = FfmpegService.instance.start(command);
    _activeFfmpegJob = job;
    try {
      final result = await job.completed;
      return !_cancelled && result.isSuccess;
    } finally {
      _activeFfmpegJob = null;
    }
  }
}

Future<void> _finishPreparedShare(
  BuildContext context, {
  required Directory batchDir,
  required List<String> preparedPaths,
  required int failedCount,
  required ShareMode mode,
  required Rect shareOriginRect,
}) async {
  if (preparedPaths.isEmpty) {
    await _deleteDirQuietly(batchDir);
    if (!context.mounted) return;
    await showErrorDialog(
      context,
      pendingTranslation("Couldn't prepare files to share"),
      pendingTranslation("None of the selected files could be prepared."),
    );
    return;
  }

  if (failedCount > 0) {
    final shouldShare = await _confirmPartialShare(
      context,
      okCount: preparedPaths.length,
      failedCount: failedCount,
    );
    if (!shouldShare) {
      await _deleteDirQuietly(batchDir);
      return;
    }
  }

  if (!context.mounted) {
    await _deleteDirQuietly(batchDir);
    return;
  }
  try {
    await SharePlus.instance.share(
      ShareParams(
        files: preparedPaths.map(XFile.new).toList(),
        sharePositionOrigin: shareOriginRect,
      ),
    );
  } catch (e, s) {
    _logger.severe("failed to complete prepared share ($mode)", e, s);
    await _deleteDirQuietly(batchDir);
    if (!context.mounted) return;
    await showGenericErrorDialog(context: context, error: e);
  }
}

Future<bool> _confirmPartialShare(
  BuildContext context, {
  required int okCount,
  required int failedCount,
}) async {
  if (!context.mounted) return false;
  final title = failedCount == 1
      ? pendingTranslation("1 file couldn't be prepared")
      : pendingTranslation(
          "{failed} files couldn't be prepared",
        ).replaceAll("{failed}", "$failedCount");
  final body = okCount == 1
      ? pendingTranslation("Share the file that is ready?")
      : pendingTranslation(
          "Share the {ok} files that are ready?",
        ).replaceAll("{ok}", "$okCount");
  final shareLabel = okCount == 1
      ? pendingTranslation("Share 1 file")
      : pendingTranslation("Share {ok} files").replaceAll("{ok}", "$okCount");
  final choice = await showChoiceDialog(
    context,
    title: title,
    body: body,
    firstButtonLabel: shareLabel,
    secondButtonLabel: context.strings.cancel,
    firstButtonType: ButtonType.primary,
  );
  return choice?.action == ButtonAction.first;
}

Map<dynamic, dynamic>? _firstVideoStream(Map<dynamic, dynamic>? propData) {
  final streams = propData?["streams"];
  if (streams is! List) return null;
  for (final stream in streams) {
    if (stream is Map && stream["type"] == "video") {
      return stream;
    }
  }
  return null;
}

Future<Directory> _createBatchDir() async {
  final tempDir = await getTemporaryDirectory();
  final batchDir = Directory(
    join(tempDir.path, _shareCleanDirName, const Uuid().v4()),
  );
  await batchDir.create(recursive: true);
  return batchDir;
}

Future<String?> _detectSupportedImageExtension(String path) async {
  final header = await _readFileHeader(path, 12);
  if (header.length >= 2 && header[0] == 0xFF && header[1] == 0xD8) {
    return ".jpg";
  }
  if (header.length >= 8 &&
      header[0] == 0x89 &&
      header[1] == 0x50 &&
      header[2] == 0x4E &&
      header[3] == 0x47 &&
      header[4] == 0x0D &&
      header[5] == 0x0A &&
      header[6] == 0x1A &&
      header[7] == 0x0A) {
    return ".png";
  }
  if (header.length >= 12 &&
      header[0] == 0x52 &&
      header[1] == 0x49 &&
      header[2] == 0x46 &&
      header[3] == 0x46 &&
      header[8] == 0x57 &&
      header[9] == 0x45 &&
      header[10] == 0x42 &&
      header[11] == 0x50) {
    return ".webp";
  }
  return null;
}

Future<String?> _detectSupportedVideoExtension(
  String path,
  String? title,
) async {
  final header = await _readFileHeader(path, 12);
  if (header.length >= 8) {
    final atom = String.fromCharCodes(header.sublist(4, 8));
    if (atom == "ftyp" && header.length >= 12) {
      final brand = String.fromCharCodes(header.sublist(8, 12));
      if (brand == "qt  ") return ".mov";
      const imageBrands = {
        "heic",
        "heix",
        "hevc",
        "hevx",
        "heim",
        "heis",
        "avif",
        "avis",
        "mif1",
        "msf1",
        "jxl ",
      };
      return imageBrands.contains(brand) ? null : ".mp4";
    }
    const legacyMovAtoms = {"moov", "mdat", "free", "wide", "skip", "pnot"};
    if (legacyMovAtoms.contains(atom)) {
      for (final candidate in [extension(path), extension(title ?? "")]) {
        final lower = candidate.toLowerCase();
        if (lower == ".mov") return ".mov";
        if (lower == ".mp4") return ".mp4";
      }
    }
  }
  return null;
}

Future<List<int>> _readFileHeader(String path, int maxBytes) async {
  final raf = await File(path).open();
  try {
    return await raf.read(maxBytes);
  } finally {
    await raf.close();
  }
}

Future<bool> _isNonEmptyFile(String path) async {
  final file = File(path);
  return await file.exists() && await file.length() > 0;
}

Future<void> _deleteFileQuietly(String path) async {
  try {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {}
}

Future<void> _deleteDirQuietly(Directory dir) async {
  try {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  } catch (_) {}
}
