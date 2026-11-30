import 'dart:async';
import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:logging/logging.dart';
import "package:native_video_editor/native_video_editor.dart";
import 'package:path/path.dart';
import "package:path_provider/path_provider.dart";
import "package:photo_manager/photo_manager.dart";
import 'package:photos/core/configuration.dart';
import 'package:photos/core/constants.dart';
import "package:photos/models/ffmpeg/ffprobe_props.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/download/file.dart';
import 'package:photos/module/metadata/exif.dart';
import 'package:photos/module/metadata/filename.dart';
import 'package:photos/module/metadata/local_file.dart';
import "package:photos/service_locator.dart";
import "package:photos/services/ffmpeg_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/share_api.dart" as share_api;
import "package:photos/ui/components/buttons/button_widget.dart";
import "package:photos/ui/components/models/button_type.dart";
import "package:photos/ui/notification/toast.dart";
import 'package:photos/utils/dialog_util.dart';
import "package:photos/utils/ffprobe_util.dart";
import 'package:receive_sharing_intent/receive_sharing_intent.dart';
import 'package:share_plus/share_plus.dart';
import "package:uuid/uuid.dart";

final _logger = Logger("ShareUtil");

const _shareCleanDirName = "share_clean";
const _shareCleanMaxAge = Duration(hours: 1);
const _fullSizeJpegMaxLongEdge = 65535;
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

Future<void> share(
  BuildContext context,
  List<EnteFile> files, {
  GlobalKey? shareButtonKey,
  Rect? shareOriginRect,
  ShareMode mode = ShareMode.original,
}) async {
  if (mode != ShareMode.original) {
    await _sharePrepared(
      context,
      files,
      mode: mode,
      shareButtonKey: shareButtonKey,
      shareOriginRect: shareOriginRect,
    );
    return;
  }

  final remoteOnlyFileCount = files
      .where((element) => element.isRemoteOnlyFile)
      .length;
  final dialog = createProgressDialog(
    context,
    "Preparing...",
    isDismissible: remoteOnlyFileCount > 2,
  );
  await dialog.show();
  try {
    final List<Future<String?>> pathFutures = [];
    for (EnteFile file in files) {
      // iOS origin files are faster to share but remain cached until restart;
      // the share API has no completion callback for cleanup.
      pathFutures.add(_resolveOriginalFilePath(file));
    }
    final paths = await Future.wait(pathFutures);
    await dialog.hide();
    final resolvedPaths = <String>[];
    for (var i = 0; i < paths.length; i++) {
      final path = paths[i];
      if (path == null) {
        _logger.warning(
          "share missing local path for file $i/${files.length} "
          "(remoteOnly: ${files[i].isRemoteOnlyFile})",
        );
        continue;
      }
      resolvedPaths.add(path);
    }
    if (resolvedPaths.isEmpty) {
      _logger.severe(
        "share aborted: unable to resolve any files "
        "(requested: ${files.length}, remoteOnly: $remoteOnlyFileCount)",
      );
      throw ArgumentError("No files resolved for system share");
    }
    final xFiles = resolvedPaths.map((path) => XFile(path)).toList();
    if (!context.mounted) return;
    await SharePlus.instance.share(
      ShareParams(
        files: xFiles,
        sharePositionOrigin:
            shareOriginRect ?? shareButtonRect(context, shareButtonKey),
      ),
    );
  } catch (e, s) {
    _logger.severe(
      "failed to complete system share ${files.length} "
      "(remoteOnly: $remoteOnlyFileCount)",
      e,
      s,
    );
    await dialog.hide();
    if (!context.mounted) return;
    await showGenericErrorDialog(context: context, error: e);
  }
}

