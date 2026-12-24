import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/events/notification_event.dart";
import "package:photos/events/tab_changed_event.dart";
import "package:photos/models/home_tab.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/ml_indexing_runtime.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/machine_learning/ml_service.dart";
import "package:photos/services/wake_lock_service.dart";
import "package:photos/ui/settings/ml/ml_consent_sheet.dart";
import "package:photos/ui/settings/ml/ml_user_dev_screen.dart";
import "package:photos/utils/email_util.dart";
import "package:photos/utils/ml_util.dart";
import "package:photos/utils/network_util.dart";

class MachineLearningSettingsPage extends StatefulWidget {
  const MachineLearningSettingsPage({super.key});

  @override
  State<MachineLearningSettingsPage> createState() =>
      _MachineLearningSettingsPageState();
}

class _MachineLearningSettingsPageState
    extends State<MachineLearningSettingsPage> {
  static final _logger = Logger("MachineLearningSettingsPage");
  Timer? _timer;
  int _titleTapCount = 0;
  Timer? _advancedOptionsTimer;
  bool _hasAcknowledgedMLConsent = false;
  bool _isEnabling = false;
  bool _mlDecryptionRecordsReady = false;
  bool _isCheckingModelsOnDisk = true;

  @override
  void initState() {
    super.initState();
    unawaited(_pruneMlDecryptionRecords());
    unawaited(_checkModelsOnDisk());
    wakeLockService.updateWakeLock(
      enable: true,
      wakeLockFor: WakeLockFor.machineLearningSettingsScreen,
    );
    computeController.forceOverrideML(turnOn: true);
    _advancedOptionsTimer = Timer.periodic(const Duration(seconds: 7), (timer) {
      _titleTapCount = 0;
    });
  }

  Future<void> _pruneMlDecryptionRecords() async {
    final recordedFileIDs = mlDecryptionRecordStore.fileIDs;
    try {
      final staleFileIDs = <int>{};
      if (recordedFileIDs.isNotEmpty) {
        await MLDataDB.instance.pruneResolvedFaceErrorResults(recordedFileIDs);
        final existingFiles = await FilesDB.instance.getFileIDToFileFromIDs(
          recordedFileIDs,
        );
        final errorResultFileIDs = await MLDataDB.instance
            .getFileIDsWithErrorResults(recordedFileIDs);
        staleFileIDs.addAll(
          recordedFileIDs.where(
            (fileID) =>
                !existingFiles.containsKey(fileID) ||
                !errorResultFileIDs.contains(fileID),
          ),
        );
      }
      await mlDecryptionRecordStore.removeAll(staleFileIDs);
    } catch (error, stackTrace) {
      _logger.warning(
        "Failed to prune ML decryption records",
        error,
        stackTrace,
      );
    } finally {
      mlDecryptionRecordStore.logFileIDs();
      if (mounted) {
        setState(() => _mlDecryptionRecordsReady = true);
      }
    }
  }

  Future<void> _checkModelsOnDisk() async {
    try {
      await MLModelDownloadService.instance.syncDownloadStateFromDisk();
    } catch (error, stackTrace) {
      _logger.warning("Failed to check ML models on disk", error, stackTrace);
    }
    if (!mounted) {
      return;
    }
    if (!MLModelDownloadService.instance.areModelsDownloaded(
      onlyIndexingModels: false,
    )) {
      unawaited(_fetchMissingModels());
      _timer = Timer.periodic(const Duration(seconds: 10), (timer) {
        if (mounted) {
          unawaited(_fetchMissingModels());
          setState(() {});
        }
      });
    }
    _isCheckingModelsOnDisk = false;
    if (!_showsStatus) {
      setState(() {});
    }
  }

  Future<void> _fetchMissingModels() async {
    if (!hasGrantedMLConsent || !localSettings.isMLLocalIndexingEnabled) {
      return;
    }
    try {
      final canDownload = isLocalGalleryMode || await canUseHighBandwidth();
      if (canDownload && mounted) {
        MLModelDownloadService.instance.triggerModelsDownload(
          onlyIndexingModels: false,
        );
      }
    } catch (error, stackTrace) {
      _logger.warning(
        "Failed to check connectivity for ML model download",
        error,
        stackTrace,
      );
    }
  }

  bool get _showsStatus =>
      _isCheckingModelsOnDisk ||
      MLModelDownloadService.instance.areModelsDownloaded(
        onlyIndexingModels: true,
      ) ||
      !localSettings.isMLLocalIndexingEnabled;

  @override
  void dispose() {
    super.dispose();
    wakeLockService.updateWakeLock(
      enable: false,
      wakeLockFor: WakeLockFor.machineLearningSettingsScreen,
    );
    computeController.forceOverrideML(turnOn: false);
    _timer?.cancel();
    _advancedOptionsTimer?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final hasEnabled = hasGrantedMLConsent;

    if (!hasEnabled || _isEnabling) {
      return _buildDisabledMLScreen(context);
    }

    return _buildEnabledMLScreen(context);
  }

  Widget _buildEnabledMLScreen(BuildContext context) {
    final colors = context.componentColors;

    return SettingsPageScaffold(
      title: context.strings.machineLearning,
      onTitleTap: _handleEnabledTitleTap,
      children: [
        Text(
          context.strings.mlIndexingDescription,
          textAlign: TextAlign.left,
          style: TextStyles.mini.copyWith(color: colors.textLight),
        ),
        const SizedBox(height: 20),
        _getMlSettings(context),
        const SizedBox(height: 16),
      ],
    );
  }

  Widget _buildDisabledMLScreen(BuildContext context) {
    return PopScope(
      canPop: !_isEnabling,
      child: SettingsPageScaffold(
        title: context.strings.machineLearning,
        bottomNavigationBar: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ButtonComponent(
                  label: context.strings.mlConsent,
                  isDisabled: !_hasAcknowledgedMLConsent,
                  onTap: _enableAndOpenSearch,
                ),
                const SizedBox(height: Spacing.md),
                MLConsentCancelLink(
                  onTap: _isEnabling ? null : _declineAndClose,
                ),
              ],
            ),
          ),
        ),
        children: [
          const MLConsentDescription(),
          const SizedBox(height: 20),
          Center(
            child: Image.asset(
              "assets/ducky_ml.png",
              height: 150,
              fit: BoxFit.contain,
            ),
          ),
          const SizedBox(height: 20),
          MLConsentAcknowledgement(
            selected: _hasAcknowledgedMLConsent,
            onChanged: () {
              if (_isEnabling) return;
              setState(() {
                _hasAcknowledgedMLConsent = !_hasAcknowledgedMLConsent;
              });
            },
          ),
        ],
      ),
    );
  }

  void _handleEnabledTitleTap() {
    var shouldOpenDeveloperOptions = false;
    setState(() {
      _titleTapCount++;
      if (_titleTapCount >= 7) {
        _titleTapCount = 0;
        shouldOpenDeveloperOptions = true;
      }
    });

    if (!shouldOpenDeveloperOptions) {
      return;
    }
    Navigator.of(context)
        .push(
          MaterialPageRoute(
            builder: (BuildContext context) {
              return const MLUserDeveloperOptions(mlIsEnabled: true);
            },
          ),
        )
        .ignore();
  }

  Future<void> _enableAndOpenSearch() async {
    setState(() => _isEnabling = true);
    try {
      await enableMLConsent();
    } catch (_) {
      if (mounted) {
        setState(() => _isEnabling = false);
      }
      rethrow;
    }
    if (!mounted) return;
    Navigator.of(
      context,
    ).popUntil((route) => route.isFirst && !route.willHandlePopInternally);
    Bus.instance.fire(
      TabChangedEvent(searchTabIndex, TabChangedEventSource.mlConsent),
    );
  }

  void _declineAndClose() {
    unawaited(markMLConsentPromptSeen());
    Navigator.of(context).pop();
  }

  Future<void> _disableMl() async {
    final wasMlEnabled = localSettings.isMLLocalIndexingEnabled;
    await setMLConsent(false);
    // Queue a memories cache refresh so People/Clip memories disappear on the
    // next scheduled recompute. We intentionally only queue here — the actual
    // recompute will be picked up by the next updateCache invocation.
    memoriesCacheService.queueUpdateCache();
    Bus.instance.fire(NotificationEvent());
    MLService.instance.stopActiveRun(MlStopReason.manual);
    unawaited(MLIndexingRuntime.instance.releaseRustRuntime());
    if (wasMlEnabled) {
      await memoriesCacheService.purgeMlOnlyMemoriesFromCache();
    }
    if (mounted) {
      setState(() {});
    }
  }

  Widget _getMlSettings(BuildContext context) {
    final hasEnabled = hasGrantedMLConsent;
    if (!hasEnabled) {
      return const SizedBox.shrink();
    }
    return Column(
      children: [
        MenuComponent(
          title: context.strings.enabled,
          leading: const HugeIcon(
            icon: HugeIcons.strokeRoundedToggleOn,
            size: IconSizes.small,
          ),
          trailing: ToggleSwitchComponent.async(
            value: () => hasEnabled,
            onChanged: _disableMl,
          ),
        ),
        const SizedBox(height: 8),
        MenuComponent(
          title: context.strings.localIndexing,
          leading: const HugeIcon(
            icon: HugeIcons.strokeRoundedCpu,
            size: IconSizes.small,
          ),
          trailing: ToggleSwitchComponent.async(
            value: () => localSettings.isMLLocalIndexingEnabled,
            onChanged: () async {
              final oldMlEnabled =
                  hasGrantedMLConsent && localSettings.isMLLocalIndexingEnabled;
              final localIndexing = await localSettings.toggleLocalMLIndexing();
              final newMlEnabled = hasGrantedMLConsent && localIndexing;
              memoriesCacheService.queueUpdateCache();
              Bus.instance.fire(NotificationEvent());
              if (localIndexing) {
                unawaited(MLService.instance.runAllML(force: true));
              } else {
                MLService.instance.stopActiveRun(MlStopReason.manual);
                unawaited(MLIndexingRuntime.instance.releaseRustRuntime());
                if (oldMlEnabled && !newMlEnabled) {
                  await memoriesCacheService.purgeMlOnlyMemoriesFromCache();
                }
              }

              if (mounted) {
                setState(() {});
              }
            },
          ),
        ),
        const SizedBox(height: 12),
        _showsStatus
            ? MLStatusWidget(showDecryptionWarning: _mlDecryptionRecordsReady)
            : const ModelLoadingState(),
      ],
    );
  }
}

