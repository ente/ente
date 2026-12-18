import "dart:async";
import "dart:io" show File, Platform;

import "package:connectivity_plus/connectivity_plus.dart";
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:ente_pure_utils/ente_pure_utils.dart"
    show deleteFileSystemEntityIfPresent;
import "package:flutter/foundation.dart" show kDebugMode;
import "package:flutter/widgets.dart" show AppLifecycleState, WidgetsBinding;
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/app_mode_changed_event.dart";
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/compute_control_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/main.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/ml/clip.dart";
import "package:photos/models/ml/face/face.dart";
import "package:photos/models/ml/ml_versions.dart";
import "package:photos/module/download/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/face_clustering.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/face_clustering_service.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/graph_face_clustering.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/ml_indexing_runtime.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/ml_process_lock.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/search_service.dart";
import "package:photos/services/video_preview_service.dart";
import "package:photos/src/rust/api/ml_db_api.dart" show RegroupPolicy;
import "package:photos/utils/file_key.dart";
import "package:photos/utils/ml_util.dart";
import "package:photos/utils/network_util.dart";
import "package:photos/utils/ram_check_util.dart";

class MLService {
  final _logger = Logger("MLService");

  MLService._privateConstructor();
  static final instance = MLService._privateConstructor();

  bool _isInitialized = false;

  int? _lastRemoteFetch;
  static const int _kRemoteFetchCooldownOnLite = 1000 * 60 * 5;
  static const int _kStartupOwnedRemoteHydrationMissingFileThreshold = 200;
  Future<void>? _ownedRemoteHydrationFuture;
  bool _hasScheduledStartupOwnedRemoteHydration = false;

  late String client;

  bool get showClusteringIsHappening => _clusteringIsHappening;

  bool debugIndexingDisabled = false;
  bool _clusteringIsHappening = false;
  bool _facesClusteredByLastRun = false;
  bool _faceRegroupAllowedInBackground = false;
  bool _mlControllerStatus = false;
  bool _rerunRequested = false;
  bool _pendingForcedRun = false;
  bool _indexingWaitingForWifi = false;
  final Set<MlRunControl> _runControls = {};
  MlRunControl? _activeRunControl;
  Timer? _deniedRunRetryTimer;
  Timer? _predownloadLocalModelsTimer;

  static const _kPredownloadLocalModelsDelay = Duration(seconds: 10);
  static const _kDeniedRunRetryDelay = Duration(seconds: 15);
  static const _kVectorGraphBuildBatch = 2000;
  static const _kVectorRewriteBatch = 5000;
  static const _fileEventSourcesWithoutMLWork = {
    "favoriteAdd",
    "favoriteRemove",
    "addTo",
    "moveTo",
    "pendingFilesAdd",
    "hiddenCleanup",
    "deleteLocal",
    "download",
  };
  static const _collectionEventSourcesAlsoSentAsFileEvent = {
    "syncUpdateFromRemote",
    "restore",
  };

  bool get isRunningML =>
      MlProcessLock.instance.activeOperation == MlOperation.fullRun;

  bool get _canRegroupFaces => !isProcessBg || _faceRegroupAllowedInBackground;

  static const _kForceClusteringFaceCount = 8000;
  static const _kForceClusteringFaceCountLocalGallery = 100;
  static const _rewindCheckInterval = Duration(minutes: 5);
  static const _clusteringCheckInterval = Duration(minutes: 5);
  int _forceClusteringFaceCountForMode(MLMode mode) {
    return mode == MLMode.localGallery
        ? _kForceClusteringFaceCountLocalGallery
        : _kForceClusteringFaceCount;
  }

  FaceClustering get _faceClustering => isLocalGalleryMode
      ? FaceClustering.localGalleryInstance
      : FaceClustering.instance;

  MLDataDB _dbForMode(MLMode mode) {
    return mode == MLMode.localGallery
        ? MLDataDB.localGalleryInstance
        : MLDataDB.instance;
  }

  Future<void> init() async {
    if (_isInitialized) {
      _schedulePredownloadLocalModels();
      scheduleStartupOwnedRemoteHydration();
      if (!isProcessBg && flagService.continuousML && hasGrantedMLConsent) {
        _mlControllerStatus = computeController.shouldRunCompute;
        triggerML();
      }
      return;
    }
    _logger.info("init called");

    await checkDeviceTotalRAM();

    FaceClusteringService.init(localSettings);

    final packageInfo = ServiceLocator.instance.packageInfo;
    client = "${packageInfo.packageName}/${packageInfo.version}";
    _logger.info("client: $client");

    Bus.instance.on<ComputeControlEvent>().listen((event) {
      if (!hasGrantedMLConsent) {
        if (!isProcessBg && event.shouldRun) {
          VideoPreviewService.instance.queueFiles(duration: Duration.zero);
        }
        return;
      }

      _mlControllerStatus = event.shouldRun;
      if (_mlControllerStatus) {
        _logger.info(
          "MLController allowed running ML, faces indexing starting",
        );
        // Background start is driven manually from _runMinimally to avoid
        // duplicate runAllML invocations in the same cycle.
        if (!isProcessBg) {
          unawaited(runAllML());
        }
      } else {
        _logger.info(
          "MLController stopped running ML, stopping any active ML run",
        );
        stopActiveRun(MlStopReason.controller);
      }
    });
    Bus.instance.on<FilesUpdatedEvent>().listen((event) {
      if (isProcessBg ||
          !flagService.continuousML ||
          !hasGrantedMLConsent ||
          event.type != EventType.addedOrUpdated ||
          event.updatedFiles.isEmpty ||
          _fileEventSourcesWithoutMLWork.contains(event.source) ||
          (event is CollectionUpdatedEvent &&
              _collectionEventSourcesAlsoSentAsFileEvent.contains(
                event.source,
              ))) {
        return;
      }
      _runOrQueueML();
    });
    // Every setAppMode call site fires this event, so a latched stop fully
    // replaces polled mode checks inside the pipeline.
    Bus.instance.on<AppModeChangedEvent>().listen((_) {
      stopActiveRun(MlStopReason.modeChanged);
      if (!isProcessBg && flagService.continuousML && hasGrantedMLConsent) {
        _runOrQueueML();
      }
    });
    Connectivity().onConnectivityChanged.listen((connections) async {
      if (isProcessBg ||
          !flagService.continuousML ||
          !_indexingWaitingForWifi ||
          connections.contains(ConnectivityResult.none) ||
          !await canUseHighBandwidth()) {
        return;
      }
      _runOrQueueML();
    });
    _syncMlControllerStatus();

    _isInitialized = true;
    _schedulePredownloadLocalModels();
    scheduleStartupOwnedRemoteHydration();
    if (!isProcessBg && flagService.continuousML && hasGrantedMLConsent) {
      triggerML();
    }
    _logger.info('init done');
  }

