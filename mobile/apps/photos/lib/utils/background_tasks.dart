import "dart:async";
import "dart:convert";
import "dart:io";

import "package:ente_background_manager/ente_background_manager.dart";
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/foundation.dart";
import "package:flutter/widgets.dart" show AppLifecycleState, WidgetsBinding;
import "package:logging/logging.dart";
import "package:permission_handler/permission_handler.dart";
import "package:photos/db/upload_locks_db.dart";
import "package:photos/main.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/notification_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/utils/bg_task_utils.dart";
import "package:shared_preferences/shared_preferences.dart";
import "package:worker_pool/worker_pool.dart";
import "package:workmanager/workmanager.dart" as legacy;

@pragma("vm:entry-point")
void nativeBackgroundDispatcher() {
  unawaited(BackgroundManager.executeTask(BackgroundTasks.execute));
}

class BackgroundTasks {
  static final _logger = Logger("BackgroundTasks");
  static const refresh = "io.ente.photos.nativeBackgroundRefresh";
  static const processing = "io.ente.photos.nativeBackgroundProcessing";
  static final _cooperativeStopReasons = {
    for (final reason in BackgroundStopReason.values)
      if (reason != BackgroundStopReason.system) reason.name,
  };
  static Future<void> _configuration = Future.value();
  static bool? _configuredNative;

  static Future<void> configure() {
    final next = _configuration.then((_) => _configure());
    _configuration = next.catchError((Object error, StackTrace stack) {
      _logger.warning("Background configuration failed", error, stack);
    });
    return next;
  }

  static Future<void> _configure() async {
    final useNative = await nativeEnabled(
      await SharedPreferences.getInstance(),
    );
    var shouldRetireLegacySchedules = false;
    try {
      if (!useNative) {
        if (_configuredNative != false) {
          try {
            await _configureNative(enabled: false);
          } catch (error, stack) {
            _logger.warning(
              "Failed to disable native scheduling",
              error,
              stack,
            );
          }
          await BgTaskUtils.configureWorkmanager();
          _configuredNative = false;
        } else if (Platform.isIOS) {
          await BgTaskUtils.ensureIOSProcessingTaskScheduled();
        }
      } else {
        if (Platform.isIOS) await retireLegacySchedules();
        await _configureNative(enabled: true);
        _configuredNative = true;
        shouldRetireLegacySchedules = Platform.isAndroid;
      }
    } finally {
      if (!isProcessBg &&
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        await BackgroundManager.stopActiveRun();
        final acquired = await ProcessLockClient.instance.tryAcquire(
          name: "background_process",
          origin: "fg",
          operation: "backgroundRecovery",
        );
        if (acquired) {
          try {
            await UploadLocksDB.instance.releaseLocksAcquiredByOwnerBefore(
              ProcessType.background.toString(),
              DateTime.now().microsecondsSinceEpoch,
            );
            if (shouldRetireLegacySchedules) await retireLegacySchedules();
          } finally {
            await ProcessLockClient.instance.release(
              name: "background_process",
            );
          }
        }
      }
    }
  }

  static Future<void> _configureNative({required bool enabled}) async {
    final allowRefresh =
        enabled &&
        (!Platform.isIOS || await Permission.backgroundRefresh.isGranted);
    await BackgroundManager.configure(
      dispatcher: nativeBackgroundDispatcher,
      tasks: enabled
          ? [
              if (allowRefresh)
                BackgroundTaskConfig(
                  identifier: refresh,
                  kind: BackgroundTaskKind.refresh,
                  frequency: const Duration(minutes: 15),
                  initialDelay: kDebugMode
                      ? Duration.zero
                      : const Duration(minutes: 10),
                  requiresNetwork: Platform.isAndroid,
                  runBudget: Platform.isIOS
                      ? BgTaskUtils.taskTimeoutFor(
                          BgTaskUtils.iOSBackgroundAppRefreshTask,
                        )
                      : BgTaskUtils.mlSelfStopFor(
                          BgTaskUtils.androidPeriodicTask,
                        ),
                ),
              BackgroundTaskConfig(
                identifier: processing,
                kind: BackgroundTaskKind.processing,
                frequency: const Duration(hours: 1),
                initialDelay: Platform.isIOS && !kDebugMode
                    ? const Duration(minutes: 30)
                    : Duration.zero,
                flexInterval: Platform.isAndroid
                    ? const Duration(hours: 1)
                    : null,
                requiresNetwork: true,
                requiresCharging: Platform.isAndroid,
                runBudget: Platform.isIOS
                    ? null
                    : BgTaskUtils.mlSelfStopFor(
                        BgTaskUtils.androidBackgroundProcessingTask,
                      ),
              ),
            ]
          : [],
      enabled: enabled,
      onOutcome: (outcome) async {
        _logger.info(
          "${outcome.identifier}: ${outcome.outcome.name}"
          "${outcome.reason == null ? '' : ' (${outcome.reason})'}"
          "${outcome.error == null ? '' : ': ${outcome.error}'}",
        );
        if (_reportedByTask(outcome)) return;
        await _debugNotify(
          await SharedPreferences.getInstance(),
          switch (outcome.outcome) {
            BackgroundOutcome.skipped => "Skipped",
            BackgroundOutcome.stopped => "Stopped",
            BackgroundOutcome.failed => "Failed",
            BackgroundOutcome.forcedTeardown => "Forced teardown",
          },
          [outcome.identifier, ?outcome.reason, ?outcome.error],
        );
      },
    );
  }

