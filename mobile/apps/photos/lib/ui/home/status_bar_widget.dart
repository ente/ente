import 'dart:async';
import 'dart:io';

import "package:collection/collection.dart";
import "package:dio/dio.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import 'package:ente_pure_utils/ente_pure_utils.dart';
import "package:ente_strings/ente_strings.dart";
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import "package:photos/core/configuration.dart";
import "package:photos/core/errors.dart";
import 'package:photos/core/event_bus.dart';
import "package:photos/events/backup_preview_event.dart";
import 'package:photos/events/backup_updated_event.dart';
import 'package:photos/events/christmas_banner_event.dart';
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/files_updated_event.dart";
import 'package:photos/events/notification_event.dart';
import 'package:photos/events/sync_status_update_event.dart';
import 'package:photos/events/tab_changed_event.dart';
import 'package:photos/models/backup/backup_item.dart';
import 'package:photos/models/backup/backup_item_status.dart';
import 'package:photos/models/home_tab.dart';
import "package:photos/models/metadata/common_keys.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/sync/large_backup_session_tracker.dart";
import 'package:photos/services/sync/sync_service.dart';
import "package:photos/src/rust/api/metadata_api.dart" as rust;
import "package:photos/theme/ente_theme.dart";
import 'package:photos/ui/account/verify_recovery_page.dart';
import 'package:photos/ui/components/home_header_widget.dart';
import "package:photos/ui/home/backup_status_indicator.dart";
import 'package:photos/ui/home/christmas/christmas_lights_banner.dart';
import 'package:photos/ui/home/christmas/christmas_utils.dart';
import 'package:photos/ui/home/header_error_widget.dart';
import "package:photos/ui/home/large_backup_screen.dart";
import "package:photos/ui/settings/backup/backup_settings_screen.dart";
import "package:photos/ui/settings/backup/backup_status_screen.dart";
import "package:photos/ui/settings/ml/ml_consent_sheet.dart";
import "package:photos/utils/network_util.dart";

class StatusBarWidget extends StatefulWidget {
  const StatusBarWidget({super.key});

  @override
  State<StatusBarWidget> createState() => _StatusBarWidgetState();
}

class _StatusBarWidgetState extends State<StatusBarWidget> {
  static final _resumeCounts = Expando<int>();
  static ({
    WeakReference<BackupItem> retry,
    SyncStatusUpdate source,
    SyncStatusUpdate event,
    int completed,
    double? progress,
  })?
  _pausedHeader;

  late StreamSubscription<SyncStatusUpdate> _subscription;
  late StreamSubscription<NotificationEvent> _notificationSubscription;
  late StreamSubscription<ChristmasBannerEvent> _christmasBannerSubscription;
  late final StreamSubscription<BackupPreviewEvent> _previewSubscription;
  late final StreamSubscription<FilesUpdatedEvent> _filesSubscription;
  Timer? _dismissStatus;
  SyncStatusUpdate? _event;
  SyncStatusUpdate? _latestStatus;
  double? _progress;
  int _completed = 0;
  int _completedBeforeResume = 0;
  StreamSubscription<BackupUpdatedEvent>? _uploadStartSubscription;
  BackupPreviewEvent? _preview;

  bool get _showErrorBanner => _event?.status == SyncStatus.error;
  bool _showMlBanner =
      !hasGrantedMLConsent &&
      (isLocalGalleryMode || flagService.hasSyncedAccountFlags()) &&
      !localSettings.hasSeenMLEnablingBanner;
  final LargeBackupSessionTracker _largeBackupSession =
      SyncService.instance.largeBackupSessionTracker;