  void _syncMlControllerStatus() {
    if (!hasGrantedMLConsent) {
      return;
    }
    if (!isProcessBg && !flagService.continuousML) {
      return;
    }
    _mlControllerStatus = computeController.shouldRunCompute;
    _logger.info("Init synced MLController status to $_mlControllerStatus");
  }

  void _runOrQueueML() {
    if (isRunningML) {
      _rerunRequested = true;
    } else {
      triggerML();
    }
  }

  Future<void> _maybePredownloadLocalModels() async {
    if (isProcessBg) {
      return;
    }
    if (!hasGrantedMLConsent) {
      return;
    }
    if (!localSettings.isMLLocalIndexingEnabled) {
      _logger.info(
        "Skipping ML model predownload because local indexing is disabled",
      );
      return;
    }
    if (MLModelDownloadService.instance.areModelsDownloaded(
      onlyIndexingModels: false,
    )) {
      return;
    }
    try {
      await MLModelDownloadService.instance.ensureModelsDownloaded(
        onlyIndexingModels: false,
      );
    } catch (e, s) {
      _logger.warning("Failed to predownload local ML models", e, s);
    }
  }

  void scheduleStartupOwnedRemoteHydration() {
    if (_hasScheduledStartupOwnedRemoteHydration ||
        isProcessBg ||
        !hasGrantedMLConsent ||
        isLocalGalleryMode ||
        !localSettings.remoteFetchEnabled) {
      return;
    }
    _hasScheduledStartupOwnedRemoteHydration = true;
    unawaited(_runStartupOwnedRemoteHydration());
  }

  Future<void> _runStartupOwnedRemoteHydration() async {
    if (!hasGrantedMLConsent || isLocalGalleryMode) {
      return;
    }
    try {
      await hydrateRemoteEmbeddingsForOwnedFiles(
        reason: "startup",
        refreshFileDataStatus: true,
        skipHydrationIfCandidateFileCountAtMost:
            _kStartupOwnedRemoteHydrationMissingFileThreshold,
      );
    } catch (e, s) {
      _logger.warning(
        "Skipping startup-owned remote ML hydration because owned hydration failed",
        e,
        s,
      );
    }
    _runDeniedRunRetryNow();
  }

  Future<void> hydrateRemoteEmbeddingsForOwnedFiles({
    required String reason,
    bool refreshFileDataStatus = false,
    int? skipHydrationIfCandidateFileCountAtMost,
  }) async {
    if (isProcessBg ||
        isLocalGalleryMode ||
        !hasGrantedMLConsent ||
        !localSettings.remoteFetchEnabled) {
      return;
    }
    final existing = _ownedRemoteHydrationFuture;
    if (existing != null) {
      _logger.info(
        "Owned remote ML hydration already running, joining existing run ($reason)",
      );
      return existing;
    }
    final control = MlRunControl();
    final attempt = await _runExclusiveWithControl(
      MlOperation.startupRemoteHydration,
      control,
      () async {
        final future = _runOwnedRemoteHydrationSafely(
          reason: reason,
          control: control,
          refreshFileDataStatus: refreshFileDataStatus,
          skipHydrationIfCandidateFileCountAtMost:
              skipHydrationIfCandidateFileCountAtMost,
        );
        _ownedRemoteHydrationFuture = future;
        try {
          await future;
        } finally {
          if (identical(_ownedRemoteHydrationFuture, future)) {
            _ownedRemoteHydrationFuture = null;
          }
        }
      },
    );
    if (attempt != MlLockAttempt.ran) {
      _logger.info(
        "Skipping owned remote ML hydration ($reason): ml process lock "
        "denied (${attempt.name})",
      );
    }
  }

  Future<void> _runOwnedRemoteHydrationSafely({
    required String reason,
    required MlRunControl control,
    required bool refreshFileDataStatus,
    int? skipHydrationIfCandidateFileCountAtMost,
  }) async {
    assert(MlProcessLock.instance.isBusy, "ml funnel must be held");
    if (control.stopRequested) {
      _logRunStopped(control, "before owned remote hydration started");
      return;
    }
    if (refreshFileDataStatus) {
      try {
        await fileDataService.syncFDStatus();
      } catch (e, s) {
        _logger.warning(
          "Skipping owned remote ML hydration ($reason) because FD status refresh failed",
          e,
          s,
        );
        return;
      }
      if (control.stopRequested) {
        _logRunStopped(control, "after FD status refresh");
        return;
      }
    }
    try {
      final summary = await hydrateOwnedRemoteMLData(
        mlDataDB: MLDataDB.instance,
        control: control,
        skipHydrationIfCandidateFileCountAtMost:
            skipHydrationIfCandidateFileCountAtMost,
      );
      if (summary.candidateFiles == 0) {
        _logger.info(
          "Skipping owned remote ML hydration ($reason): no owned files need remote hydration",
        );
        return;
      }
      if (summary.skippedDueToCandidateThreshold) {
        _logger.info(
          "Skipping owned remote ML hydration ($reason): only ${summary.candidateFiles} "
          "owned files are missing remote ML data (threshold: > "
          "$skipHydrationIfCandidateFileCountAtMost)",
        );
        return;
      }
      _logger.info(
        "Owned remote ML hydration ($reason) finished for ${summary.candidateFiles} files "
        "(faces hydrated: ${summary.hydratedFaces}, clip hydrated: ${summary.hydratedClips}, "
        "still pending local ML: ${summary.remainingLocalMl})",
      );
    } catch (e, s) {
      _logger.warning("Owned remote ML hydration ($reason) failed", e, s);
    }
  }