class ModelLoadingState extends StatefulWidget {
  const ModelLoadingState({super.key});

  @override
  State<ModelLoadingState> createState() => _ModelLoadingStateState();
}

class _ModelLoadingStateState extends State<ModelLoadingState> {
  StreamSubscription<(String, int, int)>? _progressStream;
  final Map<String, (int, int)> _progressMap = {};
  Timer? _timer;

  @override
  void initState() {
    _progressStream = MLModelDownloadService.instance.progressStream.listen((
      event,
    ) {
      final String model = event.$1;
      String title = "";
      if (model == "clip-image") {
        title = "Image Model";
      } else if (model == "clip-text") {
        title = "Text Model";
      } else if (model == "face-detection") {
        title = "Face Detection Model";
      } else if (model == "face-embedding") {
        title = "Face Embedding Model";
      }
      if (title.isNotEmpty && event.$3 > 0) {
        _progressMap[title] = (event.$2, event.$3);
        setState(() {});
      }
    });
    _timer = Timer.periodic(const Duration(seconds: 10), (timer) {
      setState(() {});
    });
    super.initState();
  }

  @override
  void dispose() {
    super.dispose();
    _progressStream?.cancel();
    _timer?.cancel();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: Spacing.sm, top: 6, bottom: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.strings.status.toUpperCase(),
              style: TextStyles.mini.copyWith(color: colors.textLight),
            ),
          ),
        ),
        const SizedBox(height: 8),
        FutureBuilder(
          future: canUseHighBandwidth().then((v) => isLocalGalleryMode || v),
          builder: (context, snapshot) {
            String title = "";
            List<List<dynamic>> leadingIcon = HugeIcons.strokeRoundedLoading03;
            if (snapshot.hasData) {
              if (snapshot.data!) {
                MLModelDownloadService.instance.triggerModelsDownload(
                  onlyIndexingModels: false,
                );
                title = context.strings.checkingModels;
                leadingIcon = HugeIcons.strokeRoundedCloudDownload;
              } else {
                title = context.strings.waitingForWifi;
                leadingIcon = HugeIcons.strokeRoundedWifi02;
              }
            }
            return MenuComponent(
              title: title,
              leading: HugeIcon(icon: leadingIcon, size: IconSizes.small),
              trailing: EnteLoadingWidget(size: 12, color: colors.fillDark),
            );
          },
        ),
        ..._progressMap.entries.map((entry) {
          return Padding(
            padding: const EdgeInsets.only(top: 8),
            child: MenuComponent(
              key: ValueKey(entry.value),
              title: entry.key,
              leading: const HugeIcon(
                icon: HugeIcons.strokeRoundedCloudDownload,
                size: IconSizes.small,
              ),
              trailing: Text(
                '${(entry.value.$1 * 100) ~/ entry.value.$2}%',
                style: TextStyles.mini.copyWith(color: colors.textLight),
              ),
            ),
          );
        }),
      ],
    );
  }
}

