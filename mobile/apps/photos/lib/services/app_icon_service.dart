import "dart:io";

import "package:launcher_icon_switcher/launcher_icon_switcher.dart";
import "package:logging/logging.dart";
import "package:photos/models/app_icon.dart";

class AppIconService {
  static final instance = AppIconService._();

  final _switcher = LauncherIconSwitcher();
  final _logger = Logger("AppIconService");

  bool _initialized = false;
  Future<void> _pending = Future.value();

  AppIconService._();

  Future<String> currentSelection() => _run(() async {
    final icon = await _switcher.getCurrentIcon();
    return icon == christmasAppIconId ? AppIcon.iconGreen.id : icon;
  });

  Future<void> select(String icon) =>
      _run(() => _switcher.setIcon(launcherIconForDate(icon, DateTime.now())));

  Future<void> refreshSeasonalIcon() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await _run(() async {
        final current = await _switcher.getCurrentIcon();
        final desired = launcherIconForDate(current, DateTime.now());
        if (desired != current) {
          await _switcher.setIcon(desired, shouldKeepAlive: false);
        }
      });
    } catch (error, stackTrace) {
      _logger.warning("Could not update seasonal app icon", error, stackTrace);
    }
  }

  // A foreground refresh must not overwrite an icon selected in Settings.
  Future<T> _run<T>(Future<T> Function() action) {
    final next = _pending.then((_) async {
      if (!_initialized) {
        await _switcher.initialize([
          christmasAppIconId,
          ...AppIcon.values.map((icon) => icon.id),
        ], AppIcon.iconGreen.id);
        _initialized = true;
      }
      return action();
    });
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}