  void _schedulePredownloadLocalModels() {
    if (isProcessBg || _predownloadLocalModelsTimer?.isActive == true) {
      return;
    }
    _predownloadLocalModelsTimer = Timer(_kPredownloadLocalModelsDelay, () {
      _predownloadLocalModelsTimer = null;
      unawaited(_maybePredownloadLocalModels());
    });
  }

  bool canFetch() {
    if (localSettings.isMLLocalIndexingEnabled) return true;
    if (_lastRemoteFetch == null) {
      _lastRemoteFetch = DateTime.now().millisecondsSinceEpoch;
      return true;
    }
    final intDiff = DateTime.now().millisecondsSinceEpoch - _lastRemoteFetch!;
    final bool canFetch = intDiff > _kRemoteFetchCooldownOnLite;
    if (canFetch) {
      _lastRemoteFetch = DateTime.now().millisecondsSinceEpoch;
    }
    return canFetch;
  }

  Future<void> _sync() async {
    await fileDataService.syncFDStatus();
    await PersonService.instance.sync();
  }

  Future<MlRunDisposition> runAllML({
    bool force = false,
    bool remoteSyncOnly = false,
    bool allowImageIndexing = true,
    int? maxFilesToIndex,
    MlRunControl? control,
    Duration? lockWait,
    bool allowFaceRegroup = false,
  }) async {
    final runControl = control ?? MlRunControl();
    final forced = force || _pendingForcedRun;
    // A latched stop always wins, force included.
    if (runControl.stopRequested) {
      _logger.info(
        "runAllML skipped, stop already requested "
        "(${runControl.stopReason?.name})",
      );
      return MlRunDisposition.stopped;
    }
    if (isRunningML) {
      _logger.info("runAllML called while already running, skipping");
      if (forced) _pendingForcedRun = true;
      if (!isProcessBg && flagService.continuousML && hasGrantedMLConsent) {
        _rerunRequested = true;
      } else {
        _scheduleDeniedRunRetry();
      }
      return MlRunDisposition.denied;
    }
    if (!hasGrantedMLConsent) {
      _logger.info("runAllML called without ML consent, skipping");
      return MlRunDisposition.denied;
    }
    // On iOS the main engine may be woken without being resumed; the resume
    // hook re-triggers ML, so no retry is scheduled here.
    if (!forced &&
        !isProcessBg &&
        Platform.isIOS &&
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      _logger.info("runAllML skipped, app is not resumed");
      return MlRunDisposition.denied;
    }
    final MLMode mode = isLocalGalleryMode
        ? MLMode.localGallery
        : MLMode.enteGallery;
    if (forced) {
      _mlControllerStatus = true;
    }
    if (!_canRunMLFunction(function: "AllML") && !forced) {
      return MlRunDisposition.denied;
    }
    if (!forced && !computeController.requestCompute(ml: true)) {
      return MlRunDisposition.denied;
    }
    var disposition = MlRunDisposition.completed;
    try {
      final attempt = await _runExclusiveWithControl(
        MlOperation.fullRun,
        runControl,
        () async {
          _rerunRequested = false;
          _pendingForcedRun = false;
          _indexingWaitingForWifi = false;
          disposition = await _runAllMLProtected(
            mode: mode,
            force: forced,
            remoteSyncOnly: remoteSyncOnly,
            allowImageIndexing: allowImageIndexing,
            maxFilesToIndex: maxFilesToIndex,
            control: runControl,
            allowFaceRegroup: allowFaceRegroup,
          );
        },
        lockWait: lockWait,
      );
      if (attempt != MlLockAttempt.ran) {
        _logger.info("runAllML denied the ml process lock (${attempt.name})");
        disposition = MlRunDisposition.denied;
        if (!runControl.stopRequested) {
          if (forced) _pendingForcedRun = true;
          _scheduleDeniedRunRetry();
        }
      }
    } catch (e, s) {
      _logger.severe("runAllML failed", e, s);
      disposition = MlRunDisposition.failed;
    } finally {
      computeController.releaseCompute(ml: true);
    }
    if (disposition == MlRunDisposition.completed && _mlControllerStatus) {
      await rewindService.refresh(
        afterMlRun: true,
        justClustered: _facesClusteredByLastRun,
      );
    }
    if (!isProcessBg &&
        flagService.continuousML &&
        _rerunRequested &&
        disposition != MlRunDisposition.denied &&
        runControl.stopReason != MlStopReason.corruptModel) {
      _rerunRequested = false;
      triggerML();
    }
    return disposition;
  }

