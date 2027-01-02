import 'dart:async';
import 'dart:io';

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import 'package:ente_pure_utils/ente_pure_utils.dart';
import "package:ente_strings/ente_strings.dart";
import 'package:flutter_svg/flutter_svg.dart';
import "package:intl/intl.dart";
import "package:logging/logging.dart";
import 'package:material_ui/material_ui.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/christmas_banner_event.dart';
import 'package:photos/events/event.dart';
import 'package:photos/events/file_uploaded_event.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/force_reload_home_gallery_event.dart';
import 'package:photos/events/notification_event.dart';
import 'package:photos/events/sync_status_update_event.dart';
import 'package:photos/events/tab_changed_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/home_tab.dart';
import 'package:photos/models/metadata/common_keys.dart';
import 'package:photos/models/user_details.dart';
import "package:photos/service_locator.dart";
import 'package:photos/services/collections_service.dart';
import 'package:photos/services/filter/db_filters.dart';
import "package:photos/services/sync/large_backup_session_tracker.dart";
import 'package:photos/services/sync/sync_service.dart';
import 'package:photos/states/user_details_state.dart';
import "package:photos/theme/ente_theme.dart";
import 'package:photos/ui/account/verify_recovery_page.dart';
import 'package:photos/ui/components/home_header_widget.dart';
import 'package:photos/ui/home/backup_milestone.dart';
import 'package:photos/ui/home/backup_status_indicator.dart';
import 'package:photos/ui/home/christmas/christmas_lights_banner.dart';
import 'package:photos/ui/home/christmas/christmas_utils.dart';
import 'package:photos/ui/home/header_error_widget.dart';
import 'package:photos/ui/home/home_gallery_widget.dart';
import "package:photos/ui/home/large_backup_screen.dart";
import "package:photos/ui/settings/backup/backup_settings_screen.dart";
import "package:photos/ui/settings/backup/backup_status_screen.dart";
import "package:photos/ui/settings/ml/ml_consent_sheet.dart";

class StatusBarWidget extends StatefulWidget {
  const StatusBarWidget({super.key});

  @override
  State<StatusBarWidget> createState() => _StatusBarWidgetState();
}

class _StatusBarWidgetState extends State<StatusBarWidget> {
  static final _logger = Logger("StatusBarWidget");

