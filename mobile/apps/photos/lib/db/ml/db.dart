import "dart:io" show File;
import "dart:typed_data" show Uint8List;

import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import "package:logging/logging.dart";
import "package:path/path.dart" show join;
import "package:path_provider/path_provider.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/common/base.dart";
import "package:photos/db/ml/ml_exclusive_operation.dart";
import "package:photos/db/ml/rust_db_model_mappers.dart" as mappers;
import "package:photos/events/embedding_updated_event.dart";
import "package:photos/models/ml/clip.dart";
import "package:photos/models/ml/face/face.dart";
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/models/ml/ml_versions.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/authenticated_session.dart";
import "package:photos/services/filedata/model/file_data.dart";
import "package:photos/services/machine_learning/ml_process_lock.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/src/rust/api/ml_indexing_api.dart" show MlAnalysis;

class MLDataDB {
  static final Logger _logger = Logger("MLDataDB");
  static const _clipFillBlocker = "clip_vector_db_migration_in_progress";
  static const _clusterCentroidFillBlocker =
      "cluster_centroid_vector_db_migration_in_progress";
  static const _faceFillBlocker = "face_vector_db_migration_in_progress";

  static const localGalleryDatabaseName = "ente.ml.offline.db";

  final String _databaseName;
  final rust.VectorPrecision _precision;

  MLDataDB._privateConstructor(this._databaseName, this._precision);

  static final MLDataDB instance = MLDataDB._privateConstructor(
    "ente.ml.db",
    rust.VectorPrecision.int8,
  );
  static final MLDataDB localGalleryInstance = MLDataDB._privateConstructor(
    localGalleryDatabaseName,
    rust.VectorPrecision.float32,
  );

