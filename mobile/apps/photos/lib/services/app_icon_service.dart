import "dart:async";
import "dart:io";

import "package:flutter/widgets.dart";
import "package:launcher_icon_switcher/launcher_icon_switcher.dart";
import "package:logging/logging.dart";
import "package:photos/models/app_icon.dart";
import "package:photos/service_locator.dart";
import "package:synchronized/synchronized.dart";

class AppIconService {
  static final instance = AppIconService._();

  final _switcher = LauncherIconSwitcher();
  final _logger = Logger("AppIconService");
  final _lock = Lock();
  AppLifecycleListener? _lifecycleListener;

  AppIconService._();

  void start(List<String> icons, String defaultIconId) {
    if ((!Platform.isAndroid && !Platform.isIOS) ||
        _lifecycleListener != null) {
      return;
    }

    void refresh() => unawaited(_refreshSeasonalIcon(icons, defaultIconId));
    _lifecycleListener = AppLifecycleListener(onResume: refresh);
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      refresh();
    }
  }

  Future<T> withIconLock<T>(Future<T> Function() action) =>
      _lock.synchronized(action);

  Future<void> _refreshSeasonalIcon(
    List<String> icons,
    String defaultIconId,
  ) async {
    try {
      await withIconLock(() async {
        await _switcher.initialize(icons, defaultIconId);
        final current = await _switcher.getCurrentIcon();
        final desired = launcherIconForDate(
          current,
          DateTime.now(),
          defaultIconId: defaultIconId,
          christmasOptOut: localSettings.christmasAppIconOptOut,
        );
        if (desired != current) {
          await _switcher.setIcon(desired, shouldKeepAlive: false);
        }
      });
    } catch (error, stackTrace) {
      _logger.warning("Could not update seasonal app icon", error, stackTrace);
    }
  }
}