  // FG-only: one coalesced retry after a lock denial, because the natural
  // ComputeControlEvent re-trigger only fires on an interaction or health
  // transition — without this, an untouched device would stall until the
  // next user interaction. Preconditions are re-validated when it fires.
  void _scheduleDeniedRunRetry() {
    if (isProcessBg) return;
    if (_deniedRunRetryTimer != null) return;
    _deniedRunRetryTimer = Timer(_kDeniedRunRetryDelay, () {
      _deniedRunRetryTimer = null;
      if (!hasGrantedMLConsent) return;
      if (MlProcessLock.instance.isBusy) {
        _scheduleDeniedRunRetry();
        return;
      }
      triggerML();
    });
  }

  void _runDeniedRunRetryNow() {
    final retryTimer = _deniedRunRetryTimer;
    if (retryTimer == null) return;
    retryTimer.cancel();
    _deniedRunRetryTimer = null;
    triggerML();
  }

  Future<MlRunDisposition> _runAllMLProtected({
    required MLMode mode,
    required bool force,
    required bool remoteSyncOnly,
    required bool allowImageIndexing,
    required int? maxFilesToIndex,
    required MlRunControl control,
    required bool allowFaceRegroup,
  }) async {
    assert(MlProcessLock.instance.isBusy, "ml funnel must be held");
    _facesClusteredByLastRun = false;
    _faceRegroupAllowedInBackground = allowFaceRegroup;
    if (control.stopRequested) {
      _logRunStopped(control, "before sync");
      return MlRunDisposition.stopped;
    }
    final mlDataDB = _dbForMode(mode);
    try {
      if (remoteSyncOnly && mode == MLMode.localGallery) {
        return MlRunDisposition.completed;
      }
      await _sync();
      if (control.stopRequested) {
        _logRunStopped(control, "after sync");
        return MlRunDisposition.stopped;
      }

      if (remoteSyncOnly) {
        if (localSettings.remoteFetchEnabled && canFetch()) {
          await _fetchAndIndexAllImages(
            mode: mode,
            control: control,
            allowImageIndexing: false,
          );
        }
        if (control.stopRequested) {
          return MlRunDisposition.stopped;
        }
        await PersonService.instance.sync();
        return control.stopRequested
            ? MlRunDisposition.stopped
            : MlRunDisposition.completed;
      }

      final int unclusteredFacesCount = await mlDataDB
          .getUnclusteredFaceCount();
      if (unclusteredFacesCount > _forceClusteringFaceCountForMode(mode)) {
        _logger.info(
          "There are $unclusteredFacesCount unclustered faces, doing clustering first",
        );
        await _clusterAllImages(control: control, caughtUp: false);
      }
      if (control.stopRequested) {
        _logRunStopped(control, "after initial clustering");
        return MlRunDisposition.stopped;
      }
      var caughtUp = false;
      if (canFetch()) {
        caughtUp = await _fetchAndIndexAllImages(
          mode: mode,
          control: control,
          allowImageIndexing: allowImageIndexing,
          maxFilesToIndex: maxFilesToIndex,
        );
      }
      if (control.stopRequested) {
        _logRunStopped(control, "before final clustering");
        return MlRunDisposition.stopped;
      }
      _facesClusteredByLastRun = flagService.clusteringV2
          ? await _clusterAllImages(control: control, caughtUp: caughtUp)
          : (await mlDataDB.getUnclusteredFaceCount()) == 0 ||
                await _clusterAllImages(control: control);
      if (control.stopRequested) {
        _logRunStopped(control, "before post-run cache scheduling");
        return MlRunDisposition.stopped;
      }
      await PersonService.instance.sync();
      if (control.stopRequested) {
        _logRunStopped(control, "after post-run person sync");
        return MlRunDisposition.stopped;
      }
      if (_mlControllerStatus == true) {
        await magicCacheService.updateCache(forced: force);
        if (control.stopRequested) {
          _logRunStopped(control, "after magic cache refresh");
          return MlRunDisposition.stopped;
        }
        await memoriesCacheService.updateCache(forced: force, control: control);
        if (control.stopRequested) {
          _logRunStopped(control, "after memories cache refresh");
          return MlRunDisposition.stopped;
        }
      }
      if (mode != MLMode.localGallery) {
        await _buildPendingVectorGraphs(mlDataDB, control);
        if (control.stopRequested) {
          _logRunStopped(control, "after building vector graphs");
          return MlRunDisposition.stopped;
        }
      }
      await _rewriteVectors(mlDataDB, control);
      if (control.stopRequested) {
        _logRunStopped(control, "after rewriting vectors");
        return MlRunDisposition.stopped;
      }
      await _compactVectors(mlDataDB);
      return MlRunDisposition.completed;
    } finally {
      _logger.info("ML finished running");
      if (!isProcessBg) {
        VideoPreviewService.instance.queueFiles();
      }
    }
  }

  Future<void> _buildPendingVectorGraphs(
    MLDataDB mlDataDB,
    MlRunControl control,
  ) async {
    try {
      while (!control.stopRequested) {
        final processed = await mlDataDB.buildPendingVectorGraphs(
          maxVectors: _kVectorGraphBuildBatch,
        );
        if (processed < _kVectorGraphBuildBatch) break;
      }
    } catch (e, s) {
      _logger.warning("Failed to build pending vector graphs", e, s);
    }
  }

  Future<void> _rewriteVectors(MLDataDB mlDataDB, MlRunControl control) async {
    try {
      while (!control.stopRequested) {
        if (await mlDataDB.rewriteVectors(maxRows: _kVectorRewriteBatch)) {
          break;
        }
      }
    } catch (e, s) {
      _logger.warning("Failed to rewrite stored vectors", e, s);
    }
  }

  Future<void> _compactVectors(MLDataDB mlDataDB) async {
    try {
      await mlDataDB.compactRewrittenVectors();
    } catch (e, s) {
      _logger.warning("Failed to compact the ML database", e, s);
    }
  }

