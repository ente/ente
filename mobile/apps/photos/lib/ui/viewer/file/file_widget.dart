import "dart:io";

import "package:flutter/foundation.dart";
import 'package:logging/logging.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import "package:photos/states/detail_page_state.dart";
import "package:photos/ui/viewer/file/file_viewer_image_page_readiness.dart";
import "package:photos/ui/viewer/file/pip/pip_action.dart";
import "package:photos/ui/viewer/file/qr_code_detection_helper.dart";
import "package:photos/ui/viewer/file/video_stream_change.dart";
import "package:photos/ui/viewer/file/video_widget.dart";
import "package:photos/ui/viewer/file/zoomable_live_image_new.dart";

class FileWidget extends StatelessWidget {
  final EnteFile file;
  final String tagPrefix;
  final Function(bool)? shouldDisableScroll;
  final FullScreenRequestCallback? playbackCallback;
  final BoxDecoration? backgroundDecoration;
  final bool? autoPlay;
  final bool? isFromMemories;
  final bool isActive;
  final int? itemIndex;
  final ValueListenable<int>? activeItemIndexListenable;
  final bool? isAudioMutedOverride;
  final ValueNotifier<double>? playbackSpeed;
  final VideoStreamChangeController? streamChangeController;
  final VideoPipController? pipController;
  final Function({required int memoryDuration})? onFinalFileLoad;
  final ValueChanged<File>? onFinalImageLoaded;
  final bool? isSelectedViewerPage;
  final double jpegPreviewScale;
  final FileViewerImagePageReadinessRegistration?
  onImagePageReadinessRegistration;
  final ValueNotifier<QrCodeDetectionResult?>? qrDetectionsNotifier;
  final GestureLongPressStartCallback? onTextSelectionStart;

  const FileWidget(
    this.file, {
    this.autoPlay,
    this.shouldDisableScroll,
    this.playbackCallback,
    required this.tagPrefix,
    this.backgroundDecoration,
    this.isFromMemories = false,
    this.isActive = true,
    this.itemIndex,
    this.activeItemIndexListenable,
    this.isAudioMutedOverride,
    this.playbackSpeed,
    this.streamChangeController,
    this.pipController,
    this.onFinalFileLoad,
    this.onFinalImageLoaded,
    this.isSelectedViewerPage,
    this.jpegPreviewScale = 1,
    this.onImagePageReadinessRegistration,
    this.qrDetectionsNotifier,
    this.onTextSelectionStart,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    // Deleting a file can change the file at this index. Key by file identity.
    final String fileKey = _fileWidgetKey(file);
    if (file.fileType == FileType.livePhoto ||
        file.fileType == FileType.image) {
      return ZoomableLiveImageNew(
        file,
        shouldDisableScroll: shouldDisableScroll,
        tagPrefix: tagPrefix,
        backgroundDecoration: backgroundDecoration,
        isFromMemories: isFromMemories ?? false,
        key: key ?? ValueKey(fileKey),
        onFinalFileLoad: onFinalFileLoad,
        onFinalImageLoaded: onFinalImageLoaded,
        isSelectedViewerPage: isSelectedViewerPage,
        jpegPreviewScale: jpegPreviewScale,
        onImagePageReadinessRegistration: onImagePageReadinessRegistration,
        qrDetectionsNotifier: qrDetectionsNotifier,
        onTextSelectionStart: onTextSelectionStart,
      );
    } else if (file.fileType == FileType.video) {
      return VideoWidget(
        file,
        tagPrefix: tagPrefix,
        playbackCallback: playbackCallback,
        shouldDisableScroll: shouldDisableScroll,
        onFinalFileLoad: onFinalFileLoad,
        isFromMemories: isFromMemories ?? false,
        isActive: isActive,
        itemIndex: itemIndex,
        activeItemIndexListenable: activeItemIndexListenable,
        isAudioMutedOverride: isAudioMutedOverride,
        playbackSpeed: playbackSpeed,
        streamChangeController: streamChangeController,
        pipController: pipController,
        key: key ?? ValueKey(fileKey),
      );
    } else {
      Logger('FileWidget').severe('unsupported file type ${file.fileType}');
      return const Icon(Icons.error);
    }
  }
}

String _fileWidgetKey(EnteFile file) {
  final baseKey =
      "file_genID_${file.generatedID}___file_id_${file.uploadedFileID}";
  if (file.generatedID != null || file.uploadedFileID != null) {
    return baseKey;
  }

  final localID = file.localID;
  if (localID == null || localID.isEmpty) {
    return baseKey;
  }
  return "${baseKey}___local_id_$localID";
}