  late StreamSubscription<SyncStatusUpdate> _subscription;
  late StreamSubscription<NotificationEvent> _notificationSubscription;
  late StreamSubscription<ChristmasBannerEvent> _christmasBannerSubscription;
  bool _isPausedDueToNetwork = false;
  bool _showStatus = false;
  bool _showErrorBanner = false;
  bool _showMlBanner =
      !hasGrantedMLConsent &&
      (isLocalGalleryMode || flagService.hasSyncedAccountFlags()) &&
      !localSettings.hasSeenMLEnablingBanner;
  final LargeBackupSessionTracker _largeBackupSession =
      SyncService.instance.largeBackupSessionTracker;
  Error? _syncError;
  UserDetails? _lastDetails;
  int _uploadCount = 0;
  Timer? _hideStatusTimer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final user = InheritedUserDetails.of(context);
    final details = user?.userDetails;
    if (details == null ||
        identical(details, _lastDetails) ||
        details.email != Configuration.instance.getEmail()) {
      return;
    }
    final isRefresh = _lastDetails != null;
    _lastDetails = details;
    if (isRefresh && _largeBackupSession.isUploading) return;
    if (details.fileCount > _uploadCount || user?.isCached == false) {
      _uploadCount = details.fileCount;
    }
  }

  @override
  void initState() {
    _subscription = Bus.instance.on<SyncStatusUpdate>().listen((event) {
      _logger.info("Received event " + event.status.toString());
      _isPausedDueToNetwork = event.status == SyncStatus.paused;
      if (event.status == SyncStatus.error) {
        setState(() {
          _syncError = event.error;
          _showErrorBanner = true;
        });
      } else {
        setState(() {
          _syncError = null;
          _showErrorBanner = false;
        });
      }
      _hideStatusTimer?.cancel();
      if (event.status == SyncStatus.completedFirstGalleryImport ||
          event.status == SyncStatus.completedBackup) {
        _hideStatusTimer = Timer(const Duration(seconds: 2), () {
          setState(() => _showStatus = false);
        });
      } else {
        setState(() {
          _showStatus = true;
        });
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

    super.initState();
  }

  @override
  void dispose() {
    _hideStatusTimer?.cancel();
    _subscription.cancel();
    _notificationSubscription.cancel();
    _christmasBannerSubscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        if (isChristmasPeriod()) const ChristmasLightsBanner(),
        HomeHeaderWidget(
          centerWidget: _showStatus && !_showErrorBanner
              ? GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    routeToPage(
                      context,
                      _isPausedDueToNetwork
                          ? const BackupSettingsScreen()
                          : const BackupStatusScreen(),
                      forceCustomPageRoute: true,
                    ).ignore();
                  },
                  child: SyncStatusWidget(
                    onNewUpload: _lastDetails == null
                        ? null
                        : () => ++_uploadCount,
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
        if (_showErrorBanner) HeaderErrorWidget(error: _syncError),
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

class SyncStatusWidget extends StatefulWidget {
  const SyncStatusWidget({this.onNewUpload, super.key});

  final int Function()? onNewUpload;

  @override
  State<SyncStatusWidget> createState() => _SyncStatusWidgetState();
}

class _SyncStatusWidgetState extends State<SyncStatusWidget>
    with WidgetsBindingObserver {
  static const Duration kSleepDuration = Duration(milliseconds: 3000);

  SyncStatusUpdate? _event;
  int? _milestone;
  FileUploadedEvent? _latestUpload;
  FileUploadedEvent? _homeGalleryUpload;
  bool _isCheckingHomeGallery = false;
  bool _shouldCheckHomeGallery = false;
  late StreamSubscription<SyncStatusUpdate> _subscription;
  late StreamSubscription<FileUploadedEvent> _fileUploadedSubscription;
  late StreamSubscription<Event> _homeGalleryChangeSubscription;

  @override
  void initState() {
    WidgetsBinding.instance.addObserver(this);
    _subscription = Bus.instance.on<SyncStatusUpdate>().listen((event) {
      setState(() {
        _event = event;
        if (event.wasStopped ||
            event.status == SyncStatus.paused ||
            event.status == SyncStatus.error) {
          _milestone = null;
        }
      });
    });
    _fileUploadedSubscription = Bus.instance.on<FileUploadedEvent>().listen((
      event,
    ) {
      if (event.thumbnail != null) {
        _latestUpload = event;
        _checkHomeGallery().ignore();
      }
      _checkMilestone(event);
    });
    _homeGalleryChangeSubscription = Bus.instance
        .on<Event>()
        .where(
          (event) =>
              event is FilesUpdatedEvent ||
              event is ForceReloadHomeGalleryEvent,
        )
        .listen((event) {
          final latest = _latestUpload;
          if (latest != null && !_isRedundantUploadEvent(event, latest.file)) {
            _checkHomeGallery().ignore();
          }
        });
    _event = SyncService.instance.getLastSyncStatusEvent();
    super.initState();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) _milestone = null;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _milestone != null) {
      setState(() => _milestone = null);
    }
  }

  void _checkMilestone(FileUploadedEvent event) {
    final status = _event?.status;
    if ((status != SyncStatus.preparingForUpload &&
            status != SyncStatus.inProgress) ||
        event.isReupload ||
        !event.file.isUploaded ||
        event.file.ownerID == null ||
        event.file.ownerID != Configuration.instance.getUserID()) {
      return;
    }
    final count = widget.onNewUpload?.call();
    if (count == null || (count != 1000 && count % 5000 != 0)) return;

    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed &&
        TickerMode.valuesOf(context).enabled &&
        ModalRoute.isCurrentOf(context) == true &&
        Scaffold.maybeOf(context)?.isDrawerOpen != true &&
        BackupMilestone.canShow(context) &&
        !SyncService.instance.largeBackupSessionTracker.isStandbyScreenActive) {
      setState(() => _milestone = count);
    }
  }

  bool _isRedundantUploadEvent(Event event, EnteFile latest) {
    return event is FilesUpdatedEvent &&
        (event.source == "uploadCompleted" || event.source == "fileUpload") &&
        event.updatedFiles.isNotEmpty &&
        event.updatedFiles.every(
          (file) =>
              file.uploadedFileID != latest.uploadedFileID ||
              file.collectionID == latest.collectionID,
        );
  }

  Future<void> _checkHomeGallery() async {
    _shouldCheckHomeGallery = true;
    if (_isCheckingHomeGallery) {
      return;
    }
    _isCheckingHomeGallery = true;
    try {
      while (mounted && _shouldCheckHomeGallery) {
        _shouldCheckHomeGallery = false;
        final largeBackupSession =
            SyncService.instance.largeBackupSessionTracker;
        final latest = _latestUpload;
        final onHomeGallery =
            latest != null &&
                !largeBackupSession.isStandbyScreenActive &&
                await _isOnHomeGallery(latest.file) &&
                !largeBackupSession.isStandbyScreenActive
            ? latest
            : null;
        if (mounted && !identical(onHomeGallery, _homeGalleryUpload)) {
          setState(() {
            _homeGalleryUpload = onHomeGallery;
          });
        }
      }
    } finally {
      _isCheckingHomeGallery = false;
    }
  }

  Future<bool> _isOnHomeGallery(EnteFile upload) async {
    final uploadedFileID = upload.uploadedFileID;
    if (uploadedFileID == null) {
      return false;
    }
    final albumCopies = await FilesDB.instance
        .getUploadedFileInCollections(uploadedFileID, {
          ...CollectionsService.instance.collectionIDToCollections.keys,
          ?upload.collectionID,
        });
    if (albumCopies.any(
      (copy) => copy.magicMetadata.visibility != visibleVisibility,
    )) {
      return false;
    }
    final shown = await applyDBFilters(
      albumCopies,
      HomeGalleryWidget.filterOptions(
        hideSharedItems: localSettings.hideSharedItemsFromHomeGallery,
      ),
    );
    return shown.isNotEmpty;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _subscription.cancel();
    _fileUploadedSubscription.cancel();
    _homeGalleryChangeSubscription.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool isNotOutdatedEvent =
        _event != null &&
        (_event!.status == SyncStatus.completedBackup ||
            _event!.status == SyncStatus.completedFirstGalleryImport) &&
        (DateTime.now().microsecondsSinceEpoch - _event!.timestamp >
            kSleepDuration.inMicroseconds);
    if (_event == null ||
        isNotOutdatedEvent ||
        // StatusBarWidget handles sync errors.
        _event!.status == SyncStatus.error) {
      return const SizedBox.shrink();
    }
    final event = _event!;
    final isUploading = event.status == SyncStatus.inProgress;
    final isPaused = event.status == SyncStatus.paused || event.wasStopped;
    final isBackupComplete =
        event.status == SyncStatus.completedBackup && !event.wasStopped;
    final indicator = BackupStatusIndicator(
      caption: _getRefreshingText(context),
      progress: isBackupComplete
          ? 1
          : isUploading && event.total! > 0
          ? event.completed! / event.total!
          : null,
      thumbnail: isUploading || isPaused || isBackupComplete
          ? _homeGalleryUpload?.thumbnail
          : null,
      isPaused: isPaused,
      isDone: isBackupComplete,
    );
    final milestone = _milestone;
    if (milestone == null) return indicator;
    return BackupMilestone(
      key: ValueKey(milestone),
      count: milestone,
      isDone: isBackupComplete,
      onEnd: () => setState(() => _milestone = null),
      child: indicator,
    );
  }

  String _getRefreshingText(BuildContext context) {
    if (_event == null) {
      return context.strings.loadingGallery;
    }
    if (_event!.status == SyncStatus.startedFirstGalleryImport ||
        _event!.status == SyncStatus.completedFirstGalleryImport) {
      return context.strings.loadingGallery;
    }
    if (_event!.status == SyncStatus.applyingRemoteDiff) {
      return context.strings.syncing;
    }
    if (_event!.status == SyncStatus.preparingForUpload) {
      if (_event!.total == null || _event!.total! <= 0) {
        return context.strings.encryptingBackup;
      } else if (_event!.total == 1) {
        return context.strings.uploadingSingleMemory;
      } else {
        return context.strings.uploadingMultipleMemories(
          count: NumberFormat().format(_event!.total!),
        );
      }
    }
    if (_event!.status == SyncStatus.inProgress) {
      final format = NumberFormat();
      return context.strings.syncProgress(
        completed: format.format(_event!.completed!),
        total: format.format(_event!.total!),
      );
    }
    if (_event!.status == SyncStatus.paused) {
      return _event!.reason;
    }
    if (_event!.status == SyncStatus.error) {
      return _event!.reason;
    }
    if (_event!.status == SyncStatus.completedBackup) {
      if (_event!.wasStopped) {
        return context.strings.syncStopped;
      }
    }
    return context.strings.allMemoriesPreserved;
  }
}
