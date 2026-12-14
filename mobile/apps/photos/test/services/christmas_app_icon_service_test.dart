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

  Future<void> openApp(DateTime now) =>
      applyChristmasAppIcon(now, settings: settings);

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

  test("only Dec 24-26, 2026 is a Christmas icon window", () {
    for (final (day, window) in [
      (9, null),
      (10, null),
      (11, null),
      (23, null),
      (24, "holiday"),
      (25, "holiday"),
      (26, "holiday"),
      (27, null),
    ]) {
      final date = DateTime(2026, 12, day, 23, 59);
      expect(christmasIconWindow(date), window);
    }
    expect(christmasIconWindow(DateTime(2027, 12, 25)), null);
  });

  test("switches once per window and restores the previous icon", () async {
    await openApp(DateTime(2026, 12, 24));
    expect(launcherIcon, "IconChristmas");

    launcherIcon = "IconGreen";
    await openApp(DateTime(2026, 12, 26));
    expect(launcherIcon, "IconGreen");

    launcherIcon = "IconChristmas";
    await openApp(DateTime(2026, 12, 27));
    expect(launcherIcon, "IconDark");
    expect(iconChanges, 2);
  });
}