  void _logRunStopped(MlRunControl control, String where) {
    _logger.info("ML run stopped $where (${control.stopReason?.name})");
  }

  Future<MlLockAttempt> _runExclusiveWithControl(
    MlOperation operation,
    MlRunControl control,
    Future<void> Function() body, {
    Duration? lockWait,
  }) async {
    _runControls.add(control);
    try {
      return await MlProcessLock.instance.tryRunExclusive(
        operation,
        () async {
          _installRunControl(control);
          try {
            await body();
          } finally {
            _clearRunControl(control);
          }
        },
        background: isProcessBg,
        waitForAvailability: lockWait != null,
        waitDeadline: lockWait,
      );
    } finally {
      _runControls.remove(control);
    }
  }

  void _installRunControl(MlRunControl control) {
    _activeRunControl = control;
    control.attachOnStop(() {
      MLIndexingRuntime.instance.shouldPauseIndexingAndClustering = true;
    });
  }

  // The indexing stop flag is cleared here, from the outer run cleanup, and
  // nowhere else: a durable stop must survive stage-level finally blocks.
  void _clearRunControl(MlRunControl control) {
    control.detachOnStop();
    if (identical(_activeRunControl, control)) {
      _activeRunControl = null;
    }
    MLIndexingRuntime.instance.shouldPauseIndexingAndClustering = false;
  }

  void triggerML() {
    if (_mlControllerStatus || _pendingForcedRun) {
      unawaited(runAllML());
    }
  }

  void stopActiveRun(MlStopReason reason) {
    if (reason == MlStopReason.manual ||
        reason == MlStopReason.modeChanged ||
        reason == MlStopReason.logout ||
        reason == MlStopReason.corruptModel) {
      _rerunRequested = false;
      _pendingForcedRun = false;
      _indexingWaitingForWifi = false;
      _deniedRunRetryTimer?.cancel();
      _deniedRunRetryTimer = null;
    }
    for (final control in _runControls.toList(growable: false)) {
      control.requestStop(reason);
    }
  }

  Future<MlLockAttempt> fetchAndIndexAllImages({required MLMode mode}) async {
    final control = MlRunControl();
    final attempt = await _runExclusiveWithControl(
      MlOperation.indexing,
      control,
      () => _fetchAndIndexAllImages(mode: mode, control: control),
    );
    if (attempt != MlLockAttempt.ran) {
      _logger.info(
        "fetchAndIndexAllImages denied the ml process lock (${attempt.name})",
      );
    }
    return attempt;
  }

  Future<bool> _fetchAndIndexAllImages({
    required MLMode mode,
    required MlRunControl control,
    bool allowImageIndexing = true,
    int? maxFilesToIndex,
  }) async {
    assert(MlProcessLock.instance.isBusy, "ml funnel must be held");
    if (control.stopRequested) {
      _logRunStopped(control, "before indexing started");
      return false;
    }
    if (!_canRunMLFunction(function: "Indexing")) return false;

    bool rustRuntimePrepared = false;
    final inFlight = <Future<void>>{};
    Future<void> drainInFlight() => Future.wait(inFlight.toList());
    try {
      _logger.info('starting image indexing');
      if (allowImageIndexing && localSettings.isMLLocalIndexingEnabled) {
        await MLModelDownloadService.instance.ensureModelsDownloaded(
          onlyIndexingModels: true,
        );
      }
      Future<void> releaseRustRuntime() async {
        if (!rustRuntimePrepared) return;
        await MLIndexingRuntime.instance.releaseRustRuntime();
        rustRuntimePrepared = false;
      }

      var nextRewindCheck = DateTime.now();
      var checkedFirstChunk = false;
      Future<void> checkRewind() async {
        if (DateTime.now().isBefore(nextRewindCheck)) return;
        nextRewindCheck = DateTime.now().add(_rewindCheckInterval);
        await drainInFlight();
        await _addRewindMlCardsOnceIndexed(
          mode,
          control,
          beforeClustering: releaseRustRuntime,
        );
      }

      var nextClusteringCheck = DateTime.now().add(_clusteringCheckInterval);
      Future<void> checkClustering() async {
        if (!flagService.clusteringV2 ||
            !_canRegroupFaces ||
            DateTime.now().isBefore(nextClusteringCheck)) {
          return;
        }
        nextClusteringCheck = DateTime.now().add(_clusteringCheckInterval);
        await _clusterWhileIndexing(
          mode,
          control,
          beforeClustering: () async {
            await drainInFlight();
            await releaseRustRuntime();
          },
        );
      }

      Future<void> afterIndexingBatch() async {
        await checkRewind();
        await checkClustering();
      }

      final Stream<List<FileMLInstruction>> instructionStream =
          fetchEmbeddingsAndInstructions(
            fileDownloadMlLimit,
            mode: mode,
            client: client,
            control: control,
            afterRemoteBatch: afterIndexingBatch,
          );

      int fileAnalyzedCount = 0;
      int fileAttemptCount = 0;
      Object? processingError;
      StackTrace? processingStackTrace;
      final Stopwatch stopwatch = Stopwatch()..start();

      bool stopRun = false;
      bool caughtUp = true;
      await for (final chunk in instructionStream) {
        if (control.stopRequested) {
          _logRunStopped(control, "between indexing chunks");
          break;
        }
        if (!allowImageIndexing || !localSettings.isMLLocalIndexingEnabled) {
          if (localSettings.isMLLocalIndexingEnabled) caughtUp = false;
          await drainInFlight();
          await MLIndexingRuntime.instance.releaseRustRuntime();
          rustRuntimePrepared = false;
          continue;
        } else if (!(isLocalGalleryMode || await canUseHighBandwidth())) {
          _logger.info(
            'stopping indexing because user is not connected to wifi and in online mode',
          );
          caughtUp = false;
          if (!control.stopRequested) _indexingWaitingForWifi = true;
          if (maxFilesToIndex != null) {
            allowImageIndexing = false;
            continue;
          }
          break;
        } else {
          await MLModelDownloadService.instance.ensureModelsDownloaded(
            onlyIndexingModels: true,
          );
          if (!rustRuntimePrepared) {
            await MLIndexingRuntime.instance.prepareRustRuntime();
            rustRuntimePrepared = true;
          }
        }
        final instructions = maxFilesToIndex == null
            ? chunk
            : chunk.take(maxFilesToIndex - fileAttemptCount);
        for (final instruction in instructions) {
          while (inFlight.length >= fileDownloadMlLimit) {
            await Future.any(inFlight);
          }
          if (control.stopRequested) {
            _logRunStopped(control, "between indexing instructions");
            stopRun = true;
            break;
          }
          if (processingError != null) {
            stopRun = true;
            break;
          }
          final processing = _processImage(instruction).then<void>(
            (analyzed) {
              if (analyzed) fileAnalyzedCount++;
            },
            onError: (Object error, StackTrace stackTrace) {
              processingError ??= error;
              processingStackTrace ??= stackTrace;
            },
          );
          inFlight.add(processing);
          unawaited(processing.whenComplete(() => inFlight.remove(processing)));
          fileAttemptCount++;
        }
        if (fileAttemptCount == maxFilesToIndex) {
          allowImageIndexing = false;
        }
        if (stopRun) {
          break;
        }
        if (!checkedFirstChunk) {
          checkedFirstChunk = true;
          nextRewindCheck = DateTime.now();
        }
        await afterIndexingBatch();
      }
      await drainInFlight();
      final error = processingError;
      if (error != null) {
        Error.throwWithStackTrace(error, processingStackTrace!);
      }
      if (fileAnalyzedCount > 0) {
        magicCacheService.queueUpdate('fileIndexed');
      }
      final elapsedSeconds = stopwatch.elapsed.inSeconds;
      final average = fileAnalyzedCount == 0
          ? ""
          : " (avg of ${elapsedSeconds / fileAnalyzedCount} seconds per image)";
      _logger.info(
        "`indexAllImages()` finished. Analyzed $fileAnalyzedCount images, in $elapsedSeconds seconds$average",
      );
      _logStatus();
      return caughtUp && !control.stopRequested;
    } on RustCorruptModelException catch (e) {
      _logger.severe(
        "Stopping image indexing because Rust ML reported a corrupt model at ${e.modelPath}",
      );
      return false;
    } catch (e, s) {
      _logger.severe("indexAllImages failed", e, s);
      return false;
    } finally {
      await drainInFlight();
      await MLIndexingRuntime.instance.releaseRustRuntime();
    }
  }

