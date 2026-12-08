import "dart:io";

import "package:launcher_icon_switcher/launcher_icon_switcher.dart";
import "package:logging/logging.dart";
import "package:photos/models/app_icon.dart";
import "package:photos/service_locator.dart";

class AppIconService {
  static final instance = AppIconService._();

  final _switcher = LauncherIconSwitcher();
  final _logger = Logger("AppIconService");

  bool _initialized = false;
  Future<void> _pending = Future.value();

  AppIconService._();

  Future<String> currentSelection() => _run(_switcher.getCurrentIcon);

  Future<String> select(AppIcon icon) => _run(() async {
    final current = await _switcher.getCurrentIcon();
    final inSeason = isChristmasAppIconPeriod(DateTime.now());
    if (icon == AppIcon.iconChristmas && !inSeason) return current;

    if (inSeason &&
        (icon == AppIcon.iconGreen || icon == AppIcon.iconChristmas)) {
      // Android may restart the activity when a user switches icons.
      await localSettings.setChristmasAppIconOptOut(icon == AppIcon.iconGreen);
    }
    if (icon.id != current) await _switcher.setIcon(icon.id);
    return icon.id;
  });

  Future<void> refreshSeasonalIcon() async {
    if (!Platform.isAndroid && !Platform.isIOS) return;
    try {
      await _run(() async {
        final current = await _switcher.getCurrentIcon();
        final desired = launcherIconForDate(
          current,
          DateTime.now(),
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

  // A foreground refresh must not overwrite an icon selected in Settings.
  Future<T> _run<T>(Future<T> Function() action) {
    final next = _pending.then((_) async {
      if (!_initialized) {
        await _switcher.initialize(
          AppIcon.values.map((icon) => icon.id).toList(),
          AppIcon.iconGreen.id,
        );
        _initialized = true;
      }
      return action();
    });
    _pending = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }
}
