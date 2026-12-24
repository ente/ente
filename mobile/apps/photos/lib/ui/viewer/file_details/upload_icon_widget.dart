import "dart:async";

import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/foundation.dart";
import "package:flutter_animate/flutter_animate.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/backup_updated_event.dart";
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/sync_finished_event.dart";
import "package:photos/models/backup/backup_item_status.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/ignored_file.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/ignored_files_service.dart";
import "package:photos/services/sync/remote_sync_service.dart";
import "package:photos/services/sync/sync_service.dart";
import "package:photos/ui/notification/toast.dart";

const _uploadingIndicator = SizedBox.square(
  dimension: kMinInteractiveDimension,
  child: EnteLoadingWidget(color: Colors.white, size: 16),
);

class UploadIconWidget extends StatefulWidget {
  final EnteFile file;

  const UploadIconWidget({super.key, required this.file});

  @override
  State<StatefulWidget> createState() {
    return _UpdateIconWidgetState();
  }
}

class _UpdateIconWidgetState extends State<UploadIconWidget> {
  final Logger _logger = Logger("_UpdateIconWidgetState");
  late StreamSubscription<CollectionUpdatedEvent> _firstImportEvent;
  late StreamSubscription<SyncFinishedEvent> _syncFinishedEvent;
  late StreamSubscription<BackupUpdatedEvent> _backupUpdatedEvent;
  late IgnoredFilesService ignoreService;
  bool isUploadedNow = false;
  bool isBeingUploaded = false;
  bool _isHiddenForSync = false;
  bool _hasFinishedUploadAnimation = false;
  BackupItemStatus? _backupStatus;

  @override
  void initState() {
    super.initState();
    ignoreService = IgnoredFilesService.instance;
    _backupStatus = _currentBackupStatus();
    _backupUpdatedEvent = Bus.instance.on<BackupUpdatedEvent>().listen(
      _onBackupUpdated,
    );
    _syncFinishedEvent = Bus.instance.on<SyncFinishedEvent>().listen((_) {
      if (mounted && _isHiddenForSync) {
        setState(() {});
      }
    });
    _firstImportEvent = Bus.instance.on<CollectionUpdatedEvent>().listen((
      event,
    ) {
      if (mounted &&
          event.type == EventType.addedOrUpdated &&
          event.updatedFiles.isNotEmpty &&
          event.updatedFiles.first.localID == widget.file.localID &&
          event.updatedFiles.first.isUploaded) {
        setState(() {
          isUploadedNow = true;
        });
      }
    });
  }

  @override
  void dispose() {
    _firstImportEvent.cancel();
    _syncFinishedEvent.cancel();
    _backupUpdatedEvent.cancel();
    super.dispose();
  }

  BackupItemStatus? _currentBackupStatus() {
    final localID = widget.file.localID;
    if (localID == null) {
      return null;
    }
    return FileUploader.instance.allBackups[localID]?.status;
  }

  bool get _isInUploadQueue => switch (_backupStatus) {
    BackupItemStatus.inQueue ||
    BackupItemStatus.uploading ||
    BackupItemStatus.inBackground => true,
    _ => false,
  };

  void _onBackupUpdated(BackupUpdatedEvent event) {
    final localID = widget.file.localID;
    if (!mounted || localID == null) {
      return;
    }
    final item = event.upserts[localID];
    final hasLeftUploadQueue =
        event.removedLocalIDs.contains(localID) ||
        item?.status == BackupItemStatus.uploaded;
    if (hasLeftUploadQueue) {
      unawaited(_onLeftUploadQueue(localID));
    } else if (item != null) {
      setState(() => _backupStatus = item.status);
    }
  }

  Future<void> _onLeftUploadQueue(String localID) async {
    final hasUploaded = _isInUploadQueue && await _hasUploadedCopy(localID);
    if (!mounted) {
      return;
    }
    setState(() {
      isUploadedNow = isUploadedNow || hasUploaded;
      _backupStatus = _currentBackupStatus();
    });
  }

  Future<bool> _hasUploadedCopy(String localID) async {
    final storedFiles = await FilesDB.instance.getLocalFiles([localID]);
    return storedFiles.any((file) => file.isUploaded);
  }

  @override
  Widget build(BuildContext context) {
    _isHiddenForSync = SyncService.instance.isSyncInProgress();
    if (_isInUploadQueue && !widget.file.isUploaded) {
      return _uploadingIndicator;
    }
    if (_isHiddenForSync) {
      if (!widget.file.isUploaded) {
        _logger.info("sync in progress ${widget.file.displayName}");
      }
      return const SizedBox.shrink();
    }
    if (widget.file.isUploaded || isUploadedNow) {
      if (isUploadedNow && !_hasFinishedUploadAnimation) {
        return SizedBox.square(
          dimension: kMinInteractiveDimension,
          child: Center(
            child:
                const HugeIcon(
                      icon: HugeIcons.strokeRoundedCloudSavingDone01,
                      color: Colors.white,
                    )
                    .animate(
                      onComplete: (_) {
                        if (mounted) {
                          setState(() {
                            _hasFinishedUploadAnimation = true;
                          });
                        }
                      },
                    )
                    .fadeIn(duration: 500.ms, curve: Curves.easeInOutCubic)
                    .fadeOut(
                      delay: const Duration(seconds: 3),
                      duration: 500.ms,
                      curve: Curves.easeInOutCubic,
                    ),
          ),
        );
      }
      return const SizedBox.shrink();
    }
    return FutureBuilder<Map<String, String>>(
      future: ignoreService.idToIgnoreReasonMap,
      builder: (context, snapshot) {
        if (snapshot.hasData) {
          final Map<String, String> idsToReasonMap = snapshot.data!;
          final ignoreReason = ignoreService.getUploadSkipReason(
            idsToReasonMap,
            widget.file,
          );
          final bool isIgnored = ignoreReason != null;
          final bool isQueuedForUpload =
              !isIgnored && widget.file.collectionID != null;
          if (isQueuedForUpload && isBeingUploaded) {
            return _uploadingIndicator;
          }
          if (isIgnored && (kDebugMode || ignoreReason != kIgnoreReasonTrash)) {
            showToast(
              context,
              context.strings.uploadIsIgnoredDueToIgnorereason(
                ignoreReason: ignoreReason,
              ),
            );
          }
          return Tooltip(
            message: isIgnored
                ? context.strings.tapToUploadIsIgnoredDue(
                    ignoreReason: ignoreReason,
                  )
                : context.strings.tapToUpload,
            child: IconButton(
              icon: const HugeIcon(
                icon: HugeIcons.strokeRoundedUpload01,
                color: Colors.white,
              ),
              onPressed: () async {
                if (isIgnored) {
                  await IgnoredFilesService.instance.removeIgnoredMappings([
                    widget.file,
                  ]);
                }
                if (widget.file.collectionID == null) {
                  widget.file.collectionID =
                      (await CollectionsService.instance
                              .getUncategorizedCollection())
                          .id;
                  await FilesDB.instance.insert(widget.file);
                  Bus.instance.fire(
                    CollectionUpdatedEvent(widget.file.collectionID, [
                      widget.file,
                    ], "pendingFilesAdd"),
                  );
                }
                await RemoteSyncService.instance.whiteListVideoForUpload(
                  widget.file,
                );
                RemoteSyncService.instance.sync().ignore();
                if (mounted) {
                  setState(() {
                    isBeingUploaded = true;
                  });
                }
              },
            ),
          );
        } else {
          return const SizedBox.shrink();
        }
      },
    );
  }
}