  Future<void> _addRewindMlCardsOnceIndexed(
    MLMode mode,
    MlRunControl control, {
    required Future<void> Function() beforeClustering,
  }) async {
    if (control.stopRequested ||
        !rewindService.hasPendingMlChapters ||
        !await rewindService.hasEnoughMl()) {
      return;
    }
    _logger.info("Enough files are indexed for Rewind's ML cards");
    try {
      if ((await _dbForMode(mode).getUnclusteredFaceCount()) > 0) {
        await beforeClustering();
        if (!await _clusterAllImages(control: control, caughtUp: false)) {
          return;
        }
      }
      if (control.stopRequested) return;
      await PersonService.instance.sync();
    } catch (e, s) {
      _logger.warning("Failed to cluster for Rewind's ML cards", e, s);
      return;
    }
    if (control.stopRequested) return;
    unawaited(rewindService.refresh(afterMlRun: true, justClustered: true));
  }

  Future<void> _clusterWhileIndexing(
    MLMode mode,
    MlRunControl control, {
    required Future<void> Function() beforeClustering,
  }) async {
    if (control.stopRequested) return;
    try {
      final unclustered = await _dbForMode(mode).getUnclusteredFaceCount();
      if (unclustered == 0) return;
      _logger.info("Clustering $unclustered faces while indexing continues");
      await beforeClustering();
      await _clusterAllImages(control: control, caughtUp: false);
    } catch (e, s) {
      _logger.warning("Failed to cluster faces while indexing", e, s);
    }
  }

  Future<MlLockAttempt> clusterAllImages({bool force = false}) async {
    final control = MlRunControl();
    final attempt = await _runExclusiveWithControl(
      MlOperation.clustering,
      control,
      () => _clusterAllImages(force: force, control: control),
    );
    if (attempt != MlLockAttempt.ran) {
      _logger.info(
        "clusterAllImages denied the ml process lock (${attempt.name})",
      );
    }
    return attempt;
  }

  Future<bool> regroupFacesNow() async {
    final control = MlRunControl();
    var regrouped = false;
    final attempt = await _runExclusiveWithControl(
      MlOperation.clustering,
      control,
      () async => regrouped = await _clusterAllImages(
        force: true,
        control: control,
        regroupNow: true,
      ),
    );
    if (attempt != MlLockAttempt.ran) {
      _logger.info(
        "regroupFacesNow denied the ml process lock (${attempt.name})",
      );
    }
    return regrouped;
  }