class MLStatusWidget extends StatefulWidget {
  final bool showDecryptionWarning;

  const MLStatusWidget({required this.showDecryptionWarning, super.key});

  @override
  State<MLStatusWidget> createState() => MLStatusWidgetState();
}

class MLStatusWidgetState extends State<MLStatusWidget> {
  Timer? _timer;
  bool _isDeviceHealthy = computeController.isDeviceHealthy;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 10), (timer) {
      MLService.instance.triggerML();
      _isDeviceHealthy = computeController.isDeviceHealthy;
      setState(() {});
    });
  }

  Future<IndexStatus> _getIndexStatus() async {
    final status = await getIndexStatus();
    return status;
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final decryptionIssueCount = widget.showDecryptionWarning
        ? mlDecryptionRecordStore.count
        : 0;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.only(left: Spacing.sm, top: 6, bottom: 6),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              context.strings.status.toUpperCase(),
              style: TextStyles.mini.copyWith(color: colors.textLight),
            ),
          ),
        ),
        const SizedBox(height: 8),
        FutureBuilder(
          future: _getIndexStatus(),
          builder: (context, snapshot) {
            if (snapshot.hasData) {
              final int indexedFiles = snapshot.data!.indexedItems;
              final int pendingFiles = snapshot.data!.pendingItems;
              final int total = indexedFiles + pendingFiles;
              final bool hasWifi = snapshot.data!.hasWifiEnabled!;

              if (!_isDeviceHealthy && pendingFiles > 0) {
                return Text(
                  context.strings.indexingPausedStatusDescription,
                  style: TextStyles.mini.copyWith(color: colors.textLight),
                );
              }

              return Column(
                children: [
                  MenuComponent(
                    key: ValueKey("pending_items_$pendingFiles"),
                    title: context.strings.processed,
                    leading: const HugeIcon(
                      icon: HugeIcons.strokeRoundedClock01,
                      size: IconSizes.small,
                    ),
                    trailing: Text(
                      total < 1
                          ? 'NA'
                          : pendingFiles == 0
                          ? '100%'
                          : '${(indexedFiles * 100.0 / total * 1.0).toStringAsFixed(2)}%',
                      style: TextStyles.mini.copyWith(color: colors.textLight),
                    ),
                  ),
                  if (MLService.instance.showClusteringIsHappening)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: MenuComponent(
                        title: context.strings.clusteringProgress,
                        leading: const HugeIcon(
                          icon: HugeIcons.strokeRoundedSparkles,
                          size: IconSizes.small,
                        ),
                        trailing: Text(
                          context.strings.currentlyRunning,
                          style: TextStyles.mini.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                      ),
                    )
                  else if (!hasWifi && pendingFiles > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: MenuComponent(
                        title: context.strings.waitingForWifi,
                        leading: const HugeIcon(
                          icon: HugeIcons.strokeRoundedWifi02,
                          size: IconSizes.small,
                        ),
                      ),
                    ),
                ],
              );
            }
            return const EnteLoadingWidget();
          },
        ),
        if (decryptionIssueCount > 0) ...[
          const SizedBox(height: 8),
          _MLProcessingIssuesBlurb(itemCount: decryptionIssueCount),
        ],
      ],
    );
  }
}

