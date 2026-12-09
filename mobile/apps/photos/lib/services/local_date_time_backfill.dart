import "dart:async";

import "package:logging/logging.dart";
import "package:photos/db/files_db.dart";
import "package:shared_preferences/shared_preferences.dart";

class LocalDateTimeBackfill {
  LocalDateTimeBackfill(this._prefs);

  static const _completedKey = "local_datetime_backfill_completed";
  static const _delay = Duration(seconds: 20);

  final SharedPreferences _prefs;
  final _logger = Logger("LocalDateTimeBackfill");
  bool _isScheduled = false;

  bool get isCompleted => _prefs.getBool(_completedKey) ?? false;

  Future<void> scheduleIfNeeded() async {
    if (isCompleted || _isScheduled) return;
    _isScheduled = true;
    try {
      if (!await FilesDB.instance.hasFilesWithoutLocalDateTime()) {
        await _prefs.setBool(_completedKey, true);
        _isScheduled = false;
        return;
      }
    } catch (e, s) {
      _logger.severe("Local datetime check failed", e, s);
      _isScheduled = false;
      return;
    }
    unawaited(_backfillAfterDelay());
  }

  Future<void> _backfillAfterDelay() async {
    try {
      await Future<void>.delayed(_delay);
      final stopwatch = Stopwatch()..start();
      await FilesDB.instance.backfillLocalDateTimes();
      await _prefs.setBool(_completedKey, true);
      _logger.info(
        "Backfilled local datetimes in ${stopwatch.elapsedMilliseconds}ms",
      );
    } catch (e, s) {
      _logger.severe("Local datetime backfill failed", e, s);
    } finally {
      _isScheduled = false;
    }
  }
}
