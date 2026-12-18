import "dart:async";
import "dart:convert";
import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:path/path.dart";
import "package:path_provider/path_provider.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/models/file/extensions/file_props.dart";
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
const _dialogShowDelay = Duration(milliseconds: 150);

enum ShareDownloadSource { ente, iCloud }

final class ResolvedOriginalFile {
  const ResolvedOriginalFile({
    required this.path,
    this.isTemporaryOriginCopy = false,
  });

  final String path;
  final bool isTemporaryOriginCopy;
}

abstract interface class ShareIosAssetHandle {
  Future<bool> isLocallyAvailable();
  Future<String?> getLocalOriginPath();
  Future<String?> loadFromICloud({
    required void Function(double progress) onProgress,
    required bool Function() isCancelled,
  });
}

final class _PhotoManagerIosAssetHandle implements ShareIosAssetHandle {
  const _PhotoManagerIosAssetHandle(this._asset);

  final AssetEntity _asset;

  @override
  Future<bool> isLocallyAvailable() =>
      _asset.isLocallyAvailable(isOrigin: true);

  @override
  Future<String?> getLocalOriginPath() async => (await _asset.originFile)?.path;

  @override
  Future<String?> loadFromICloud({
    required void Function(double progress) onProgress,
    required bool Function() isCancelled,
  }) async {
    final progressHandler = PMProgressHandler();
    StreamSubscription<PMProgressState>? subscription;
    subscription = progressHandler.stream.listen((state) {
      if (isCancelled()) return;
      if (state.state == PMRequestState.loading) {
        onProgress(state.progress.clamp(0.0, 1.0));
      }
    });
    try {
      final file = await _asset.loadFile(
        isOrigin: true,
        progressHandler: progressHandler,
      );
      return file?.path;
    } finally {
      await subscription.cancel();
    }
  }
}

final class ShareOriginalFileDeps {
  const ShareOriginalFileDeps({
    this.isIOS,
    this.isFileCached,
    this.getFileFromServer,
    this.getFile,
    this.getIosAsset,
  });

  final bool? isIOS;
  final Future<bool> Function(EnteFile file)? isFileCached;
  final Future<File?> Function(
    EnteFile file, {
    void Function(int received, int total)? onDownloadProgress,
  })?
  getFileFromServer;
  final Future<File?> Function(EnteFile file, {bool isOrigin})? getFile;
  final Future<ShareIosAssetHandle?> Function(EnteFile file)? getIosAsset;
}

class ShareProgressTracker {
  ShareProgressTracker({required this.total, required this.hasMetadataStep});

  final int total;
  final bool hasMetadataStep;
  double _maxBatchProgress = 0.0;
  bool _currentItemDownloaded = false;
  int _done = 0;

  SharePrepareProgress startItem(int done) {
    _currentItemDownloaded = false;
    _done = done;
    return SharePrepareProgress(
      phase: SharePreparePhase.preparing,
      done: done,
      total: total,
      progress: total > 1 ? _maxBatchProgress : null,
    );
  }

  SharePrepareProgress downloading(
    ShareDownloadSource source,
    double? fraction,
  ) {
    _currentItemDownloaded = true;
    final phase = source == ShareDownloadSource.iCloud
        ? SharePreparePhase.downloadingFromICloud
        : SharePreparePhase.downloading;
    final clamped = fraction?.clamp(0.0, 1.0);
    final itemPercent = clamped != null ? (clamped * 100).round() : null;
    final double? bar;
    if (total <= 1) {
      bar = clamped;
    } else {
      final weight = hasMetadataStep ? 0.8 : 1.0;
      final raw = ((_done + (clamped ?? 0.0) * weight) / total).clamp(0.0, 1.0);
      if (raw > _maxBatchProgress) _maxBatchProgress = raw;
      bar = _maxBatchProgress;
    }
    return SharePrepareProgress(
      phase: phase,
      done: _done,
      total: total,
      progress: bar,
      itemPercent: itemPercent,
    );
  }

  SharePrepareProgress removingMetadata({double? fraction}) {
    final clamped = fraction?.clamp(0.0, 1.0);
    final itemPercent = clamped != null ? (clamped * 100).round() : null;
    final double? bar;
    if (total <= 1) {
      bar = clamped;
    } else {
      final slice = _currentItemDownloaded
          ? 0.8 + (clamped ?? 0.0) * 0.2
          : (clamped ?? 0.0);
      final raw = ((_done + slice) / total).clamp(0.0, 1.0);
      if (raw > _maxBatchProgress) _maxBatchProgress = raw;
      bar = _maxBatchProgress;
    }
    return SharePrepareProgress(
      phase: SharePreparePhase.removingMetadata,
      done: _done,
      total: total,
      progress: bar,
      itemPercent: itemPercent,
    );
  }

