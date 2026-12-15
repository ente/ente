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

  test(
    "unknown or removed persisted share mode values are treated as unset",
    () async {
      for (final value in ["future_mode", "smaller"]) {
        SharedPreferences.setMockInitialValues({
          "share_mode_default_v1": value,
        });
        final prefs = await SharedPreferences.getInstance();
        final settings = LocalSettings(prefs);

        expect(settings.getShareModeDefault(), isNull);
      }
    },
  );
}