  @override
  void initState() {
    super.initState();
    final last = SyncService.instance.getLastSyncStatusEvent();
    final paused = _pausedHeader;
    if (paused != null &&
        (last == null || identical(last, paused.source)) &&
        (last?.status == SyncStatus.preparingForUpload ||
            FileUploader.instance.allBackups.values.any(
              (item) => identical(item, paused.retry.target),
            ))) {
      _progress = paused.progress;
      _completed = paused.completed;
      _event = paused.event;
      if (last != null && last.status == SyncStatus.preparingForUpload) {
        _updateStatus(last, uploadStarted: FileUploader.instance.isUploading);
      }
    } else if (last != null &&
        last.status != SyncStatus.completedBackup &&
        last.status != SyncStatus.completedFirstGalleryImport) {
      _updateStatus(last);
    }
    _subscription = Bus.instance.on<SyncStatusUpdate>().listen(_onStatus);
    _previewSubscription = Bus.instance.on<BackupPreviewEvent>().listen((
      event,
    ) {
      if (_event?.status != SyncStatus.preparingForUpload &&
          _event?.status != SyncStatus.inProgress) {
        return;
      }
      final current = _preview;
      if (_canShowPreview(event)) {
        setState(() => _preview = event);
      } else if (current != null &&
          current.file.uploadedFileID == event.file.uploadedFileID &&
          current.file.collectionID == event.file.collectionID) {
        setState(() => _preview = null);
      }
    });
    _filesSubscription = Bus.instance.on<FilesUpdatedEvent>().listen((event) {
      final preview = _preview;
      if (preview == null) return;
      final removed = switch (event.type) {
        EventType.hide ||
        EventType.archived ||
        EventType.deletedFromEverywhere => true,
        EventType.deletedFromRemote =>
          event.source == "deleteFromRemoteOnly" ||
              event.source == "mlStaleFileCleanup" ||
              (event is CollectionUpdatedEvent &&
                  event.collectionID == preview.file.collectionID),
        _ => false,
      };
      if (!_canShowPreview(preview) ||
          event.updatedFiles.any(
            (file) =>
                file.uploadedFileID == preview.file.uploadedFileID &&
                (removed || file.magicMetadata.visibility != visibleVisibility),
          )) {
        setState(() => _preview = null);
      }
    });
    _notificationSubscription = Bus.instance.on<NotificationEvent>().listen((
      event,
    ) {
      if (mounted) {
        _showMlBanner =
            !hasGrantedMLConsent && !localSettings.hasSeenMLEnablingBanner;
        setState(() {});
      }
    });
    _christmasBannerSubscription = Bus.instance
        .on<ChristmasBannerEvent>()
        .listen((_) {
          if (mounted) {
            setState(() {});
          }
        });
  }

  bool _canShowPreview(BackupPreviewEvent event) {
    final file = event.file;
    final collectionID = file.collectionID;
    if (event.thumbnail == null || collectionID == null) return false;
    final collection = CollectionsService.instance.getCollectionByID(
      collectionID,
    );
    return collection != null &&
        rust.canPreviewBackup(
          currentUserId: Configuration.instance.getUserID(),
          fileOwnerId: file.ownerID,
          fileVisibility: file.magicMetadata.visibility,
          collectionDeleted: collection.isDeleted,
          collectionHidden: collection.isHidden(),
          collectionArchived: collection.isArchived(),
        );
  }

  BackupItem? get _interruptedUpload {
    if ((_progress ?? 1) >= 1 || _event?.status == SyncStatus.completedBackup) {
      return null;
    }
    return FileUploader.instance.allBackups.values.firstWhereOrNull(
      (item) => switch (item.error) {
        WiFiUnavailableError() ||
        SocketException() ||
        DioException(error: SocketException()) ||
        DioException(
          type: DioExceptionType.connectionError ||
              DioExceptionType.connectionTimeout ||
              DioExceptionType.sendTimeout ||
              DioExceptionType.receiveTimeout ||
              DioExceptionType.unknown,
        ) => true,
        _ => false,
      },
    );
  }