  SharePrepareProgress finishItem(int done) {
    _done = done;
    _currentItemDownloaded = false;
    if (total > 1) {
      final raw = (done / total).clamp(0.0, 1.0);
      if (raw > _maxBatchProgress) _maxBatchProgress = raw;
    }
    return SharePrepareProgress(
      phase: hasMetadataStep
          ? SharePreparePhase.removingMetadata
          : SharePreparePhase.preparing,
      done: done,
      total: total,
      progress: total > 1 ? _maxBatchProgress : null,
    );
  }
}

Future<List<String>> videoMetadataViolationsForFile(String path) async {
  final probed = await FfmpegService.instance.probeRaw(path);
  return share_api.videoMetadataViolations(probeJson: jsonEncode(probed));
}

Future<List<String>> videoStripFfmpegCommand({
  required String inputPath,
  required String outputPath,
}) => share_api.videoStripFfmpegArgs(
  inputPath: inputPath,
  outputPath: outputPath,
);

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

Future<ShareIosAssetHandle?> _defaultGetIosAsset(EnteFile file) async {
  final asset = await file.getAsset;
  if (asset == null || asset.isTrashed || !(await asset.exists)) {
    return null;
  }
  return _PhotoManagerIosAssetHandle(asset);
}

Future<ResolvedOriginalFile?> resolveOriginalFile(
  EnteFile file, {
  void Function(ShareDownloadSource source, double? progress)?
  onDownloadProgress,
  bool Function()? isCancelled,
  @visibleForTesting ShareOriginalFileDeps? deps,
}) async {
  final isIOS = deps?.isIOS ?? Platform.isIOS;
  final checkCached = deps?.isFileCached ?? isFileCached;
  final fetchFromServer =
      deps?.getFileFromServer ??
      (
        EnteFile f, {
        void Function(int received, int total)? onDownloadProgress,
      }) => getFileFromServer(f, onDownloadProgress: onDownloadProgress);
  final fetchLocalOrServer =
      deps?.getFile ??
      (EnteFile f, {bool isOrigin = false}) => getFile(f, isOrigin: isOrigin);
  final fetchIosAsset = deps?.getIosAsset ?? _defaultGetIosAsset;

  Future<ResolvedOriginalFile?> resolveFromEnte() async {
    try {
      if (isCancelled?.call() ?? false) return null;
      final cached = await checkCached(file);
      if (isCancelled?.call() ?? false) return null;
      if (!cached) {
        onDownloadProgress?.call(ShareDownloadSource.ente, null);
      }
      final remoteFile = await fetchFromServer(
        file,
        onDownloadProgress: (received, total) {
          if (isCancelled?.call() ?? false) return;
          final effectiveTotal = total > 0 ? total : (file.fileSize ?? 0);
          if (received > 0 && effectiveTotal > 0) {
            onDownloadProgress?.call(
              ShareDownloadSource.ente,
              (received / effectiveTotal).clamp(0.0, 1.0),
            );
          }
        },
      );
      if (remoteFile == null) return null;
      return ResolvedOriginalFile(path: remoteFile.path);
    } catch (e, s) {
      if (!(isCancelled?.call() ?? false)) {
        _logger.warning("Failed to download file from Ente for sharing", e, s);
      }
      return null;
    }
  }

  if (file.isRemoteOnlyFile) {
    return resolveFromEnte();
  }

  if (isIOS &&
      file.localID != null &&
      !file.isSharedMediaToAppSandbox &&
      !file.isDeviceTrash) {
    ShareIosAssetHandle? asset;
    try {
      asset = await fetchIosAsset(file);
    } catch (e, s) {
      _logger.warning("Failed to resolve iOS asset for sharing", e, s);
    }
    if (isCancelled?.call() ?? false) return null;
    if (asset == null) {
      return file.isUploaded ? resolveFromEnte() : null;
    }

    var locallyAvailable = false;
    try {
      locallyAvailable = await asset.isLocallyAvailable();
    } catch (e, s) {
      _logger.warning("Failed to check local availability for iOS asset", e, s);
    }
    if (isCancelled?.call() ?? false) return null;
    if (locallyAvailable) {
      String? path;
      try {
        path = await asset.getLocalOriginPath();
      } catch (e, s) {
        _logger.warning("Failed to read local origin for iOS asset", e, s);
      }
      if (isCancelled?.call() ?? false) return null;
      if (path != null) {
        return ResolvedOriginalFile(path: path, isTemporaryOriginCopy: true);
      }
      return file.isUploaded ? resolveFromEnte() : null;
    }

    if (file.isUploaded) {
      final fromEnte = await resolveFromEnte();
      if (fromEnte != null) return fromEnte;
      if (isCancelled?.call() ?? false) return null;
    }

    onDownloadProgress?.call(ShareDownloadSource.iCloud, null);
    String? iCloudPath;
    try {
      iCloudPath = await asset.loadFromICloud(
        onProgress: (progress) {
          if (!(isCancelled?.call() ?? false)) {
            onDownloadProgress?.call(ShareDownloadSource.iCloud, progress);
          }
        },
        isCancelled: isCancelled ?? () => false,
      );
    } catch (e, s) {
      _logger.warning("Failed to download iOS asset from iCloud", e, s);
    }
    if (iCloudPath != null) {
      return ResolvedOriginalFile(
        path: iCloudPath,
        isTemporaryOriginCopy: true,
      );
    }
    return null;
  }

  final fetchedFile = await fetchLocalOrServer(file, isOrigin: true);
  if (isCancelled?.call() ?? false) return null;
  final path = fetchedFile?.path;
  if (path == null && file.localID != null && file.isUploaded) {
    _logger.warning(
      "path was null for $file with localID: ${file.localID}. Getting file from server now",
    );
    return resolveFromEnte();
  }
  return path != null ? ResolvedOriginalFile(path: path) : null;
}