  Future<bool> _clusterAllImages({
    required MlRunControl control,
    bool force = false,
    bool? caughtUp,
    bool regroupNow = false,
  }) async {
    assert(MlProcessLock.instance.isBusy, "ml funnel must be held");
    if (control.stopRequested) {
      _logRunStopped(control, "before clustering started");
      return false;
    }
    if (!_canRunMLFunction(function: "Clustering") && !force) return false;
    final faceClustering = _faceClustering;
    _logger.info("`clusterAllImages()` called");
    _clusteringIsHappening = true;
    final clusterAllImagesTime = DateTime.now();

    try {
      if (flagService.clusteringV2) {
        return await _clusterFacesByGraph(
              control: control,
              caughtUp: caughtUp,
              regroupNow: regroupNow,
            ) &&
            !control.stopRequested;
      }
      final completed = await runFaceClusteringWithStaleRetry(
        control: control,
        syncFeedback: () async {
          if (!isLocalGalleryMode) {
            _logger.info('Pulling remote feedback before actually clustering');
            await PersonService.instance.sync();
          } else {
            _logger.info("Skipping person metadata in local gallery mode");
          }
        },
        getClusterMutationEpoch: faceClustering.getClusterMutationEpoch,
        loadRejectedClusters: () async {
          final faceIdNotToCluster = <String, List<String>>{};
          if (!isLocalGalleryMode) {
            final persons = await PersonService.instance.getPersons();
            for (final person in persons) {
              if (person.data.rejectedFaceIDs.isNotEmpty) {
                final personClusters = person.data.assigned
                    .map((e) => e.id)
                    .toList();
                for (final faceID in person.data.rejectedFaceIDs) {
                  (faceIdNotToCluster[faceID] ??= []).addAll(personClusters);
                }
              }
            }
          }
          return faceIdNotToCluster;
        },
        loadFileCreationTimes: _loadFileCreationTimes,
        clusterAllFaces: faceClustering.clusterAllFaces,
        logger: _logger,
      );
      if (completed) {
        _logger.info(
          'clusterAllImages() finished, in '
          '${DateTime.now().difference(clusterAllImagesTime).inSeconds} seconds',
        );
      } else if (control.stopRequested) {
        _logRunStopped(control, "during clustering");
      } else {
        _logger.warning(
          "`clusterAllImages` did not complete after retrying stale clustering runs",
        );
      }
      return completed && !control.stopRequested;
    } catch (e, s) {
      _logger.severe("`clusterAllImages` failed", e, s);
      return false;
    } finally {
      _clusteringIsHappening = false;
    }
  }

  Future<bool> _clusterFacesByGraph({
    required MlRunControl control,
    required bool? caughtUp,
    required bool regroupNow,
  }) async {
    final regroup = regroupNow
        ? RegroupPolicy.now
        : _canRegroupFaces
        ? RegroupPolicy.whenDue
        : RegroupPolicy.never;
    final mlDataDB = _dbForMode(
      isLocalGalleryMode ? MLMode.localGallery : MLMode.enteGallery,
    );
    try {
      if (regroup == RegroupPolicy.never &&
          await mlDataDB.getUnclusteredFaceCount() == 0) {
        return true;
      }
      if (!isLocalGalleryMode) {
        await PersonService.instance.sync();
      }
      return await GraphFaceClustering(mlDataDB).cluster(
        regroup: regroup,
        caughtUp: caughtUp,
        control: control,
        loadFileIDs: () async => (await _loadFileCreationTimes()).keys,
        loadRejectedFaces: () async => isLocalGalleryMode
            ? const {}
            : await PersonService.instance.getRejectedFaceIDsByPerson(),
      );
    } finally {
      if (isProcessBg) await MLDataDB.releaseVectorIndexes();
    }
  }

  Future<Map<int, int>> _loadFileCreationTimes() => isLocalGalleryMode
      ? _getLocalGalleryFileIdToCreationTime()
      : FilesDB.instance.getFileIDToCreationTime();

  Future<bool> _processImage(FileMLInstruction instruction) async {
    bool actuallyRanML = false;

    final mlDataDB = _dbForMode(instruction.mode);
    String? pathToDeleteAfterMLProcessing;
    MLResult? result;
    // True once result or skip-marker rows are stored, meaning the file
    // won't be retried and its cached download/export can be dropped.
    bool indexedOrSkipped = false;
    try {
      final String filePath = await getImagePathForML(instruction.file);
      if (_shouldDeleteAfterMLProcessing(instruction.file)) {
        pathToDeleteAfterMLProcessing = filePath;
      }

      result = await MLIndexingRuntime.instance.analyzeImage(
        instruction,
        filePath,
      );
      if (result == null) {
        if (!(_activeRunControl?.stopRequested ?? false) &&
            !MLIndexingRuntime.instance.shouldPauseIndexingAndClustering) {
          _logger.severe(
            "Failed to analyze image with fileID: ${instruction.fileKey}",
          );
        }
        return actuallyRanML;
      }
      actuallyRanML = result.ranML;
      if (!actuallyRanML) return actuallyRanML;
      if (result.facesRan || result.clipRan) {
        if (instruction.isLocalGallery) {
          await mlDataDB.storeAnalysis(result.analysis);
        } else {
          await mlDataDB.commitAnalysis(
            result.analysis,
            fileKey: getFileKey(instruction.file),
            remoteJson: instruction.existingRemoteMLJson,
            client: client,
            flags: result.remoteFlags,
          );
        }
      }

      _logger.info("ML result for fileID ${result.fileId} stored remote+local");
      indexedOrSkipped = true;
      return actuallyRanML;
    } catch (e, s) {
      final String format = instruction.file.displayName.split('.').last;
      final int? size = instruction.file.fileSize;
      final fileType = instruction.file.fileType;
      if (e is CouldNotRetrieveAnyFileData &&
          await _removeMissingLocalFileReference(instruction)) {
        return false;
      }
      if (e is RustCorruptModelException) {
        stopActiveRun(MlStopReason.corruptModel);
        _logger.severe(
          "Stopping ML indexing for fileID ${instruction.fileKey} "
          "(format $format, type $fileType, size $size) because Rust ML "
          "reported a corrupt model at ${e.modelPath}",
        );
        rethrow;
      }
      final bool acceptedIssue = isExpectedMlSkipError(e);
      if (acceptedIssue) {
        _logger.warning(
          "Skipping ML indexing for fileID ${instruction.fileKey} (format $format, type $fileType, size $size): ${formatExpectedMlSkipReasonForLogs(e)}",
        );
        final storedMarkers = <String>[];
        if (instruction.shouldRunFaces) {
          await mlDataDB.bulkInsertFaces([
            Face.empty(instruction.fileKey, error: true),
          ]);
          storedMarkers.add("faces");
        }
        if (instruction.shouldRunClip) {
          await mlDataDB.putClip([ClipEmbedding.empty(instruction.fileKey)]);
          storedMarkers.add("clip");
        }
        _logger.info(
          "Stored empty ML result markers for fileID ${instruction.fileKey}: ${storedMarkers.join(', ')}",
        );
        if (e is RepeatedFileDecryptionError) {
          await mlDecryptionRecordStore.add(instruction.fileKey);
        }
        indexedOrSkipped = true;
        return true;
      }
      _logger.severe(
        "Failed to index file for fileID ${instruction.fileKey} (format $format, type $fileType, size $size).",
        e,
        s,
      );
      return false;
    } finally {
      result?.analysis.dispose();
      if (indexedOrSkipped) {
        if (pathToDeleteAfterMLProcessing != null) {
          try {
            final deleted = await deleteFileSystemEntityIfPresent(
              File(pathToDeleteAfterMLProcessing),
            );
            if (!deleted) {
              _logger.info(
                "Origin file exported for ML was already removed: $pathToDeleteAfterMLProcessing",
              );
            }
          } catch (e, s) {
            _logger.warning(
              "Failed to delete origin file exported for ML at $pathToDeleteAfterMLProcessing",
              e,
              s,
            );
          }
        }
        await _evictRemoteCacheAfterMLProcessing(instruction.file);
      }
    }
  }

