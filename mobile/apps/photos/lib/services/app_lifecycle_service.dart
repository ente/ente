import "dart:async";

import 'package:logging/logging.dart';
import 'package:media_extension/media_extension_action_types.dart';
import "package:photos/db/ml/db.dart";
import "package:shared_preferences/shared_preferences.dart";

class AppLifecycleService {
  static const String keyLastAppOpenTime = "last_app_open_time";

  final _logger = Logger("AppLifecycleService");

  bool isForeground = false;
  DateTime foregroundedAt = DateTime.now();
  MediaExtentionAction mediaExtensionAction = MediaExtentionAction(
    action: IntentAction.main,
  );
  late SharedPreferences _preferences;

  static final AppLifecycleService instance =
      AppLifecycleService._privateConstructor();

  AppLifecycleService._privateConstructor();

  void init(SharedPreferences preferences) {
    _preferences = preferences;
  }

  void setMediaExtensionAction(MediaExtentionAction mediaExtensionAction) {
    _logger.info("App invoked via ${mediaExtensionAction.action}");
    this.mediaExtensionAction = mediaExtensionAction;
  }

  void onAppInForeground(String reason) {
    _logger.info("App in foreground via $reason");
    isForeground = true;
    foregroundedAt = DateTime.now();
  }

  void onAppInBackground(String reason) {
    _logger.info("App in background $reason");
    if (isForeground) {
      _preferences.setInt(
        keyLastAppOpenTime,
        DateTime.now().microsecondsSinceEpoch,
      );
    } else {
      _logger.info("App already in background, skipping open time update");
    }
    isForeground = false;
    unawaited(MLDataDB.releaseVectorIndexes());
  }

  int getLastAppOpenTime() {
    return _preferences.getInt(keyLastAppOpenTime) ?? 0;
  }
}
