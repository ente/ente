import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/services/christmas_app_icon_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel("launcher_icon_switcher");
  late String launcherIcon;
  late int iconChanges;
  late LocalSettings settings;

  Future<void> openApp(DateTime now, {bool internalUser = true}) =>
      applyChristmasAppIcon(
        now,
        internalUser: internalUser,
        settings: settings,
      );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    settings = LocalSettings(await SharedPreferences.getInstance());
    launcherIcon = "IconDark";
    iconChanges = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == "getCurrentIcon") {
            return launcherIcon;
          }
          if (call.method == "setIcon") {
            launcherIcon = call.arguments["icon"] as String;
            iconChanges++;
          }
          return null;
        });
  });

  test("windows are Dec 11-12 and Dec 24-26 for internal users only", () {
    for (final (day, window) in [
      (10, null),
      (11, "preview"),
      (12, "preview"),
      (13, null),
      (23, null),
      (24, "holiday"),
      (26, "holiday"),
      (27, null),
    ]) {
      final date = DateTime(2026, 12, day, 23, 59);
      expect(christmasIconWindow(date, internalUser: true), window);
      expect(christmasIconWindow(date, internalUser: false), isNull);
    }
    expect(
      christmasIconWindow(DateTime(2027, 12, 25), internalUser: true),
      null,
    );
  });

  test("switches once per window and restores the previous icon", () async {
    await openApp(DateTime(2026, 12, 11));
    expect(launcherIcon, "IconChristmas");

    launcherIcon = "IconGreen";
    await openApp(DateTime(2026, 12, 12));
    expect(launcherIcon, "IconGreen");

    launcherIcon = "IconChristmas";
    await openApp(DateTime(2026, 12, 13));
    expect(launcherIcon, "IconDark");

    await openApp(DateTime(2026, 12, 24));
    expect(launcherIcon, "IconChristmas");
    await openApp(DateTime(2026, 12, 27));
    expect(launcherIcon, "IconDark");
    expect(iconChanges, 4);
  });

  test("leaves non-internal users alone", () async {
    await openApp(DateTime(2026, 12, 25), internalUser: false);
    expect(launcherIcon, "IconDark");
    expect(iconChanges, 0);
  });
}