  static Future<bool> hasLocalGalleryDatabase() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    return File(
      join(documentsDirectory.path, localGalleryDatabaseName),
    ).exists();
  }

  static Future<void> releaseVectorIndexes() async {
    await instance._releaseVectorIndexes();
    await localGalleryInstance._releaseVectorIndexes();
  }

  Future<rust.MlStore>? _dbFuture;

  Future<rust.MlStore> get store async {
    final future = _dbFuture ??= _openDatabase();
    try {
      return await future;
    } catch (e) {
      if (e is! DatabaseDowngradeError && identical(_dbFuture, future)) {
        _dbFuture = null;
      }
      rethrow;
    }
  }

  Future<String> _databasePath() async {
    final documentsDirectory = await getApplicationDocumentsDirectory();
    return join(documentsDirectory.path, _databaseName);
  }

  Future<rust.MlStore> _openDatabase() async {
    final path = await _databasePath();
    _logger.info("Opening rust ML DB access: DB path $path");
    try {
      return await rust.MlStore.open(path: path, precision: _precision);
    } on rust.MlDbError_Downgrade catch (e) {
      throw DatabaseDowngradeError(e.message);
    }
  }

  Future<rust.FillState> fillState(rust.Index index) async =>
      (await store).fillState(index: index);

  Future<rust.VectorStorage> vectorStorage() async =>
      (await store).vectorStorage();

  Future<int> databaseSize() async {
    final path = await _databasePath();
    var size = 0;
    for (final file in [File(path), File("$path-wal")]) {
      if (await file.exists()) {
        size += await file.length();
      }
    }
    return size;
  }

  Future<int> buildPendingVectorGraphs({required int maxVectors}) async =>
      (await store).buildPendingGraphs(maxVectors: maxVectors);

  Future<bool> rewriteVectors({required int maxRows}) async {
    final rewrite = await (await store).rewriteVectors(maxRows: maxRows);
    if (rewrite.rewritten > 0) {
      _logger.info(
        "Rewrote ${rewrite.rewritten} vectors in $_databaseName as ${_precision.name}",
      );
    }
    return rewrite.done;
  }

  Future<void> compactRewrittenVectors() async {
    final stopwatch = Stopwatch()..start();
    if (await (await store).compactRewrittenVectors()) {
      _logger.info(
        "Compacted $_databaseName in ${stopwatch.elapsedMilliseconds} ms",
      );
    }
  }

  Future<void> _releaseVectorIndexes() async {
    if (_dbFuture == null) return;
    try {
      await (await store).release();
    } catch (e, s) {
      _logger.warning("Failed to release vector indexes", e, s);
    }
  }

  Future<void> clearTable() => runMlOperationExclusive(
    MlOperation.clearData,
    () async => (await store).clearAll(),
  );

  Future<void> checkMigrateFillClipVectorDB({bool force = false}) =>
      _checkMigrateFillIndex(
        rust.Index.clip,
        force: force,
        operation: MlOperation.clipVectorMigration,
        blocker: _clipFillBlocker,
        fill: (db) => db.fillClipIndex(force: force),
      );

  Future<void> checkMigrateFillClusterCentroidVectorDB({bool force = false}) =>
      _checkMigrateFillIndex(
        rust.Index.clusterCentroid,
        force: force,
        operation: MlOperation.clusterCentroidVectorMigration,
        blocker: _clusterCentroidFillBlocker,
        fill: (db) => db.fillClusterCentroidIndex(force: force),
      );

  Future<void> checkMigrateFillFaceVectorDB({bool force = false}) =>
      _checkMigrateFillIndex(
        rust.Index.face,
        force: force,
        operation: MlOperation.faceVectorMigration,
        blocker: _faceFillBlocker,
        fill: (db) => db.fillFaceIndex(force: force),
      );

  Future<void> _checkMigrateFillIndex(
    rust.Index index, {
    required bool force,
    required MlOperation operation,
    required String blocker,
    required Future<rust.FillReport> Function(rust.MlStore db) fill,
  }) async {
    if (!force && await fillState(index) == rust.FillState.filled) {
      return;
    }
    await runMlOperationExclusive(
      operation,
      () => _fillIndex(index, blocker: blocker, fill: fill),
      waitDeadline: kMlMigrationLockWaitDeadline,
    );
  }

  Future<void> _fillIndex(
    rust.Index index, {
    required String blocker,
    required Future<rust.FillReport> Function(rust.MlStore db) fill,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      computeController.blockCompute(blocker: blocker);
      final report = await fill(await store);
      _logger.info(
        "${index.name} index fill ${report.outcome.name} in ${stopwatch.elapsedMilliseconds} ms: rows=${report.rows}, indexed=${report.indexed}, skipped=${report.skipped}, resumed=${report.resumed}",
      );
    } finally {
      stopwatch.stop();
      computeController.unblockCompute(blocker: blocker);
    }
  }

  Future<void> bulkInsertFaces(List<Face> faces) async => (await store)
      .bulkInsertFaces(faces: faces.map(mappers.toFaceRow).toList());

  Future<void> updateFaceIdToClusterId(
    Map<String, String> faceIDToClusterID,
  ) async => (await store).updateFaceIdToClusterId(
    faceIdToClusterId: faceIDToClusterID,
  );

  Future<Map<int, int>> faceIndexedFileIds({
    int minimumMlVersion = faceMlVersion,
  }) async =>
      (await store).faceIndexedFileIds(minimumMlVersion: minimumMlVersion);

  Future<Map<String, int>> clusterIdToFaceCount() async =>
      (await store).clusterIdToFaceCount();

  Future<Set<String>> getBadFaceSingletonClusterIDs() async =>
      (await store).getBadFaceSingletonClusterIds();

  Future<Set<String>> getClustersWithThreeOrMoreNotPersonFeedback() async =>
      (await store).getClustersWithThreeOrMoreNotPersonFeedback();

  Future<Set<String>> getPersonIgnoredClusters(String personID) async =>
      (await store).getPersonIgnoredClusters(personId: personID);

  Future<Map<String, Set<String>>> getPersonToRejectedSuggestions() async =>
      (await store).getPersonToRejectedSuggestions();

  Future<Set<String>> getPersonClusterIDs(String personID) async =>
      (await store).getPersonClusterIds(personId: personID);

  Future<Set<String>> getPersonsClusterIDs(List<String> personID) async =>
      (await store).getPersonsClusterIds(personIds: personID);

  Future<FaceWithoutEmbedding?> getCoverFaceForPerson({
    required int recentFileID,
    String? personID,
    String? avatarFaceId,
    String? clusterID,
  }) async {
    final db = await store;
    final row = await db.getCoverFaceForPerson(
      recentFileId: recentFileID,
      personId: personID,
      avatarFaceId: avatarFaceId,
      clusterId: clusterID,
    );
    return row == null ? null : mappers.toFaceWithoutEmbedding(row);
  }

  Future<List<FaceWithoutEmbedding>?> getFacesForGivenFileID(
    int fileUploadID,
  ) async {
    final db = await store;
    final rows = await db.getFacesForGivenFileId(fileUploadId: fileUploadID);
    return rows.isEmpty
        ? null
        : rows.map(mappers.toFaceWithoutEmbedding).toList();
  }

  Future<Map<int, rust.ImageFaceBoxes>> getFaceBoxesForFileIDs(
    Iterable<int> fileIDs, {
    Set<String> hiddenPeople = const {},
  }) async => (await store).getFaceBoxesForFileIds(
    fileIds: Int64List.fromList(fileIDs.toList()),
    hiddenPeople: hiddenPeople,
  );

  Future<Map<String, Iterable<String>>> getClusterToFaceIDs(
    Set<String> clusterIDs,
  ) async => (await store).getClusterToFaceIds(clusterIds: clusterIDs);

  Future<String?> getClusterIDForFaceID(String faceID) async =>
      (await store).getClusterIdForFaceId(faceId: faceID);

  Future<Iterable<String>> getFaceIDsForCluster(String clusterID) async =>
      (await store).getFaceIdsForCluster(clusterId: clusterID);

  Future<List<String>> getFaceIDsForClusterOrderedByScore(
    String clusterID, {
    int limit = 10,
  }) async => (await store).getFaceIdsForClusterOrderedByScore(
    clusterId: clusterID,
    limit: limit,
  );

  Future<Map<String, Map<String, Set<String>>>>
  getPersonToClusterIdToFaceIds() async =>
      (await store).getPersonToClusterIdToFaceIds();

  Future<Map<String, Set<String>>> getPersonToClusterIDs() async =>
      (await store).getPersonToClusterIds();

  Future<Set<String>> getFaceIDsForPerson(String personID) async =>
      (await store).getFaceIdsForPerson(personId: personID);

  Future<List<String>> getFaceIDsForPersonOrderedByScore(
    String personID, {
    int limit = 10,
  }) async => (await store).getFaceIdsForPersonOrderedByScore(
    personId: personID,
    limit: limit,
  );

  Future<Map<String, String?>> getFaceIdsToClusterIds(
    Iterable<String> faceIds,
  ) async => (await store).getFaceIdsToClusterIds(faceIds: faceIds.toList());

  Future<Map<int, Set<String>>> getFileIdToClusterIds() async =>
      (await store).getFileIdToClusterIds();

  Future<void> forceUpdateClusterIds(
    Map<String, String> faceIDToClusterID,
  ) async =>
      (await store).forceUpdateClusterIds(faceIdToClusterId: faceIDToClusterID);

  Future<void> removeFaceIdToClusterId(
    Map<String, String> faceIDToClusterID,
  ) async => (await store).removeFaceIdToClusterId(
    faceIdToClusterId: faceIDToClusterID,
  );

  Future<void> removePerson(String personID) async =>
      (await store).removePerson(personId: personID);

  Future<void> ungroupPerson(String personID) async =>
      (await store).ungroupPerson(personId: personID);

  Future<Set<int>> getErroredFileIDs() async {
    final db = await store;
    final fileIDs = await db.getErroredFileIds();
    return fileIDs.inner.toSet();
  }

  Future<void> pruneResolvedFaceErrorResults(List<int> fileIDs) async =>
      (await store).pruneResolvedFaceErrorResults(
        fileIds: Int64List.fromList(fileIDs),
      );

  Future<Set<int>> getFileIDsWithErrorResults(List<int> fileIDs) async {
    final db = await store;
    final result = await db.getFileIdsWithErrorResults(
      fileIds: Int64List.fromList(fileIDs),
    );
    return result.inner.toSet();
  }

  Future<void> deleteFaceIndexForFiles(List<int> fileIDs) async => (await store)
      .deleteFaceIndexForFiles(fileIds: Int64List.fromList(fileIDs));

  Future<int> getUnclusteredFaceCount() async =>
      (await store).getUnclusteredFaceCount();

  Future<void> assignClusterToPerson({
    required String personID,
    required String clusterID,
  }) async => (await store).assignClusterToPerson(
    personId: personID,
    clusterId: clusterID,
  );

  Future<void> bulkAssignClusterToPersonID(
    Map<String, String> clusterToPersonID,
  ) async => (await store).bulkAssignClusterToPersonId(
    clusterToPersonId: clusterToPersonID,
  );

  Future<void> captureNotPersonFeedback({
    required String personID,
    required String clusterID,
  }) async => (await store).captureNotPersonFeedback(
    personId: personID,
    clusterId: clusterID,
  );

  Future<void> bulkCaptureNotPersonFeedback(
    Map<String, String> clusterToPersonID,
  ) async => (await store).bulkCaptureNotPersonFeedback(
    clusterToPersonId: clusterToPersonID,
  );

  Future<void> removeNotPersonFeedback({
    required String personID,
    required String clusterID,
  }) async => (await store).removeNotPersonFeedback(
    personId: personID,
    clusterId: clusterID,
  );

  Future<void> removeClusterToPerson({
    required String personID,
    required String clusterID,
  }) async => (await store).removeClusterToPerson(
    personId: personID,
    clusterId: clusterID,
  );

  Future<Map<int, Set<String>>> getFileIdToClusterIDSet(
    String personID,
  ) async => (await store).getFileIdToClusterIdSet(personId: personID);

  Future<Map<int, Set<String>>> getFileIdToClusterIDSetForCluster(
    Set<String> clusterIDs,
  ) async =>
      (await store).getFileIdToClusterIdSetForCluster(clusterIds: clusterIDs);

  Future<void> deleteClusterSummary(String clusterID) async {
    try {
      await (await store).deleteClusterSummary(clusterId: clusterID);
    } on rust.MlDbError_Index catch (e, s) {
      _logClusterCentroidIndexWriteFailure("deleteClusterSummary", e, s);
    }
  }

  void _logClusterCentroidIndexWriteFailure(
    String operation,
    rust.MlDbError_Index error,
    StackTrace stackTrace,
  ) {
    _logger.severe(
      "ClusterCentroidVectorDB write failed during `$operation`. The index is marked stale and refills on the next fill check.",
      error,
      stackTrace,
    );
  }

  Future<Map<String, String>> getClusterIDToPersonID() async =>
      (await store).getClusterIdToPersonId();

  Future<void> dropClustersAndPersonTable({bool faces = false}) async {
    try {
      await (await store).dropClustersAndPersonTable(faces: faces);
    } catch (e, s) {
      _logger.severe("Error dropping clusters and person table", e, s);
    }
  }

  Future<void> dropFacesFeedbackTables() async {
    try {
      final db = await store;
      await db.dropFacesFeedbackTables();
    } catch (e) {
      _logger.severe('Error dropping feedback tables', e);
    }
  }

  Future<List<int>> getFileIDsOfPersonID(String personID) async {
    final db = await store;
    final fileIDs = await db.getFileIdsOfPersonId(personId: personID);
    return fileIDs.inner.toList();
  }

  Future<List<int>> getFileIDsOfClusterID(String clusterID) async {
    final db = await store;
    final fileIDs = await db.getFileIdsOfClusterId(clusterId: clusterID);
    return fileIDs.inner.toList();
  }

  Future<Set<int>> getAllFileIDsOfFaceIDsNotInAnyCluster() async {
    final db = await store;
    final fileIDs = await db.getAllFileIdsOfFaceIdsNotInAnyCluster();
    return fileIDs.inner.toSet();
  }

  Future<Set<int>> getAllFilesAssociatedWithAllClusters({
    List<String>? exceptClusters,
  }) async {
    final db = await store;
    final fileIDs = await db.getAllFilesAssociatedWithAllClusters(
      exceptClusters: exceptClusters,
    );
    return fileIDs.inner.toSet();
  }

  Future<Map<int, int>> clipIndexedFileWithVersion() async =>
      (await store).clipIndexedFileWithVersion();

  Future<int> getClipIndexedFileCount({
    int minimumMlVersion = clipMlVersion,
  }) async =>
      (await store).getClipIndexedFileCount(minimumMlVersion: minimumMlVersion);

  Future<Map<int, int>> petIndexedFileIds({
    int minimumMlVersion = petMlVersion,
  }) async =>
      (await store).petIndexedFileIds(minimumMlVersion: minimumMlVersion);

  Future<Set<int>> getFullyIndexedFileIds({required bool includePets}) async {
    final db = await store;
    final fileIDs = await db.getFullyIndexedFileIds(includePets: includePets);
    return fileIDs.inner.toSet();
  }

  Future<void> putClip(List<ClipEmbedding> embeddings) async {
    if (embeddings.isEmpty) return;
    await (await store).putClip(
      embeddings: embeddings.map(mappers.toClipEmbeddingRow).toList(),
    );
    Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<void> commitAnalysis(
    MlAnalysis analysis, {
    required Uint8List fileKey,
    required Uint8List? remoteJson,
    required String client,
    required int flags,
  }) async {
    final stored = await (await store).commitAnalysis(
      session: authenticatedSession(),
      analysis: analysis,
      key: fileKey,
      remoteJson: remoteJson,
      client: client,
      flags: flags,
    );
    if (stored.clip) Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<void> storeAnalysis(MlAnalysis analysis) async {
    final stored = await (await store).storeAnalysis(analysis: analysis);
    if (stored.clip) Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<List<rust.LocalGalleryCoverage>> localGalleryCoverage(
    List<int> localIDs,
  ) async => (await store).localGalleryCoverage(
    localIds: Int64List.fromList(localIDs),
  );

  Future<rust.CarriedOver> carryOverLocalGallery(
    rust.CarryOverRequest file, {
    required String client,
  }) async {
    final carried = await (await store).carryOverLocalGallery(
      session: authenticatedSession(),
      localGallery: await localGalleryInstance.store,
      file: file,
      client: client,
    );
    if (carried case rust.CarriedOver_Stored(clip: true)) {
      Bus.instance.fire(EmbeddingUpdatedEvent());
    }
    return carried;
  }

  Future<List<rust.HydratedFile>> hydrate(
    List<rust.HydrationRequest> files,
  ) async {
    if (files.isEmpty) return [];
    final hydrated = await (await store).hydrate(
      session: authenticatedSession(),
      files: files,
    );
    final storedClip = hydrated.any(
      (file) => switch (file.hydration) {
        rust.Hydration_Found(:final storedClip) => storedClip,
        _ => false,
      },
    );
    if (storedClip) Bus.instance.fire(EmbeddingUpdatedEvent());
    return hydrated;
  }

  Future<void> deleteClipEmbeddings(List<int> fileIDs) async {
    await (await store).deleteClip(fileIds: Int64List.fromList(fileIDs));
    Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<void> deleteClipIndexes() async {
    await (await store).deleteAllClip();
    Bus.instance.fire(EmbeddingUpdatedEvent());
  }

  Future<void> putFaceIdCachedForPersonOrCluster(
    String personOrClusterId,
    String faceID,
  ) async => (await store).putFaceIdCachedForPersonOrCluster(
    personOrClusterId: personOrClusterId,
    faceId: faceID,
  );

  Future<String?> getFaceIdUsedForPersonOrCluster(
    String personOrClusterId,
  ) async => (await store).getFaceIdUsedForPersonOrCluster(
    personOrClusterId: personOrClusterId,
  );

  Future<void> removeFaceIdCachedForPersonOrCluster(
    String personOrClusterID,
  ) async => (await store).removeFaceIdCachedForPersonOrCluster(
    personOrClusterId: personOrClusterID,
  );

  Future<Set<String>> getClustersForMemoryLane(Set<String> assigned) async =>
      (await store).getClustersForMemoryLane(assigned: assigned);

  Future<void> putFDStatus(List<FDStatus> fdStatusList) async =>
      (await store).putFdStatus(
        fdStatusList: fdStatusList.map(mappers.toFdStatusRow).toList(),
      );

  Future<Map<int, PreviewInfo>> getFileIDsVidPreview() async {
    final db = await store;
    final rows = await db.getFileIdsVidPreview();
    return rows.map(
      (fileID, info) => MapEntry(fileID, mappers.toPreviewInfo(info)),
    );
  }

  Future<Set<int>> getFileIDsWithFDData({DataType? type}) async {
    final db = await store;
    final fileIDs = await db.getFileIdsWithFdData(dataType: type?.toJson());
    return fileIDs.inner.toSet();
  }
}