  Future<bool> _removeMissingLocalFileReference(
    FileMLInstruction instruction,
  ) async {
    final file = instruction.file;
    final localID = file.localID;
    if (!Platform.isAndroid ||
        !instruction.isLocalGallery ||
        !isLocalGalleryMode ||
        localID == null ||
        localID.isEmpty ||
        file.isSharedMediaToAppSandbox) {
      return false;
    }
    try {
      if (await LocalMediaClient.instance.assetExists(localID) != false) {
        _logger.info("Retaining localID $localID: absence is not confirmed");
        return false;
      }
      if (!isLocalGalleryMode ||
          file.localID != localID ||
          (file.uploadedFileID != null && file.uploadedFileID != -1)) {
        return false;
      }
      await FilesDB.instance.deleteLocalFile(file);
      SearchService.instance.invalidateFileCaches();
      Bus.instance.fire(
        LocalPhotosUpdatedEvent(
          [file],
          type: EventType.deletedFromDevice,
          source: "mlMissingLocalFile",
        ),
      );
      _logger.info("Removed missing Android local file reference $localID");
      return true;
    } catch (e, s) {
      _logger.warning("Could not clean up missing localID $localID", e, s);
      return false;
    }
  }

  bool _shouldDeleteAfterMLProcessing(EnteFile file) {
    return Platform.isIOS &&
        file.fileType != FileType.video &&
        !file.isRemoteOnlyFile;
  }

  bool _shouldEvictRemoteCacheAfterMLProcessing(EnteFile file) {
    return file.isRemoteOnlyFile && file.fileType != FileType.video;
  }

  Future<void> _evictRemoteCacheAfterMLProcessing(EnteFile file) async {
    if (!_shouldEvictRemoteCacheAfterMLProcessing(file)) {
      return;
    }
    try {
      await removeFromDownloadCache(file);
    } catch (e, s) {
      _logger.warning(
        "Failed to evict remote file cached for ML for fileID ${file.uploadedFileID}",
        e,
        s,
      );
    }
  }

  bool _canRunMLFunction({required String function}) {
    if (kDebugMode && Platform.isIOS) {
      return true;
    }
    if (_mlControllerStatus == false) {
      _logger.info(
        "Cannot run $function because MLController does not allow it",
      );
      _logStatus();
      return false;
    }
    if (debugIndexingDisabled) {
      _logger.info(
        "Cannot run $function because debugIndexingDisabled is true",
      );
      _logStatus();
      return false;
    }
    return true;
  }

  Future<Map<int, int>> _getLocalGalleryFileIdToCreationTime() async {
    final files = await SearchService.instance.getAllFilesForSearch();
    final localIdToCreation = <String, int>{};
    for (final file in files) {
      final localId = file.localID;
      final creationTime = file.creationTime;
      if (localId != null && localId.isNotEmpty && creationTime != null) {
        localIdToCreation[localId] = creationTime;
      }
    }
    if (localIdToCreation.isEmpty) return {};
    final localIdToIntId = await OfflineFilesDB.instance
        .getLocalIntIdsForLocalIds(localIdToCreation.keys);
    final map = <int, int>{};
    localIdToIntId.forEach((localId, localIntId) {
      final creationTime = localIdToCreation[localId];
      if (creationTime != null) {
        map[localIntId] = creationTime;
      }
    });
    return map;
  }

  void _logStatus() {
    final String status =
        '''
    isInternalUser: ${flagService.internalUser}
    Local indexing: ${localSettings.isMLLocalIndexingEnabled}
    canRunMLController: $_mlControllerStatus
    activeOperation: ${MlProcessLock.instance.activeOperation?.name}
    stopRequested: ${_activeRunControl?.stopRequested} (reason: ${_activeRunControl?.stopReason?.name})
    debugIndexingDisabled: $debugIndexingDisabled
    ''';
    _logger.info(status);
  }
}
