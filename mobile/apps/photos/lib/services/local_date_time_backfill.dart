import "dart:async";

import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/force_reload_home_gallery_event.dart";

class LocalDateTimeBackfill {
  static const _delay = Duration(seconds: 20);

  final _logger = Logger("LocalDateTimeBackfill");
  bool _isScheduled = false;

  Future<void> scheduleIfNeeded() async {
    if (_isScheduled) return;
    _isScheduled = true;
    try {
      if (await FilesDB.instance.ordersByLocalDateTime()) {
        _isScheduled = false;
        return;
      }
    } catch (e, s) {
      _logger.severe("Local datetime order check failed", e, s);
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
      final backfillMs = stopwatch.elapsedMilliseconds;
      await FilesDB.instance.addLocalDateTimeOrderIndex();
      _logger.info(
        "Backfilled local datetimes in ${backfillMs}ms, indexed them in "
        "${stopwatch.elapsedMilliseconds - backfillMs}ms",
      );
      Bus.instance.fire(ForceReloadHomeGalleryEvent("localDateTimeOrder"));
    } catch (e, s) {
      _logger.severe("Local datetime backfill failed", e, s);
    } finally {
      _isScheduled = false;
    }
  }
}