Future<String?> _resolveOriginalFilePath(EnteFile file) async {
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

Future<void> _sharePrepared(
  BuildContext context,
  List<EnteFile> files, {
  required ShareMode mode,
  GlobalKey? shareButtonKey,
  Rect? shareOriginRect,
}) async {
  if (files.isEmpty) return;
  final originRect =
      shareOriginRect ?? shareButtonRect(context, shareButtonKey);
  final navigator = Navigator.of(context);

  await cleanupStaleShareCleanBatches();
  final tempDir = await getTemporaryDirectory();
  final batchDir = Directory(
    join(tempDir.path, _shareCleanDirName, const Uuid().v4()),
  );
  await batchDir.create(recursive: true);

  final progressNotifier = ValueNotifier<int>(0);
  final statusNotifier = ValueNotifier<String?>(null);
  var cancelled = false;
  FfmpegJob? activeFfmpegJob;
  var activeNativeExport = false;

  void cancelAll() {
    if (cancelled) return;
    cancelled = true;
    final job = activeFfmpegJob;
    if (job != null) {
      unawaited(job.cancel());
    }
    if (activeNativeExport) {
      unawaited(NativeVideoEditor.cancelProcessing());
    }
  }

  late final DialogRoute<void> progressRoute;
  if (!context.mounted) {
    await _deleteDirQuietly(batchDir);
    progressNotifier.dispose();
    statusNotifier.dispose();
    return;
  }
  final dialogTitle = mode == ShareMode.withoutMetadata
      ? pendingTranslation("Removing metadata")
      : pendingTranslation("Making smaller copies");
  progressRoute = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    barrierColor: context.componentColors.specialScrim,
    builder: (_) => _SharePrepareDialog(
      title: dialogTitle,
      doneListenable: progressNotifier,
      statusListenable: statusNotifier,
      total: files.length,
      onCancel: () {
        cancelAll();
        if (progressRoute.isActive) {
          navigator.removeRoute(progressRoute);
        }
      },
    ),
  );
  unawaited(navigator.push(progressRoute));

  Future<void> closeProgressDialog() async {
    if (progressRoute.isActive) {
      navigator.removeRoute(progressRoute);
      await progressRoute.completed;
    }
  }

  void showFfmpegFallbackToast() {
    if (flagService.internalUser && context.mounted) {
      showShortToast(
        context,
        pendingTranslation("Switching to FFmpeg fallback"),
      );
    }
  }

  final preparedPaths = <String>[];
  var failedCount = 0;
  var photoIndex = 0;
  var videoIndex = 0;

  try {
    for (var i = 0; i < files.length; i++) {
      if (cancelled) break;
      final file = files[i];
      String? outputPath;
      try {
        statusNotifier.value = file.isRemoteOnlyFile
            ? pendingTranslation("Downloading original")
            : null;
        final inputPath = await _resolveOriginalFilePath(file);
        statusNotifier.value = null;
        if (cancelled) break;
        if (inputPath == null) {
          _logger.warning(
            "share($mode): unable to resolve file $i/${files.length}",
          );
          failedCount++;
          progressNotifier.value = i + 1;
          continue;
        }

        switch (file.fileType) {
          case FileType.image:
          case FileType.livePhoto:
            photoIndex++;
            final stripExt = mode == ShareMode.withoutMetadata
                ? await _detectSupportedImageExtension(inputPath)
                : null;
            if (stripExt != null) {
              outputPath = join(batchDir.path, "Photo $photoIndex$stripExt");
              await share_api.stripImageMetadata(
                inputPath: inputPath,
                outputPath: outputPath,
              );
            } else {
              final isSmaller = mode == ShareMode.smaller;
              outputPath = join(batchDir.path, "Photo $photoIndex.jpg");
              await share_api.convertToJpeg(
                inputPath: inputPath,
                outputPath: outputPath,
                maxLongEdge: isSmaller
                    ? _smallerPhotoMaxLongEdge
                    : _fullSizeJpegMaxLongEdge,
                quality: isSmaller
                    ? _smallerPhotoQuality
                    : _fullSizeJpegQuality,
              );
            }
            if (cancelled) {
              await _deleteFileQuietly(outputPath);
              break;
            }
            if (await _isNonEmptyFile(outputPath)) {
              preparedPaths.add(outputPath);
            } else {
              await _deleteFileQuietly(outputPath);
              failedCount++;
            }
          case FileType.video:
            videoIndex++;
            if (mode == ShareMode.withoutMetadata) {
              final ext = await _detectSupportedVideoExtension(
                inputPath,
                file.title,
              );
              if (ext == null) {
                _logger.warning(
                  "share(withoutMetadata): unsupported video container for $inputPath",
                );
                failedCount++;
                break;
              }
              outputPath = join(batchDir.path, "Video $videoIndex$ext");
              final ok = await _remuxAndVerifyVideo(
                inputPath: inputPath,
                outputPath: outputPath,
                isCancelled: () => cancelled,
                onJobStarted: (job) => activeFfmpegJob = job,
                onJobFinished: () => activeFfmpegJob = null,
              );
              if (cancelled) {
                await _deleteFileQuietly(outputPath);
                break;
              }
              if (ok) {
                preparedPaths.add(outputPath);
              } else {
                await _deleteFileQuietly(outputPath);
                failedCount++;
              }
            } else {
              outputPath = join(batchDir.path, "Video $videoIndex.mp4");
              statusNotifier.value = pendingTranslation(
                "Converting video. This may take a while.",
              );
              final ok = await _prepareSmallerVideo(
                batchDir: batchDir,
                videoIndex: videoIndex,
                inputPath: inputPath,
                outputPath: outputPath,
                isCancelled: () => cancelled,
                onFfmpegFallback: showFfmpegFallbackToast,
                onNativeActiveChanged: (active) => activeNativeExport = active,
                onJobStarted: (job) => activeFfmpegJob = job,
                onJobFinished: () => activeFfmpegJob = null,
              );
              if (cancelled) {
                await _deleteFileQuietly(outputPath);
                break;
              }
              if (ok) {
                preparedPaths.add(outputPath);
              } else {
                await _deleteFileQuietly(outputPath);
                failedCount++;
              }
            }
          case FileType.other:
            _logger.warning(
              "share($mode): unsupported file type ${file.fileType}",
            );
            failedCount++;
        }
      } catch (e, s) {
        if (!cancelled) {
          _logger.warning(
            "share($mode): failed to prepare file $i/${files.length}",
            e,
            s,
          );
          if (outputPath != null) {
            await _deleteFileQuietly(outputPath);
          }
          failedCount++;
        }
      }
      progressNotifier.value = i + 1;
    }
  } finally {
    await closeProgressDialog();
    progressNotifier.dispose();
    statusNotifier.dispose();
  }

  if (cancelled) {
    await _deleteDirQuietly(batchDir);
    return;
  }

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
    if (!context.mounted) {
      await _deleteDirQuietly(batchDir);
      return;
    }
    final okCount = preparedPaths.length;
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
    if (choice?.action != ButtonAction.first) {
      await _deleteDirQuietly(batchDir);
      return;
    }
  }

  try {
    if (!context.mounted) return;
    await SharePlus.instance.share(
      ShareParams(
        files: preparedPaths.map(XFile.new).toList(),
        sharePositionOrigin: originRect,
      ),
    );
  } catch (e, s) {
    _logger.severe("failed to complete prepared share ($mode)", e, s);
    if (!context.mounted) return;
    await showGenericErrorDialog(context: context, error: e);
  }
}