class _MLProcessingIssuesBlurb extends StatelessWidget {
  final int itemCount;

  const _MLProcessingIssuesBlurb({required this.itemCount});

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.fillLight,
        borderRadius: BorderRadius.circular(Radii.button),
      ),
      child: Padding(
        padding: const EdgeInsets.only(
          left: Spacing.lg,
          top: Spacing.lg,
          right: Spacing.lg,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: colors.cautionLight,
                shape: BoxShape.circle,
              ),
              child: SizedBox.square(
                dimension: 32,
                child: Center(
                  child: HugeIcon(
                    icon: HugeIcons.strokeRoundedAlert02,
                    size: IconSizes.small,
                    color: colors.caution,
                  ),
                ),
              ),
            ),
            const SizedBox(width: Spacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    context.strings.mlCouldNotProcessItems(count: itemCount),
                    style: TextStyles.bodyBold.copyWith(color: colors.textBase),
                  ),
                  const SizedBox(height: Spacing.sm),
                  Text(
                    context.strings.mlProcessingIssueReachOut,
                    style: TextStyles.mini.copyWith(color: colors.textLight),
                  ),
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {
                      mlDecryptionRecordStore.logFileIDs();
                      sendLogs(
                        context,
                        context.strings.contactUs,
                        "support@ente.com",
                        postShare: () {},
                        subject: "Machine learning processing issue",
                        body: context.strings.mlItemsCouldNotBeProcessed(
                          count: itemCount,
                        ),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.only(
                        top: Spacing.sm,
                        bottom: Spacing.lg,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            context.strings.contactUs,
                            style: TextStyles.bodyBold.copyWith(
                              color: colors.primary,
                            ),
                          ),
                          const SizedBox(width: Spacing.xs),
                          HugeIcon(
                            icon: HugeIcons.strokeRoundedArrowRight01,
                            color: colors.primary,
                            size: 16,
                            strokeWidth: 1.6,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
