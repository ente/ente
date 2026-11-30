import "package:flutter_test/flutter_test.dart";
import "package:photos/settings/local_settings.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  test(
    "share mode default starts unset and persists stable string values",
    () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final settings = LocalSettings(prefs);

      expect(settings.getShareModeDefault(), isNull);

      for (final mode in ShareMode.values) {
        await settings.setShareModeDefault(mode);
        expect(settings.getShareModeDefault(), mode);
      }

      expect(prefs.getString("share_mode_default_v1"), "original");

      await settings.setShareModeDefault(null);
      expect(settings.getShareModeDefault(), isNull);
      expect(prefs.containsKey("share_mode_default_v1"), isFalse);
    },
  );

  test("unknown persisted share mode value is treated as unset", () async {
    SharedPreferences.setMockInitialValues({
      "share_mode_default_v1": "future_mode",
    });
    final prefs = await SharedPreferences.getInstance();
    final settings = LocalSettings(prefs);

    expect(settings.getShareModeDefault(), isNull);
  });
}
