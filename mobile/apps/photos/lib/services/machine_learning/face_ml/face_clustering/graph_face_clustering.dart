import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import "package:logging/logging.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/events/people_changed_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/face_clustering.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/utils/face/face_thumbnail_cache.dart";

class GraphFaceClustering {
  static final Logger _logger = Logger("GraphFaceClustering");
  static const _regroupedAtKey = "graph_face_clustering.regrouped_at";

  static Future<void> refreshCoversIfRegroupedSince(
    int timeInMicroseconds,
  ) async {
    final prefs = ServiceLocator.instance.prefs;
    await prefs.reload();
    if ((prefs.getInt(_regroupedAtKey) ?? 0) > timeInMicroseconds) {
      _refreshCovers();
    }
  }

  static void _refreshCovers() {
    clearCachedFaceIDsForPersonsAndClusters();
    Bus.instance.fire(PeopleChangedEvent(type: PeopleEventType.regroupedFaces));
  }

  final MLDataDB _mlDataDB;

  GraphFaceClustering(this._mlDataDB);

  Future<bool> cluster({
    required rust.RegroupPolicy regroup,
    required bool? caughtUp,
    required MlRunControl control,
    required Future<Iterable<int>> Function() loadFileIDs,
    required Future<Map<String, List<String>>> Function() loadRejectedFaces,
  }) async {
    final store = await _mlDataDB.store;
    for (
      var attempt = 1;
      attempt <= kMaxStaleFaceClusteringAttempts;
      attempt++
    ) {
      if (control.stopRequested) return false;
      final expectedEpoch = await store.clusterMutationEpoch();
      final fileIDs = await loadFileIDs();
      final rejectedFaces = await loadRejectedFaces();
      if (control.stopRequested) return false;
      try {
        final clustering = await store.clusterFacesByGraph(
          fileIds: Int64List.fromList(fileIDs.toList()),
          regroup: regroup,
          caughtUp: caughtUp,
          expectedEpoch: expectedEpoch,
          rejectedFaces: rejectedFaces,
        );
        return await _settle(clustering);
      } on rust.MlDbError_StaleClusteringRun {
        _logger.info(
          "Graph face clustering aborted as stale "
          "(attempt $attempt/$kMaxStaleFaceClusteringAttempts)",
        );
      }
    }
    return false;
  }

  Future<bool> _settle(rust.GraphClustering clustering) async {
    switch (clustering) {
      case rust.GraphClustering_Deferred():
        _logger.info("Graph face clustering waits for a full regroup");
        return false;
      case rust.GraphClustering_UpToDate():
        return true;
      case rust.GraphClustering_Updated(
        :final newFaces,
        :final joinedExisting,
        :final newGroups,
        :final loneFaces,
        :final personJoins,
        :final personJoinFaces,
        :final elapsedMs,
      ):
        _logger.info(
          "Placed $newFaces new faces in $elapsedMs ms: $joinedExisting joined "
          "existing clusters, $newGroups new groups, $loneFaces alone; "
          "$personJoins clusters ($personJoinFaces faces) joined persons",
        );
      case rust.GraphClustering_Regrouped(
        :final reason,
        :final faces,
        :final groups,
        :final loneFaces,
        :final keptIds,
        :final movedFaces,
        :final personJoins,
        :final personJoinFaces,
        :final graphBuildMs,
        :final elapsedMs,
      ):
        _logger.info(
          "Regrouped $faces faces (${reason.name}) in $elapsedMs ms, "
          "graph $graphBuildMs ms: $groups groups, $loneFaces alone, "
          "$keptIds ids kept, $movedFaces faces moved, "
          "$personJoins groups ($personJoinFaces faces) joined persons",
        );
        await ServiceLocator.instance.prefs.setInt(
          _regroupedAtKey,
          DateTime.now().microsecondsSinceEpoch,
        );
        _refreshCovers();
        return true;
    }
    Bus.instance.fire(PeopleChangedEvent());
    return true;
  }
}