  Future<void> _onStatus(SyncStatusUpdate event) async {
    _latestStatus = event;
    var status = event;
    final retryStopped =
        event.status == SyncStatus.completedBackup &&
        event.completed == null &&
        !event.wasStopped &&
        (_event?.status != SyncStatus.paused ||
            _uploadStartSubscription != null ||
            FileUploader.instance.hasPendingUploads);
    final retry = retryStopped || event.status == SyncStatus.paused
        ? _interruptedUpload
        : null;
    if (retry != null) {
      final waitingForWifi = !await canUseHighBandwidth().onError(
        (_, _) => true,
      );
      if (!mounted || !identical(_latestStatus, event)) return;
      if (waitingForWifi || retryStopped) {
        status = SyncStatusUpdate(
          SyncStatus.paused,
          reason: waitingForWifi
              ? context.strings.waitingForWifi
              : context.strings.noInternetConnection,
        );
      }
    }
    setState(() => _updateStatus(status));
    final pausedRetry = _event?.status == SyncStatus.paused
        ? retry ?? _interruptedUpload
        : null;
    _pausedHeader = pausedRetry == null
        ? null
        : (
            retry: WeakReference(pausedRetry),
            source: event,
            event: _event!,
            completed: _completed,
            progress: _progress,
          );
  }

  void _updateStatus(SyncStatusUpdate event, {bool uploadStarted = false}) {
    if (_event?.status == SyncStatus.paused &&
        event.status == SyncStatus.applyingRemoteDiff) {
      return;
    }
    _uploadStartSubscription?.cancel();
    _uploadStartSubscription = null;
    _dismissStatus?.cancel();
    switch (event.status) {
      case SyncStatus.preparingForUpload:
        final backupProgress = event.backupProgress;
        final resuming =
            (_event?.status == SyncStatus.paused && _progress != null) ||
            (backupProgress == null && _interruptedUpload != null);
        if (backupProgress != null && !resuming) {
          _updateProgress(backupProgress.completed, backupProgress.total);
          break;
        }
        _completedBeforeResume = resuming ? _completed : 0;
        if (!resuming) {
          _preview = null;
          _progress = 0;
          _completed = 0;
        }
        if (!uploadStarted &&
            (resuming || !FileUploader.instance.isUploading)) {
          _uploadStartSubscription = Bus.instance
              .on<BackupUpdatedEvent>()
              .listen((update) {
                if (update.upserts.values.any(
                  (item) => item.status == BackupItemStatus.uploading,
                )) {
                  _uploadStartSubscription?.cancel();
                  _uploadStartSubscription = null;
                  setState(() => _event = event);
                }
              });
          if (resuming) return;
        }
      case SyncStatus.inProgress:
        _completedBeforeResume = _resumeCounts[event] ?? _completedBeforeResume;
        _resumeCounts[event] = _completedBeforeResume;
        final backupProgress = event.backupProgress;
        _updateProgress(
          backupProgress?.completed ?? event.completed ?? 0,
          backupProgress?.total ?? event.total ?? 0,
        );
      case SyncStatus.paused || SyncStatus.applyingRemoteDiff:
        if (_event?.status == SyncStatus.completedBackup) {
          _progress = null;
          _preview = null;
        }
      case SyncStatus.error || SyncStatus.startedFirstGalleryImport:
        _preview = null;
        _progress = null;
      case SyncStatus.completedBackup || SyncStatus.completedFirstGalleryImport:
        if (event.status == SyncStatus.completedBackup &&
            !event.wasStopped &&
            (event.completed ?? 0) == 0) {
          _clearStatus();
          return;
        }
        _dismissStatus = Timer(
          const Duration(seconds: 2),
          () => setState(_clearStatus),
        );
    }
    _event = event;
  }

  void _updateProgress(int completed, int total) {
    if (total <= 0) return;
    _completed = _completedBeforeResume + completed;
    _progress = (_completed / (_completedBeforeResume + total)).clamp(0, 1);
  }

  void _clearStatus() {
    _event = null;
    _completed = _completedBeforeResume = 0;
    _progress = null;
    _preview = null;
  }

