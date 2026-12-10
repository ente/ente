import "package:flutter/foundation.dart";
import "package:launcher_icon_switcher/launcher_icon_switcher.dart";
import "package:logging/logging.dart";
import "package:photos/service_locator.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/settings/app_icon_selection_screen.dart";

class ChristmasAppIconService {
  static final instance = ChristmasAppIconService._();

  Future<void>? _update;

  ChristmasAppIconService._();

  Future<void> update() => _update ??= applyChristmasAppIcon(
    DateTime.now(),
    internalUser: flagService.internalUser,
    settings: localSettings,
  ).whenComplete(() => _update = null);

  bool get isChristmasWindow =>
      christmasIconWindow(
        DateTime.now(),
        internalUser: flagService.internalUser,
      ) !=
      null;

  Future<void> rememberIconBeforeChristmas(String icon) =>
      localSettings.setIconBeforeChristmas(icon);
}

@visibleForTesting
Future<void> applyChristmasAppIcon(
  DateTime now, {
  required bool internalUser,
  required LocalSettings settings,
}) async {
  final christmas = AppIcon.iconChristmas.id;
  final window = christmasIconWindow(now, internalUser: internalUser);
  try {
    final switcher = LauncherIconSwitcher();
    await switcher.initialize(
      AppIcon.values.map((icon) => icon.id).toList(),
      AppIcon.iconGreen.id,
    );
    final current = await switcher.getCurrentIcon();
    if (window == null) {
      if (current == christmas) {
        await switcher.setIcon(
          settings.iconBeforeChristmas ?? AppIcon.iconGreen.id,
          shouldKeepAlive: false,
        );
      }
    } else if (settings.christmasIconWindow != window) {
      if (current != christmas) {
        await settings.setIconBeforeChristmas(current);
        await switcher.setIcon(christmas, shouldKeepAlive: false);
      }
      await settings.setChristmasIconWindow(window);
    }
  } catch (error, stackTrace) {
    Logger(
      "ChristmasAppIconService",
    ).warning("Could not update the Christmas app icon", error, stackTrace);
  }
}

@visibleForTesting
String? christmasIconWindow(DateTime now, {required bool internalUser}) {
  if (!internalUser || now.year != 2026 || now.month != 12) {
    return null;
  }
  return switch (now.day) {
    9 || 10 || 11 => "preview",
    24 || 25 || 26 => "holiday",
    _ => null,
  };
}
