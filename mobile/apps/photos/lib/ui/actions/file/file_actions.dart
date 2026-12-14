import "dart:async";
import "dart:io";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/scheduler.dart";
import "package:media_extension/media_extension_action_types.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/details_sheet_event.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/module/metadata/panorama.dart';
import "package:photos/service_locator.dart";
import "package:photos/services/app_lifecycle_service.dart";
import "package:photos/ui/notification/toast.dart";
import 'package:photos/ui/viewer/file/file_details_widget.dart';
import "package:photos/utils/delete_file_util.dart";
import "package:photos/utils/device_info.dart";

Future<void> showSingleFileDeleteSheet(
  BuildContext context,
  EnteFile file, {
  Function(EnteFile)? onFileRemoved,
  bool isLocalOnlyContext = false,
}) async {
  final l10n = context.strings;
  final bool isLocal = file.localID != null;
  final bool isRemote = file.uploadedFileID != null;
  if (isLocalGalleryMode) {
    if (!isLocal) {
      showShortToast(context, l10n.noDeviceThatCanBeDeleted);
      return;
    }
    if (Platform.isAndroid &&
        (await isAndroidSDKVersionLowerThan(android11SDKINT) ||
            await PhotoManager.canManageMedia())) {
      if (!context.mounted) return;
      await showDeleteConfirmationSheet(
        context,
        files: [file],
        count: 1,
        isLocal: isLocal,
        isRemote: false,
        onDeleteFromLocal: () async {
          final deletedFiles = await deleteFilesOnDeviceOnly(context, [file]);
          final didDelete = deletedFiles.isNotEmpty;
          if (didDelete && ((isLocal && !isRemote) || isLocalOnlyContext)) {
            onFileRemoved?.call(file);
          }
          return didDelete;
        },
        onDeleteFromRemote: () async {
          throw AssertionError("delete from remote in local gallery mode");
        },
        onDeleteFromBoth: () async {
          throw AssertionError("delete from both in local gallery mode");
        },
      );
    } else {
      if (!context.mounted) return;
      final deletedFiles = await deleteFilesOnDeviceOnly(context, [file]);
      if (deletedFiles.isNotEmpty &&
          ((isLocal && !isRemote) || isLocalOnlyContext)) {
        onFileRemoved?.call(file);
      }
    }
    return;
  }
  if (!isLocal && !isRemote) {
    throw AssertionError("Unexpected state");
  }
  final didDelete = await showDeleteConfirmationSheet(
    context,
    files: [file],
    isLocal: isLocal,
    isRemote: isRemote,
    count: 1,
    onDeleteFromLocal: () async {
      final deletedFiles = await deleteFilesOnDeviceOnly(context, [file]);
      final didDelete = deletedFiles.isNotEmpty;
      if (didDelete && ((isLocal && !isRemote) || isLocalOnlyContext)) {
        onFileRemoved?.call(file);
      }
      return didDelete;
    },
    onDeleteFromRemote: () async {
      await deleteFilesFromRemoteOnly(context, [file]);
      if (!context.mounted) return false;
      showShortToast(context, l10n.movedToTrash);
      if (((isRemote && !isLocal) || !isLocalOnlyContext)) {
        onFileRemoved?.call(file);
      }
      return true;
    },
    onDeleteFromBoth: () async {
      final deletedFiles = await deleteFilesFromEverywhere(context, [file]);
      final didDelete = deletedFiles.isNotEmpty;
      if (didDelete) {
        onFileRemoved?.call(file);
      }
      return didDelete;
    },
  );
  if (didDelete == true && isLocal) {
    if (!context.mounted) return;
    await showMediaManagementHintSheet(context);
  }
}

mixin DetailsSheetNavigator<T extends StatefulWidget> on State<T> {
  EnteFile? showAdjacentFile(EnteFile file, int step);
}