  @override
  void dispose() {
    _uploadStartSubscription?.cancel();
    _dismissStatus?.cancel();
    _previewSubscription.cancel();
    _filesSubscription.cancel();
    _subscription.cancel();
    _notificationSubscription.cancel();
    _christmasBannerSubscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final event = _event;
    return Column(
      children: [
        if (isChristmasPeriod()) const ChristmasLightsBanner(),
        HomeHeaderWidget(
          centerWidget: event != null && !_showErrorBanner
              ? GestureDetector(
                  onTap: () {
                    routeToPage(
                      context,
                      event.status == SyncStatus.paused
                          ? const BackupSettingsScreen()
                          : const BackupStatusScreen(),
                      forceCustomPageRoute: true,
                    ).ignore();
                  },
                  behavior: HitTestBehavior.opaque,
                  child: BackupStatusIndicator(
                    event: event,
                    progress: _progress,
                    waitingForUpload: _uploadStartSubscription != null,
                    thumbnail: _preview?.thumbnail,
                  ),
                )
              : SvgPicture.asset(
                  "assets/ente-branding.svg",
                  height: 15,
                  colorFilter: ColorFilter.mode(
                    Theme.of(context).brightness == Brightness.light
                        ? Colors.black
                        : Colors.white,
                    BlendMode.srcIn,
                  ),
                ),
        ),
        _showErrorBanner
            ? Divider(height: 8, color: getEnteColorScheme(context).strokeFaint)
            : const SizedBox.shrink(),
        if (_showErrorBanner) HeaderErrorWidget(error: event?.error),
        if (_shouldShowLargeBackupBanner) _largeBackupBanner(context),
        if (_showMlBanner && !_showErrorBanner) const _MachineLearningBanner(),
        if (_showVerificationBanner()) const _RecoveryKeyBanner(),
      ],
    );
  }

  bool get _shouldShowLargeBackupBanner =>
      Platform.isIOS && !_showErrorBanner && _largeBackupSession.isActive;

  Widget _largeBackupBanner(BuildContext context) {
    return _bannerPadding(
      BannerComponent(
        key: const ValueKey("large-backup-standby-banner"),
        leadingIcon: HugeIcons.strokeRoundedCloudUpload,
        title: context.strings.backupModeKeepAppOpen,
        subtitle: context.strings.backupModeScreenWillDim,
        state: BannerComponentState.success,
        onTap: () async {
          if (!_largeBackupSession.isActive) {
            return;
          }
          await showLargeBackupScreen(context, _largeBackupSession);
        },
      ),
    );
  }

  bool _showVerificationBanner() {
    if (_showErrorBanner ||
        _showErrorBanner ||
        flagService.recoveryKeyVerified) {
      return false;
    }
    final DateTime installTime = localSettings.getInstallDateTime();
    return DateTime.now().difference(installTime).inDays >= 3;
  }
}

class _MachineLearningBanner extends StatelessWidget {
  const _MachineLearningBanner();

  @override
  Widget build(BuildContext context) {
    final l10n = context.strings;
    return _bannerPadding(
      BannerComponent(
        leadingIcon: HugeIcons.strokeRoundedAiBrain01,
        title: l10n.machineLearning,
        subtitle: l10n.machineLearningBannerSubtitle,
        state: BannerComponentState.success,
        trailingWidget: const Icon(Icons.arrow_forward),
        onTap: () async {
          if (await showMLConsentSheet(context)) {
            Bus.instance.fire(
              TabChangedEvent(searchTabIndex, TabChangedEventSource.mlConsent),
            );
          }
        },
      ),
    );
  }
}

class _RecoveryKeyBanner extends StatelessWidget {
  const _RecoveryKeyBanner();

  @override
  Widget build(BuildContext context) {
    return _bannerPadding(
      BannerComponent(
        leadingIcon: HugeIcons.strokeRoundedAlertCircle,
        title: context.strings.confirmYourRecoveryKey,
        state: BannerComponentState.warning,
        trailingWidget: const Icon(Icons.arrow_forward),
        onTap: () async {
          await routeToPage(
            context,
            const VerifyRecoveryPage(),
            forceCustomPageRoute: true,
          );
        },
      ),
    );
  }
}

Widget _bannerPadding(Widget child) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
    child: child,
  );
}
