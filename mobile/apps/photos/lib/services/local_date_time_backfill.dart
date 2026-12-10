import "dart:async";

import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/events/force_reload_home_gallery_event.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/memory_lane/memory_lane_service.dart";
import "package:photos/services/search_service.dart";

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
      _logger.info(
        "Backfilled local datetimes in ${stopwatch.elapsedMilliseconds}ms",
      );
      SearchService.instance.invalidateFileCaches();
      CollectionsService.instance.invalidateNewestFileTimes();
      unawaited(MemoryLaneService.instance.recomputeTimelines());
      Bus.instance.fire(ForceReloadHomeGalleryEvent("localDateTimeOrder"));
    } catch (e, s) {
      _logger.severe("Local datetime backfill failed", e, s);
    } finally {
      _isScheduled = false;
    }
  }
}