Future<bool> _prepareSmallerVideo({
  required Directory batchDir,
  required int videoIndex,
  required String inputPath,
  required String outputPath,
  required bool Function() isCancelled,
  required VoidCallback onFfmpegFallback,
  required void Function(bool active) onNativeActiveChanged,
  required void Function(FfmpegJob job) onJobStarted,
  required VoidCallback onJobFinished,
}) async {
  final encodedPath = join(batchDir.path, "_encoded_$videoIndex.mp4");
  try {
    var encoded = false;
    try {
      onNativeActiveChanged(true);
      await NativeVideoEditor.processVideo(
        inputPath: inputPath,
        outputPath: encodedPath,
        maxHeight: _smallerVideoMaxHeight,
        videoBitrate: _smallerVideoBitrate,
      );
      encoded = await _isNonEmptyFile(encodedPath);
    } catch (nativeError, stackTrace) {
      if (isCancelled()) return false;
      if (nativeError is NativeVideoEditorException) {
        _logger.warning(
          "Native smaller video export failed, attempting FFmpeg fallback "
          "(code=${nativeError.code}, details=${nativeError.details})",
          nativeError,
        );
      } else {
        _logger.warning(
          "Native smaller video export failed, attempting FFmpeg fallback",
          nativeError,
          stackTrace,
        );
      }
      await _deleteFileQuietly(encodedPath);
      onFfmpegFallback();
    } finally {
      onNativeActiveChanged(false);
    }

    if (isCancelled()) return false;

    if (!encoded) {
      encoded = await _encodeSmallerVideoWithFfmpeg(
        inputPath: inputPath,
        outputPath: encodedPath,
        isCancelled: isCancelled,
        onJobStarted: onJobStarted,
        onJobFinished: onJobFinished,
      );
      if (isCancelled() || !encoded) {
        return false;
      }
    }

    return await _remuxAndVerifyVideo(
      inputPath: encodedPath,
      outputPath: outputPath,
      isCancelled: isCancelled,
      onJobStarted: onJobStarted,
      onJobFinished: onJobFinished,
    );
  } finally {
    await _deleteFileQuietly(encodedPath);
  }
}