Future<({List<String> paths, bool cancelled})> prepareOriginalFilesForShare(
  BuildContext context,
  List<EnteFile> files,
) async {
  if (files.isEmpty) {
    return (paths: const <String>[], cancelled: false);
  }
  final session = _SharePrepareSession(
    context: context,
    navigator: Navigator.of(context),
    total: files.length,
    hasMetadataStep: false,
  );
  return session.prepareOriginalFiles(files);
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
    hasMetadataStep: true,
  );
  final result = await session.prepareWithoutMetadata(files);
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
    required int total,
    required bool hasMetadataStep,
    Directory? batchDir,
  }) : _context = context,
       _navigator = navigator,
       _batchDir = batchDir,
       _total = total,
       _tracker = ShareProgressTracker(
         total: total,
         hasMetadataStep: hasMetadataStep,
       ),
       _progressNotifier = ValueNotifier(
         SharePrepareProgress(
           phase: SharePreparePhase.preparing,
           done: 0,
           total: total,
           progress: total > 1 ? 0.0 : null,
         ),
       );

  final BuildContext _context;
  final NavigatorState _navigator;
  final Directory? _batchDir;
  final int _total;
  final ShareProgressTracker _tracker;
  final ValueNotifier<SharePrepareProgress> _progressNotifier;
  var _cancelled = false;
  FfmpegJob? _activeFfmpegJob;
  var _photoIndex = 0;
  var _videoIndex = 0;
  Timer? _showTimer;
  DialogRoute<void>? _progressRoute;

  Future<({List<String> paths, bool cancelled})> prepareOriginalFiles(
    List<EnteFile> files,
  ) async {
    _scheduleProgressDialog();
    final collected = <ResolvedOriginalFile>[];
    try {
      for (var i = 0; i < files.length; i++) {
        if (_cancelled) break;
        _progressNotifier.value = _tracker.startItem(i);
        ResolvedOriginalFile? resolved;
        try {
          resolved = await resolveOriginalFile(
            files[i],
            onDownloadProgress: (source, fraction) {
              if (!_cancelled) {
                _progressNotifier.value = _tracker.downloading(
                  source,
                  fraction,
                );
              }
            },
            isCancelled: () => _cancelled,
          );
        } catch (e, s) {
          if (!_cancelled) {
            _logger.warning(
              "share failed to resolve file $i/${files.length}",
              e,
              s,
            );
          }
        }
        if (_cancelled) {
          if (resolved != null && resolved.isTemporaryOriginCopy) {
            await _deleteFileQuietly(resolved.path);
          }
          break;
        }
        if (resolved == null) {
          _logger.warning(
            "share missing local path for file $i/${files.length} "
            "(remoteOnly: ${files[i].isRemoteOnlyFile})",
          );
        } else {
          collected.add(resolved);
        }
        _progressNotifier.value = _tracker.finishItem(i + 1);
      }
      if (_cancelled) {
        for (final item in collected) {
          if (item.isTemporaryOriginCopy) {
            await _deleteFileQuietly(item.path);
          }
        }
        return (paths: const <String>[], cancelled: true);
      }
      return (
        paths: collected.map((item) => item.path).toList(),
        cancelled: false,
      );
    } finally {
      await _closeProgressDialog();
      _progressNotifier.dispose();
    }
  }

  Future<({List<String> preparedPaths, int failedCount, bool cancelled})>
  prepareWithoutMetadata(List<EnteFile> files) async {
    _scheduleProgressDialog();
    final preparedPaths = <String>[];
    var failedCount = 0;

    try {
      for (var i = 0; i < files.length; i++) {
        if (_cancelled) break;
        _progressNotifier.value = _tracker.startItem(i);
        final outputPath = await _prepareFile(files[i], i);
        if (_cancelled) break;
        if (outputPath != null) {
          preparedPaths.add(outputPath);
        } else {
          failedCount++;
        }
        _progressNotifier.value = _tracker.finishItem(i + 1);
      }
    } finally {
      await _closeProgressDialog();
      _progressNotifier.dispose();
    }

    return (
      preparedPaths: preparedPaths,
      failedCount: failedCount,
      cancelled: _cancelled,
    );
  }

  void _scheduleProgressDialog() {
    _showTimer = Timer(_dialogShowDelay, _pushProgressDialog);
  }

  void _pushProgressDialog() {
    if (_cancelled || !_context.mounted || !_navigator.mounted) return;
    final route = DialogRoute<void>(
      context: _context,
      barrierDismissible: false,
      barrierColor: _context.componentColors.specialScrim,
      builder: (_) => SharePrepareDialog(
        progressListenable: _progressNotifier,
        onCancel: _cancel,
      ),
    );
    _progressRoute = route;
    unawaited(_navigator.push(route));
  }

  Future<void> _closeProgressDialog() async {
    _showTimer?.cancel();
    _showTimer = null;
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
    _showTimer?.cancel();
    _showTimer = null;
    _activeFfmpegJob?.cancel().ignore();
    final route = _progressRoute;
    if (_navigator.mounted && route != null && route.isActive) {
      _navigator.removeRoute(route);
    }
  }

  Future<String?> _prepareFile(EnteFile file, int index) async {
    try {
      final resolved = await resolveOriginalFile(
        file,
        onDownloadProgress: (source, fraction) {
          if (!_cancelled) {
            _progressNotifier.value = _tracker.downloading(source, fraction);
          }
        },
        isCancelled: () => _cancelled,
      );
      if (_cancelled || resolved == null) {
        if (resolved != null && resolved.isTemporaryOriginCopy) {
          await _deleteFileQuietly(resolved.path);
        }
        if (!_cancelled && resolved == null) {
          _logger.warning(
            "share(withoutMetadata): unable to resolve file $index/$_total",
          );
        }
        return null;
      }

      try {
        if (_cancelled) return null;
        _progressNotifier.value = _tracker.removingMetadata();
        return switch (file.fileType) {
          FileType.image ||
          FileType.livePhoto => await _preparePhoto(resolved.path),
          FileType.video => await _prepareVideo(file, resolved.path),
          FileType.other => _logUnsupportedFileType(file),
        };
      } finally {
        if (resolved.isTemporaryOriginCopy) {
          await _deleteFileQuietly(resolved.path);
        }
      }
    } catch (e, s) {
      if (!_cancelled) {
        _logger.warning(
          "share(withoutMetadata): failed to prepare file $index/$_total",
          e,
          s,
        );
      }
      return null;
    }
  }

  String? _logUnsupportedFileType(EnteFile file) {
    _logger.warning(
      "share(withoutMetadata): unsupported file type ${file.fileType}",
    );
    return null;
  }

  Future<String?> _preparePhoto(String inputPath) async {
    _photoIndex++;
    final outputPath = await share_api.preparePhotoWithoutMetadata(
      inputPath: inputPath,
      outputDir: _batchDir!.path,
      stem: "Photo $_photoIndex",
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
      outputPath: join(_batchDir!.path, "Video $_videoIndex$ext"),
      duration: (file.duration ?? 0) > 0
          ? Duration(seconds: file.duration!)
          : null,
    );
  }

  Future<String?> _remuxAndVerifyVideo({
    required String inputPath,
    required String outputPath,
    required Duration? duration,
  }) async {
    final command = await videoStripFfmpegCommand(
      inputPath: inputPath,
      outputPath: outputPath,
    );
    if (_cancelled) return null;

    var verified = false;
    try {
      final ok = await _runFfmpeg(
        command,
        onProgress: duration == null
            ? null
            : (time) {
                if (_cancelled) return;
                final fraction = (time.inMicroseconds / duration.inMicroseconds)
                    .clamp(0.0, 1.0);
                _progressNotifier.value = _tracker.removingMetadata(
                  fraction: fraction,
                );
              },
      );
      if (!ok) return null;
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

  Future<bool> _runFfmpeg(
    List<String> command, {
    void Function(Duration)? onProgress,
  }) async {
    final job = FfmpegService.instance.start(command, onProgress: onProgress);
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
