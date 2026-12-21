import "package:dio/dio.dart";

bool isCollectionNotAccessibleError(DioException e) =>
    e.response?.statusCode == 403 &&
    e.response?.data is Map &&
    (e.response!.data as Map)['code'] == 'COLLECTION_NOT_ACCESSIBLE';

bool isFileMissingFromAlbumError(DioException e) =>
    (e.response?.statusCode == 404 || e.response?.statusCode == 410) &&
    e.response?.data is Map &&
    (e.response!.data as Map)['code'] == 'FILE_NOT_FOUND_IN_ALBUM';

typedef PendingMlFileCollections = ({
  int uploadedFileID,
  int? instructionCollectionID,
  Set<int> currentCollectionIDs,
});

({Map<int, int> collectionSamples, Set<int> syncDroppedIds})
collectUncachedCollectionProbes(
  Iterable<PendingMlFileCollections> pendingFiles, {
  required Set<int> uncachedCollectionIDs,
}) {
  final collectionSamples = <int, int>{};
  final syncDroppedIds = <int>{};
  for (final file in pendingFiles) {
    if (file.currentCollectionIDs.isEmpty ||
        !file.currentCollectionIDs.contains(file.instructionCollectionID)) {
      syncDroppedIds.add(file.uploadedFileID);
    }
    for (final cid in file.currentCollectionIDs) {
      if (uncachedCollectionIDs.contains(cid)) {
        collectionSamples.putIfAbsent(cid, () => file.uploadedFileID);
      }
    }
  }
  return (collectionSamples: collectionSamples, syncDroppedIds: syncDroppedIds);
}

({Set<int> droppedIds, Set<int> staleFileIds}) planStaleCollectionPruning(
  Iterable<PendingMlFileCollections> pendingFiles, {
  required Set<int> syncDroppedIds,
  required Set<int> deadCollections,
}) {
  final droppedIds = <int>{...syncDroppedIds};
  final staleFileIds = <int>{};
  if (deadCollections.isEmpty) {
    return (droppedIds: droppedIds, staleFileIds: staleFileIds);
  }
  for (final file in pendingFiles) {
    if (file.currentCollectionIDs.isEmpty) continue;
    final remaining = file.currentCollectionIDs.difference(deadCollections);
    if (remaining.isEmpty) {
      droppedIds.add(file.uploadedFileID);
      staleFileIds.add(file.uploadedFileID);
    } else if (deadCollections.contains(file.instructionCollectionID)) {
      droppedIds.add(file.uploadedFileID);
    }
  }
  return (droppedIds: droppedIds, staleFileIds: staleFileIds);
}