Future<bool> _encodeSmallerVideoWithFfmpeg({
  required String inputPath,
  required String outputPath,
  required bool Function() isCancelled,
  required void Function(FfmpegJob job) onJobStarted,
  required VoidCallback onJobFinished,
}) async {
  final info = await FfmpegService.instance.getVideoInfo(inputPath);
  if (isCancelled() || info.isEmpty) return false;
  final props = FFProbeProps.parseData(info);
  final streams = props.propData?["streams"];
  Map<dynamic, dynamic>? videoData;
  if (streams is List) {
    for (final stream in streams) {
      if (stream is Map && stream["type"] == "video") {
        videoData = stream;
        break;
      }
    }
  }
  if (videoData == null) return false;

  final colorTransfer = videoData["color_transfer"]?.toString().toLowerCase();
  final isHDR = colorTransfer == "smpte2084" || colorTransfer == "arib-std-b67";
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
    "0:v:0",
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
    "-fflags",
    "+bitexact",
    outputPath,
  ];

  final job = FfmpegService.instance.start(command);
  onJobStarted(job);
  try {
    final result = await job.completed;
    if (isCancelled() || !result.isSuccess) {
      return false;
    }
    return await _isNonEmptyFile(outputPath);
  } finally {
    onJobFinished();
  }
}

