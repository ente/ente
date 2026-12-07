import "dart:async";

import "package:logging/logging.dart";
import "package:photos/db/files_db.dart";
import "package:shared_preferences/shared_preferences.dart";

class LocalCaptureTimeBackfill {
  LocalCaptureTimeBackfill(this._prefs);

  static const _completedKey = "local_capture_time_backfill_completed";
  static const _delay = Duration(seconds: 20);

  final SharedPreferences _prefs;
  final _logger = Logger("LocalCaptureTimeBackfill");
  bool _isScheduled = false;

  bool get isCompleted => _prefs.getBool(_completedKey) ?? false;

  Future<void> scheduleIfNeeded() async {
    if (isCompleted || _isScheduled) return;
    _isScheduled = true;
    try {
      if (!await FilesDB.instance.hasFilesWithoutLocalCaptureTime()) {
        await _prefs.setBool(_completedKey, true);
        _isScheduled = false;
        return;
      }
    } catch (e, s) {
      _logger.severe("Local capture time check failed", e, s);
      _isScheduled = false;
      return;
    }
    unawaited(_backfillAfterDelay());
  }

  Future<void> _backfillAfterDelay() async {
    try {
      await Future<void>.delayed(_delay);
      final stopwatch = Stopwatch()..start();
      await FilesDB.instance.backfillLocalCaptureTimes();
      await _prefs.setBool(_completedKey, true);
      _logger.info(
        "Backfilled local capture times in ${stopwatch.elapsedMilliseconds}ms",
      );
    } catch (e, s) {
      _logger.severe("Local capture time backfill failed", e, s);
    } finally {
      _isScheduled = false;
    }
  }
}