  static bool _reportedByTask(BackgroundTaskOutcome outcome) {
    if (outcome.outcome == BackgroundOutcome.skipped ||
        outcome.outcome == BackgroundOutcome.forcedTeardown) {
      return false;
    }
    final reason = outcome.reason;
    return reason == null || _cooperativeStopReasons.contains(reason);
  }

  static Future<void> _debugNotify(
    SharedPreferences prefs,
    String title,
    List<String> details,
  ) async {
    try {
      if (prefs.getBool("ls.internal_user_disabled") == true ||
          !_isRemoteInternalUser(prefs) ||
          !LocalSettings(prefs).isBGDebugNotificationsEnabled) {
        return;
      }
      final sender = await NotificationService.instance.getSender();
      await sender?.showBackgroundDebugNotification(title, details.join("\n"));
    } catch (error, stack) {
      _logger.warning("Background debug notification failed", error, stack);
    }
  }

  static bool _isRemoteInternalUser(SharedPreferences prefs) {
    try {
      final flags = jsonDecode(prefs.getString("remote_flags") ?? "{}");
      return flags is Map && flags["internalUser"] == true;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> nativeEnabled(SharedPreferences prefs) async {
    await prefs.reload();
    if (prefs.getBool("ls.internal_user_disabled") == true) {
      return false;
    }
    return _isRemoteInternalUser(prefs);
  }

  static Future<void> retireLegacySchedules() async {
    BgTaskUtils.resetProcessingSchedule();
    final identifiers = Platform.isIOS
        ? [
            BgTaskUtils.iOSBackgroundAppRefreshTask,
            BgTaskUtils.iOSBackgroundProcessingTask,
          ]
        : [
            BgTaskUtils.androidPeriodicTask,
            BgTaskUtils.androidBackgroundProcessingTask,
          ];
    for (final identifier in identifiers) {
      await legacy.Workmanager().cancelByUniqueName(identifier);
    }
  }

  static Future<BackgroundTaskResult> execute(BackgroundTask task) async {
    var result = BackgroundTaskResult.stopped;
    await runWithLogs(
      () async {
        final prefs = await SharedPreferences.getInstance();
        try {
          _logger.info("${task.identifier}: task started");
          if (!await nativeEnabled(prefs)) {
            _logger.info(
              "${task.identifier}: skipped, native backend disabled",
            );
            result = BackgroundTaskResult.skipped;
            return;
          }
          await _debugNotify(prefs, "Started", [task.identifier]);
          task.throwIfStopping();
          final acquired = await ProcessLockClient.instance.tryAcquire(
            name: "background_process",
            origin: "bg",
            operation: task.identifier,
          );
          if (!acquired) {
            _logger.info(
              "${task.identifier}: skipped, background pipeline busy",
            );
            result = BackgroundTaskResult.skipped;
            return;
          }
          task.throwIfStopping();
          await retireLegacySchedules();
          final isIOSProcessing =
              Platform.isIOS && task.identifier == processing;
          final taskName = task.identifier == processing
              ? (Platform.isIOS
                    ? BgTaskUtils.iOSBackgroundProcessingTask
                    : BgTaskUtils.androidBackgroundProcessingTask)
              : (Platform.isIOS
                    ? BgTaskUtils.iOSBackgroundAppRefreshTask
                    : BgTaskUtils.androidPeriodicTask);
          final control = MlRunControl();
          unawaited(
            task.stopped.then((reason) {
              control.requestStop(
                reason == BackgroundStopReason.foreground
                    ? MlStopReason.foregroundActive
                    : MlStopReason.backgroundDeadline,
              );
            }),
          );
          var timedOut = false;
          try {
            final remainingBudget = isIOSProcessing
                ? null
                : BgTaskUtils.taskTimeoutFor(taskName) - task.elapsed;
            final work = runBackgroundTask(
              taskName,
              TimeLogger(),
              control: control,
              shouldStop: () => timedOut || task.isStopping,
              mlSelfStop: isIOSProcessing
                  ? null
                  : BgTaskUtils.mlSelfStopFor(taskName) - task.elapsed,
              mlLockWait: BgTaskUtils.mlLockWaitFor(taskName),
            );
            if (remainingBudget == null) {
              await work;
            } else {
              await work.timeout(
                remainingBudget.isNegative ? Duration.zero : remainingBudget,
                onTimeout: () {
                  timedOut = true;
                  throw TimeoutException("Background task timed out");
                },
              );
            }
            result = task.isStopping
                ? BackgroundTaskResult.stopped
                : BackgroundTaskResult.completed;
          } finally {
            await WorkerPool.shared.stop();
          }
        } on BackgroundTaskStopped {
          result = BackgroundTaskResult.stopped;
        } catch (error, stack) {
          _logger.warning("${task.identifier}: task failed", error, stack);
          result = BackgroundTaskResult.failed;
        }
        _logger.info("${task.identifier}: task ${result.name}");
        final title = switch (result) {
          BackgroundTaskResult.completed => "Success",
          BackgroundTaskResult.skipped => "Skipped",
          BackgroundTaskResult.stopped => "Stopped",
          BackgroundTaskResult.failed => "Failed",
        };
        await _debugNotify(prefs, "$title ${task.elapsed.inSeconds}s", [
          task.identifier,
          ?task.stopReason?.name,
        ]);
      },
      prefix: "[bg]",
      sentryInitTimeout: const Duration(seconds: 5),
    );
    return result;
  }
}
