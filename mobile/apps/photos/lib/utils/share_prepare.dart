import "dart:async";
import "dart:convert";
import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:logging/logging.dart";
import "package:path/path.dart";
import "package:path_provider/path_provider.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/download/file.dart";
import "package:photos/services/ffmpeg_service.dart";
import "package:photos/src/rust/api/share_api.dart" as share_api;
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/sharing/share_prepare_dialog.dart";
import "package:photos/utils/dialog_util.dart";
import "package:share_plus/share_plus.dart";
import "package:uuid/uuid.dart";

final _logger = Logger("SharePrepare");

const _shareCleanDirName = "share_clean";
const _shareCleanMaxAge = Duration(hours: 1);
const _fullSizeJpegQuality = 92;

Future<List<String>> videoMetadataViolationsForFile(String path) async {
  final probed = await FfmpegService.instance.probeRaw(path);
  return share_api.videoMetadataViolations(probeJson: jsonEncode(probed));
}

List<String> videoStripFfmpegCommand({
  required String inputPath,
  required String outputPath,
}) => <String>[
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

Future<void> shareWithoutMetadata(
  BuildContext context,
  List<EnteFile> files, {
  required Rect shareOriginRect,
}) async {
  if (files.isEmpty) return;
  final navigator = Navigator.of(context);
  await cleanupStaleShareCleanBatches();
  final Directory batchDir;
  try {
    batchDir = await _createBatchDir();
  } catch (e, s) {
    _logger.severe("failed to create share batch directory", e, s);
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
    shareOriginRect: shareOriginRect,
  );
}

class _SharePrepareSession {
  _SharePrepareSession({
    required BuildContext context,
    required NavigatorState navigator,
    required Directory batchDir,
    required int total,
  }) : _context = context,
       _navigator = navigator,
       _batchDir = batchDir,
       _total = total;

  final BuildContext _context;
  final NavigatorState _navigator;
  final Directory _batchDir;
  final int _total;
  final _progress = ValueNotifier<int>(0);
  final _status = ValueNotifier<String?>(null);
  var _cancelled = false;
  FfmpegJob? _activeFfmpegJob;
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
    final route = DialogRoute<void>(
      context: _context,
      barrierDismissible: false,
      barrierColor: _context.componentColors.specialScrim,
      builder: (_) => SharePrepareDialog(
        title: pendingTranslation("Removing metadata"),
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
    final route = _progressRoute;
    if (_navigator.mounted && route != null && route.isActive) {
      _navigator.removeRoute(route);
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
          "share(withoutMetadata): failed to prepare file $index/$_total",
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
    _logger.warning(
      "share(withoutMetadata): unsupported file type ${file.fileType}",
    );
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
        _logger.warning(
          "share(withoutMetadata): unable to resolve file $index/$_total",
        );
      }
      return inputPath;
    } finally {
      _status.value = null;
    }
  }

  Future<String?> _preparePhoto(String inputPath) async {
    _photoIndex++;
    final outputPath = await share_api.preparePhotoWithoutMetadata(
      inputPath: inputPath,
      outputDir: _batchDir.path,
      stem: "Photo $_photoIndex",
      jpegQuality: _fullSizeJpegQuality,
    );
    if (_cancelled) return null;
    return outputPath;
  }

  Future<String?> _prepareVideo(EnteFile file, String inputPath) async {
    _videoIndex++;
    final ext = await share_api.detectVideoContainerExtension(
      inputPath: inputPath,
      title: file.title,
    );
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

  Future<String?> _remuxAndVerifyVideo({
    required String inputPath,
    required String outputPath,
  }) async {
    final command = videoStripFfmpegCommand(
      inputPath: inputPath,
      outputPath: outputPath,
    );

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
    final violations = await videoMetadataViolationsForFile(path);
    if (_cancelled) return false;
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
    _logger.severe("failed to complete prepared share", e, s);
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

Future<Directory> _createBatchDir() async {
  final tempDir = await getTemporaryDirectory();
  final batchDir = Directory(
    join(tempDir.path, _shareCleanDirName, const Uuid().v4()),
  );
  await batchDir.create(recursive: true);
  return batchDir;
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