Future<void> showDetailsSheet(BuildContext context, EnteFile file) async {
  if (AppLifecycleService.instance.mediaExtensionAction.action ==
      IntentAction.pick) {
    return;
  }
  final navigator = context.findAncestorStateOfType<DetailsSheetNavigator>();
  guardedCheckPanorama(file).ignore();
  Bus.instance.fire(
    DetailsSheetEvent(
      localID: file.localID,
      uploadedFileID: file.uploadedFileID,
      opened: true,
    ),
  );
  await showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _DraggableDetailsSheet(file: file, navigator: navigator),
  );
  Bus.instance.fire(
    DetailsSheetEvent(
      localID: file.localID,
      uploadedFileID: file.uploadedFileID,
      opened: false,
    ),
  );
}

class _DraggableDetailsSheet extends StatefulWidget {
  final EnteFile file;
  final DetailsSheetNavigator? navigator;
  const _DraggableDetailsSheet({required this.file, this.navigator});

  @override
  State<_DraggableDetailsSheet> createState() => _DraggableDetailsSheetState();
}

class _DraggableDetailsSheetState extends State<_DraggableDetailsSheet> {
  static const _minSwipeDistance = 48.0;
  static const _minSwipeVelocity = 300.0;

  final _sheetController = DraggableScrollableController();
  bool _isExpanded = false;
  bool _hasPendingCaptionEdit = false;
  double _horizontalDragStartX = 0;
  late EnteFile _file = widget.file;

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetSizeChanged);
  }

  @override
  void dispose() {
    _sheetController.removeListener(_onSheetSizeChanged);
    _sheetController.dispose();
    super.dispose();
  }

  void _onSheetSizeChanged() {
    if (!mounted || !_sheetController.isAttached) return;
    final isNowExpanded = _sheetController.size >= 0.75;
    if (isNowExpanded == _isExpanded) return;
    // The keyboard can change the sheet extent during a widget rebuild.
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _onSheetSizeChanged(),
      );
      return;
    }
    setState(() => _isExpanded = isNowExpanded);
  }

  void _onHorizontalDragEnd(DragEndDetails details) {
    if (_hasPendingCaptionEdit) return;
    final distance = details.globalPosition.dx - _horizontalDragStartX;
    final velocity = details.primaryVelocity ?? 0;
    final isFlick = velocity.abs() >= _minSwipeVelocity;
    final directionAgreement = distance * velocity;
    if (distance.abs() >= _minSwipeDistance) {
      if (isFlick && directionAgreement < 0) return;
    } else if (!isFlick || directionAgreement <= 0) {
      return;
    }
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final step = (distance < 0) != isRtl ? 1 : -1;
    final file = widget.navigator?.showAdjacentFile(_file, step);
    if (file == null) return;
    guardedCheckPanorama(file).ignore();
    setState(() => _file = file);
  }

  @override
  Widget build(BuildContext context) {
    final isKeyboardOpen = MediaQuery.of(context).viewInsets.bottom > 60;
    final disableSnap = isKeyboardOpen || _isExpanded;
    final canSwipe = widget.navigator != null && !isKeyboardOpen;
    return DraggableScrollableSheet(
      controller: _sheetController,
      initialChildSize: disableSnap ? 0.95 : 0.75,
      minChildSize: disableSnap ? 0.75 : 0.5,
      maxChildSize: 0.95,
      snap: !disableSnap,
      snapSizes: disableSnap ? null : const [0.75],
      expand: false,
      builder: (context, scrollController) => GestureDetector(
        excludeFromSemantics: true,
        onHorizontalDragDown: canSwipe
            ? (details) => _horizontalDragStartX = details.globalPosition.dx
            : null,
        onHorizontalDragEnd: canSwipe ? _onHorizontalDragEnd : null,
        child: Container(
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: context.componentColors.backgroundBase,
            borderRadius: const BorderRadius.vertical(
              top: Radius.circular(Radii.bottomSheet),
            ),
          ),
          child: FileDetailsWidget(
            _file,
            key: ObjectKey(_file),
            scrollController: scrollController,
            onPendingCaptionEditChanged: (hasPendingEdit) {
              _hasPendingCaptionEdit = hasPendingEdit;
            },
          ),
        ),
      ),
    );
  }
}