Future<bool> _remuxAndVerifyVideo({
  required String inputPath,
  required String outputPath,
  required bool Function() isCancelled,
  required void Function(FfmpegJob job) onJobStarted,
  required VoidCallback onJobFinished,
}) async {
  final command = <String>[
    "-y",
    "-i",
    inputPath,
    "-map",
    "0:v",
    "-map",
    "0:a?",
    "-c",
    "copy",
    "-map_metadata",
    "-1",
    "-map_chapters",
    "-1",
    "-fflags",
    "+bitexact",
    outputPath,
  ];

  final job = FfmpegService.instance.start(command);
  onJobStarted(job);
  try {
    final result = await job.completed;
    if (isCancelled() || !result.isSuccess) {
      return false;
    }
  } finally {
    onJobFinished();
  }

  if (isCancelled() || !await _isNonEmptyFile(outputPath)) {
    return false;
  }

  final probed = await FfmpegService.instance.getVideoInfo(outputPath);
  if (isCancelled()) return false;
  final violations = FFProbeUtil.metadataViolations(probed);
  if (violations.isNotEmpty) {
    _logger.warning(
      "Stripped video failed ffprobe metadata check: ${violations.join(', ')}",
    );
    return false;
  }
  return true;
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
  for (final candidate in [extension(path), extension(title ?? "")]) {
    final lower = candidate.toLowerCase();
    if (lower == ".mov") return ".mov";
    if (lower == ".mp4") return ".mp4";
  }
  final header = await _readFileHeader(path, 12);
  if (header.length >= 12 &&
      header[4] == 0x66 &&
      header[5] == 0x74 &&
      header[6] == 0x79 &&
      header[7] == 0x70) {
    final brand = String.fromCharCodes(header.sublist(8, 12));
    if (brand == "qt  ") return ".mov";
    const mp4Brands = {
      "mp41",
      "mp42",
      "isom",
      "iso2",
      "iso5",
      "iso6",
      "avc1",
      "M4V ",
    };
    if (mp4Brands.contains(brand)) return ".mp4";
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

class _SharePrepareDialog extends StatelessWidget {
  const _SharePrepareDialog({
    required this.title,
    required this.doneListenable,
    required this.statusListenable,
    required this.total,
    required this.onCancel,
  });

  final String title;
  final ValueListenable<int> doneListenable;
  final ValueListenable<String?> statusListenable;
  final int total;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) onCancel();
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: Spacing.xl),
        child: Container(
          width: 288,
          padding: const EdgeInsets.symmetric(
            horizontal: Spacing.xxl,
            vertical: Spacing.xl,
          ),
          decoration: BoxDecoration(
            color: colors.backgroundBase,
            border: Border.all(color: colors.strokeFaint),
            borderRadius: Radii.buttonBorder,
            boxShadow: Shadows.floating,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const LoadingComponent(),
              const SizedBox(height: Spacing.lg),
              Text(
                title,
                textAlign: TextAlign.center,
                style: TextStyles.body.copyWith(color: colors.textBase),
              ),
              ListenableBuilder(
                listenable: Listenable.merge([
                  doneListenable,
                  statusListenable,
                ]),
                builder: (context, _) {
                  final done = doneListenable.value;
                  final subtitle =
                      statusListenable.value ??
                      (total > 1
                          ? pendingTranslation("{done} of {total}")
                                .replaceAll("{done}", "$done")
                                .replaceAll("{total}", "$total")
                          : null);
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (subtitle != null) ...[
                        const SizedBox(height: Spacing.xs),
                        Text(
                          subtitle,
                          textAlign: TextAlign.center,
                          style: TextStyles.mini.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                      ],
                      if (total > 1) ...[
                        const SizedBox(height: Spacing.md),
                        LinearProgressIndicator(
                          value: done / total,
                          color: colors.primary,
                          backgroundColor: colors.fillDark,
                          minHeight: 4,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ],
                    ],
                  );
                },
              ),
              const SizedBox(height: Spacing.lg),
              ButtonComponent(
                label: context.strings.cancel,
                variant: ButtonComponentVariant.secondary,
                shouldSurfaceExecutionStates: false,
                onTap: onCancel,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Rect shareButtonRect(BuildContext context, GlobalKey? shareButtonKey) {
  Size size = MediaQuery.sizeOf(context);
  final RenderObject? renderObject = shareButtonKey?.currentContext
      ?.findRenderObject();
  RenderBox? renderBox;
  if (renderObject != null && renderObject is RenderBox) {
    renderBox = renderObject;
  }
  if (renderBox == null) {
    return Rect.fromLTWH(0, 0, size.width, size.height / 2);
  }
  size = renderBox.size;
  final Offset position = renderBox.localToGlobal(Offset.zero);
  return Rect.fromCenter(
    center: position + Offset(size.width / 2, size.height / 2),
    width: size.width,
    height: size.height,
  );
}

Future<ShareResult> shareText(
  String text, {
  BuildContext? context,
  GlobalKey? key,
}) async {
  try {
    final sharePosOrigin = _sharePosOrigin(context, key);
    return await SharePlus.instance.share(
      ShareParams(text: text, sharePositionOrigin: sharePosOrigin),
    );
  } catch (e, s) {
    _logger.severe("failed to share text", e, s);
    return ShareResult.unavailable;
  }
}

String formatMemoryShareText(String title, String shareUrl) =>
    '$title: $shareUrl';

String formatAlbumShareText(
  String albumName,
  String? albumDescription,
  String shareUrl,
) {
  final sharedDescription =
      albumDescription != null && albumDescription.characters.length > 100
      ? '${albumDescription.characters.take(100)}...'
      : albumDescription;
  return sharedDescription == null
      ? '$albumName: $shareUrl'
      : '$albumName - $sharedDescription: $shareUrl';
}

Future<ShareResult> shareLinkWithDescription(
  String url, {
  String? description,
  BuildContext? context,
  GlobalKey? key,
}) async {
  final text = description != null ? '$url\n$description' : url;
  return shareText(text, context: context, key: key);
}

Future<List<EnteFile>> convertIncomingSharedMediaToFile(
  List<SharedMediaFile> sharedMedia,
  int collectionID,
) async {
  final List<EnteFile> localFiles = [];
  for (var media in sharedMedia) {
    if (!(media.type == SharedMediaType.image ||
        media.type == SharedMediaType.video)) {
      _logger.warning(
        "ignore unsupported file type ${media.type.toString()} path: ${media.path}",
      );
      continue;
    }
    final enteFile = EnteFile();
    final fileExtension = extension(media.path);
    final safeExtension =
        RegExp(r'^\.[A-Za-z0-9]{1,15}$').stringMatch(fileExtension) ==
            fileExtension
        ? fileExtension
        : '';
    final sharedLocalId = const Uuid().v4() + safeExtension;
    enteFile.title = basename(media.path);
    var ioFile = File(media.path);
    try {
      ioFile = ioFile.renameSync(
        Configuration.instance.getSharedMediaDirectory() + "/" + sharedLocalId,
      );
    } catch (e) {
      if (e is FileSystemException) {
        // renameSync may not move files across filesystems.
        _logger.info("Creating new copy of file in path ${ioFile.path}");
        final newIoFile = ioFile.copySync(
          Configuration.instance.getSharedMediaDirectory() +
              "/" +
              sharedLocalId,
        );
        if (media.path.contains("io.ente.photos")) {
          _logger.info("delete original file in path ${ioFile.path}");
          ioFile.deleteSync();
        }
        ioFile = newIoFile;
      } else {
        rethrow;
      }
    }
    enteFile.localID = sharedMediaIdentifier + sharedLocalId;
    enteFile.collectionID = collectionID;
    enteFile.fileType = media.type == SharedMediaType.image
        ? FileType.image
        : FileType.video;
    if (enteFile.fileType == FileType.image) {
      final dateResult = await tryParseExifDateTime(ioFile, null);
      if (dateResult != null) {
        enteFile.creationTime = dateResult.time.microsecondsSinceEpoch;
      }
    } else if (enteFile.fileType == FileType.video) {
      enteFile.duration = (media.duration ?? 0) ~/ 1000;
    }
    if (enteFile.creationTime == null || enteFile.creationTime == 0) {
      final parsedDateTime = parseDateTimeFromFileName(
        basenameWithoutExtension(media.path),
      );
      if (parsedDateTime != null) {
        enteFile.creationTime = parsedDateTime.microsecondsSinceEpoch;
      } else {
        enteFile.creationTime = DateTime.now().microsecondsSinceEpoch;
      }
    }
    enteFile.modificationTime = enteFile.creationTime;
    enteFile.metadataVersion = -1;
    localFiles.add(enteFile);
  }
  return localFiles;
}

Future<List<EnteFile>> convertPicketAssets(
  List<AssetEntity> pickedAssets,
  int collectionID,
) async {
  final List<EnteFile> localFiles = [];
  for (var asset in pickedAssets) {
    final enteFile = fileFromAsset('', asset);
    enteFile.collectionID = collectionID;
    localFiles.add(enteFile);
  }
  return localFiles;
}

void shareSelected(
  BuildContext context,
  GlobalKey shareButtonKey,
  List<EnteFile> selectedFiles, {
  ShareMode mode = ShareMode.original,
}) {
  unawaited(
    share(
      context,
      selectedFiles.toList(),
      shareButtonKey: shareButtonKey,
      mode: mode,
    ),
  );
}

Future<void> shareAlbumLink(
  BuildContext context,
  String url,
  GlobalKey key, {
  required String albumName,
  String? albumDescription,
}) async {
  await shareText(
    formatAlbumShareText(albumName, albumDescription, url),
    context: context,
    key: key,
  );
}

// iPad share sheets require a source rectangle.
Rect _sharePosOrigin(BuildContext? context, GlobalKey? key) {
  late final Rect rect;
  if (context != null) {
    rect = shareButtonRect(context, key);
  } else {
    rect = const Offset(20.0, 20.0) & const Size(10, 10);
  }
  return rect;
}
