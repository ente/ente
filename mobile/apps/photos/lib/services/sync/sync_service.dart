import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/errors.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/events/account_configured_event.dart';
import 'package:photos/events/subscription_purchased_event.dart';
import 'package:photos/events/sync_finished_event.dart';
import 'package:photos/events/sync_status_update_event.dart';
import 'package:photos/events/trigger_logout_event.dart';
import 'package:photos/main.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/upload/service/file_uploader.dart';
import 'package:photos/service_locator.dart';
import 'package:photos/services/language_service.dart';
import 'package:photos/services/notification_service.dart';
import 'package:photos/services/sync/large_backup_session_tracker.dart';
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:photos/services/sync/offline_import_metadata_service.dart';
import 'package:photos/services/sync/remote_sync_service.dart';
import 'package:photos/utils/device_storage_error.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SyncService {
  final _logger = Logger("SyncService");
  final largeBackupSessionTracker = LargeBackupSessionTracker();
  final LocalSyncService _localSyncService;
  final RemoteSyncService _remoteSyncService;
  final _uploader = FileUploader.instance;
  bool _syncStopRequested = false;
  Completer<bool>? _existingSync;
  late SharedPreferences _prefs;
  SyncStatusUpdate? _lastSyncStatusEvent;
  bool _isInitialized = false;

  static const kLastStorageLimitExceededNotificationPushTime =
      "last_storage_limit_exceeded_notification_push_time";

  SyncService._privateConstructor()
    : _localSyncService = LocalSyncService.instance,
      _remoteSyncService = RemoteSyncService.instance;

  @visibleForTesting
  SyncService.forTesting(this._localSyncService, this._remoteSyncService);

  static final SyncService instance = SyncService._privateConstructor();

  Future<void> init(SharedPreferences preferences) async {
    _prefs = preferences;
    if (Platform.isIOS) {
      _logger.info("Clearing file cache");
      await PhotoManager.clearFileCache();
      _logger.info("Cleared file cache");
    }
    if (!_isInitialized) {
      _isInitialized = true;
      _registerListeners();
    }
  }

  void _registerListeners() {
    Bus.instance.on<SubscriptionPurchasedEvent>().listen((event) {
      _uploader.clearQueue(SilentlyCancelUploadsError());
      sync();
    });

    Bus.instance.on<AccountConfiguredEvent>().listen((event) {
      // This listener is only a transition hook for local-gallery -> online
      // login. First import must have materialized local rows before remote
      // sync can merge server files into them.
      if (!Configuration.instance.hasConfiguredAccount() ||
          isLocalGalleryMode) {
        _logger.info(
          "Account configured event ignored; account is not ready for online sync",
        );
        return;
      }
      if (!_localSyncService.hasCompletedFirstImport()) {
        _logger.info(
          "Account configured event ignored; first gallery import is not completed",
        );
        return;
      }
      if (isSyncInProgress()) {
        _logger.info(
          "Account configured while sync is already in progress, skipping extra trigger",
        );
        return;
      }
      _logger.info("Account configured, triggering sync");
      unawaited(sync());
    });

    Connectivity().onConnectivityChanged.listen((
      List<ConnectivityResult> result,
    ) {
      _logger.info("Connectivity change detected " + result.toString());
      if (Configuration.instance.hasConfiguredAccount()) {
        sync();
      }
    });

    Bus.instance.on<SyncStatusUpdate>().listen((event) {
      largeBackupSessionTracker.update(event);
      _logger.info("Sync status received " + event.toString());
      _lastSyncStatusEvent = event;
      if (event.status == SyncStatus.completedFirstGalleryImport &&
          Configuration.instance.hasConfiguredAccount() &&
          !isLocalGalleryMode &&
          !isSyncInProgress()) {
        unawaited(sync());
      }
    });
  }

  // Only logout may wait on this future; other uses are prone to sync races.
  Future<bool> existingSync() async {
    return _existingSync?.future ?? Future.value(true);
  }

  Future<bool> sync() async {
    if (!_isInitialized) {
      _logger.warning("Sync requested before init, skipping");
      return false;
    }
    if (_existingSync != null) {
      _logger.warning("Sync already in progress, skipping.");
      return _existingSync!.future;
    }
    _syncStopRequested = false;
    _existingSync = Completer<bool>();
    bool successful = false;
    try {
      if (!await _doSync()) return false;
      if (_lastSyncStatusEvent != null &&
          _lastSyncStatusEvent!.status !=
              SyncStatus.completedFirstGalleryImport &&
          _lastSyncStatusEvent!.status != SyncStatus.completedBackup) {
        Bus.instance.fire(SyncStatusUpdate(SyncStatus.completedBackup));
      }
      successful = true;
    } on WiFiUnavailableError {
      _logger.warning("Not uploading over mobile data");
      Bus.instance.fire(
        SyncStatusUpdate(SyncStatus.paused, reason: "Waiting for WiFi..."),
      );
    } on SyncStopRequestedError {
      _syncStopRequested = false;
      Bus.instance.fire(
        SyncStatusUpdate(SyncStatus.completedBackup, wasStopped: true),
      );
    } on NoActiveSubscriptionError {
      Bus.instance.fire(
        SyncStatusUpdate(SyncStatus.error, error: NoActiveSubscriptionError()),
      );
    } on StorageLimitExceededError {
      _showStorageLimitExceededNotification();
      Bus.instance.fire(
        SyncStatusUpdate(SyncStatus.error, error: StorageLimitExceededError()),
      );
    } on DeviceStorageFullError catch (e) {
      Bus.instance.fire(SyncStatusUpdate(SyncStatus.error, error: e));
    } on UnauthorizedError {
      _logger.info("Logging user out");
      Bus.instance.fire(TriggerLogoutEvent());
    } catch (e) {
      if (isDeviceStorageFullError(e)) {
        _logger.warning("Device storage is full during sync", e);
        Bus.instance.fire(
          SyncStatusUpdate(SyncStatus.error, error: DeviceStorageFullError()),
        );
        return false;
      }
      if (e is DioException) {
        if (e.type == DioExceptionType.connectionTimeout ||
            e.type == DioExceptionType.sendTimeout ||
            e.type == DioExceptionType.receiveTimeout ||
            e.type == DioExceptionType.connectionError ||
            e.type == DioExceptionType.unknown) {
          Bus.instance.fire(
            SyncStatusUpdate(
              SyncStatus.paused,
              reason: "Waiting for network...",
            ),
          );
          _logger.severe("unable to connect", e, StackTrace.current);
          return false;
        }
      }
      _logger.severe("backup failed", e, StackTrace.current);
      Bus.instance.fire(SyncStatusUpdate(SyncStatus.error));
      rethrow;
    } finally {
      _existingSync?.complete(successful);
      _existingSync = null;
      _lastSyncStatusEvent = null;
      _logger.info("Syncing completed");
      Bus.instance.fire(SyncFinishedEvent());
    }
    return successful;
  }

  void stopSync() {
    _logger.info("Sync stop requested");
    _syncStopRequested = true;
  }

  bool shouldStopSync() {
    return _syncStopRequested;
  }

  bool isSyncInProgress() {
    return _existingSync != null;
  }

  SyncStatusUpdate? getLastSyncStatusEvent() {
    return _lastSyncStatusEvent;
  }

  Future<void> onPermissionGranted() async {
    final runningSync = _existingSync?.future;
    if (runningSync != null) {
      await runningSync;
    }
    await sync();
  }

  void onDeviceCollectionSet(Set<int> collectionIDs) {
    _uploader.removeFromQueueWhere((file) {
      return !collectionIDs.contains(file.collectionID);
    }, UserCancelledUploadError());
  }

  void onVideoBackupPaused() {
    _uploader.removeFromQueueWhere((file) {
      return file.fileType == FileType.video;
    }, UserCancelledUploadError());
  }

  Future<bool> _doSync() async {
    _logger.info("[SYNC] Starting local sync");
    await _localSyncService.sync();
    if (isLocalGalleryMode) {
      await _localSyncService.syncAll();
      if (Platform.isAndroid) {
        final processing = OfflineImportMetadataService.instance
            .processPendingFiles(
              batchSize: isProcessBg
                  ? 10
                  : OfflineImportMetadataService.kDefaultBatchSize,
            );
        if (isProcessBg) {
          await processing;
        } else {
          unawaited(processing);
        }
      }
      _logger.info(
        "[SYNC] Local gallery mode${Platform.isAndroid ? '' : ' (non-Android, no metadata processing)'}, skipping remote sync",
      );
      return true;
    }

    final bool allowRemoteSync =
        _localSyncService.hasCompletedFirstImportOrBypassed() &&
        !isLocalGalleryMode;

    if (allowRemoteSync) {
      _logger.info("[SYNC] Starting remote sync");
      if (!await _remoteSyncService.sync()) return false;

      final shouldSync = await _localSyncService.syncAll();
      if (shouldSync) {
        _logger.info("[SYNC] Starting second remote sync");
        if (!await _remoteSyncService.sync()) return false;
      }

      if (!isProcessBg) {
        await smartAlbumsService.syncSmartAlbums();
      }
    } else {
      _logger.info("[SYNC] First import not completed, skipping remote");
    }
    return true;
  }

  void _showStorageLimitExceededNotification() async {
    final lastNotificationShownTime =
        _prefs.getInt(kLastStorageLimitExceededNotificationPushTime) ?? 0;
    final now = DateTime.now().microsecondsSinceEpoch;
    if ((now - lastNotificationShownTime) > microSecondsInDay) {
      await _prefs.setInt(kLastStorageLimitExceededNotificationPushTime, now);
      final s = await LanguageService.locals;
      // ignore: unawaited_futures
      NotificationService.instance.showNotification(
        s.storageLimitExceeded,
        s.sorryWeHadToPauseYourBackups,
      );
    }
  }
}
