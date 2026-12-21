import "dart:io" show File, Platform;
import "dart:math" as math show min;
import "dart:typed_data" show Uint8List;

import "package:dio/dio.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/services.dart" show PlatformException;
import "package:logging/logging.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/ml/ml_typedefs.dart";
import "package:photos/models/ml/ml_versions.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/filedata/model/file_data.dart";
import "package:photos/services/machine_learning/face_ml/face_alignment/alignment_result.dart";
import "package:photos/services/machine_learning/face_ml/face_detection/detection.dart";
import "package:photos/services/machine_learning/local_gallery_ml_carry_over.dart";
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/ml_file_retrieval.dart";
import "package:photos/services/machine_learning/ml_result.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/services/search_service.dart";
import "package:photos/services/sync/origin_fetch_tracker.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust_db;
import "package:photos/src/rust/api/ml_indexing_api.dart" as rust_ml;
import "package:photos/utils/file_key.dart";
import "package:photos/utils/network_util.dart";

final _logger = Logger("MlUtil");

enum MLMode { enteGallery, localGallery }

class IndexStatus {
  final int indexedItems, pendingItems;
  final bool? hasWifiEnabled;

  IndexStatus(this.indexedItems, this.pendingItems, [this.hasWifiEnabled]);
}

class FileMLInstruction {
  final EnteFile file;
  final MLMode mode;
  final int? localGalleryFileKey;
  bool shouldRunFaces;
  bool shouldRunClip;
  bool shouldRunPets;
  final bool hydrationOnly;
  Uint8List? existingRemoteMLJson;
  bool remoteMLStateKnown = false;

  FileMLInstruction({
    required this.file,
    required this.mode,
    this.localGalleryFileKey,
    required this.shouldRunFaces,
    required this.shouldRunClip,
    this.shouldRunPets = false,
  }) : hydrationOnly = false;

  FileMLInstruction.hydrationOnly(this.file)
    : mode = MLMode.enteGallery,
      localGalleryFileKey = null,
      shouldRunFaces = true,
      shouldRunClip = true,
      shouldRunPets = false,
      hydrationOnly = true;

  bool get pendingML =>
      !hydrationOnly && (shouldRunFaces || shouldRunClip || shouldRunPets);
  bool get isLocalGallery => mode == MLMode.localGallery;
  int get fileKey =>
      isLocalGallery ? localGalleryFileKey! : file.uploadedFileID!;
}

class RemoteMLHydrationSummary {
  final int candidateFiles;
  final int hydratedFaces;
  final int hydratedClips;
  final int remainingLocalMl;
  final bool skippedDueToCandidateThreshold;

  const RemoteMLHydrationSummary({
    this.candidateFiles = 0,
    this.hydratedFaces = 0,
    this.hydratedClips = 0,
    this.remainingLocalMl = 0,
    this.skippedDueToCandidateThreshold = false,
  });
}

class _OnlineMLIndexingCandidates {
  final List<FileMLInstruction> matched;
  final List<FileMLInstruction> unmatched;

  const _OnlineMLIndexingCandidates({
    required this.matched,
    required this.unmatched,
  });
}

// Keep these eligibility rules in sync with candidate enumeration below.
Future<IndexStatus> getIndexStatus() async {
  try {
    final bool localGallery = isLocalGalleryMode;
    final mlDataDB = localGallery
        ? MLDataDB.localGalleryInstance
        : MLDataDB.instance;
    final bool petActive =
        flagService.petEnabled &&
        localSettings.petRecognitionEnabled &&
        (localGallery || localSettings.isMLLocalIndexingEnabled);
    final Set<int> indexedFileKeys = await mlDataDB.getFullyIndexedFileIds(
      includePets: petActive,
    );
    int total = 0;
    int indexed = 0;
    if (localGallery) {
      final enteFiles = await SearchService.instance.getAllFilesForSearch();
      final Set<int> seenKeys = {};
      final localIds = <String>[];
      for (final EnteFile enteFile in enteFiles) {
        if (enteFile.fileType == FileType.other) {
          continue;
        }
        if ((enteFile.localID ?? '').isEmpty ||
            (enteFile.uploadedFileID != null &&
                enteFile.uploadedFileID != -1)) {
          continue;
        }
        localIds.add(enteFile.localID!);
      }
      final localIdToIntId = await OfflineFilesDB.instance.ensureLocalIntIds(
        localIds,
      );
      for (final localId in localIds) {
        final localIntId = localIdToIntId[localId];
        if (localIntId == null || !seenKeys.add(localIntId)) {
          continue;
        }
        total++;
        if (indexedFileKeys.contains(localIntId)) {
          indexed++;
        }
      }
    } else {
      final (:visible, :hidden) = await _getIndexableFileRows();
      final fileIDs = [
        for (final row in [...visible, ...hidden]) row.uploadedFileID,
      ];
      total = fileIDs.length;
      indexed = fileIDs.where(indexedFileKeys.contains).length;
    }
    final hasWifiEnabled = await canUseHighBandwidth();
    _logger.info(
      "IndexStatus: $indexed indexed of $total total (localGallery: $localGallery, petActive: $petActive, hasWifiEnabled: $hasWifiEnabled)",
    );
    return IndexStatus(indexed, total - indexed, hasWifiEnabled);
  } catch (e, s) {
    _logger.severe('Error getting ML status', e, s);
    rethrow;
  }
}

Future<({List<UploadedFileRow> visible, List<UploadedFileRow> hidden})>
_getIndexableFileRows() async {
  final rows = await FilesDB.instance.getUploadedFileRows();
  final hiddenCollectionIDs = CollectionsService.instance
      .getHiddenCollectionIds();
  final hiddenRows = [
    for (final row in rows)
      if (hiddenCollectionIDs.contains(row.collectionID)) row,
  ]..sort(_byCollectionThenGeneratedID);
  final hiddenFileIDs = {for (final row in hiddenRows) row.uploadedFileID};
  final visibleFileIDs = <int>{};
  final indexableHiddenFileIDs = <int>{};
  return (
    visible: [
      for (final row in rows)
        if (!hiddenFileIDs.contains(row.uploadedFileID) &&
            visibleFileIDs.add(row.uploadedFileID) &&
            row.fileType != FileType.other)
          row,
    ],
    hidden: [
      for (final row in hiddenRows)
        if (row.fileType != FileType.other &&
            indexableHiddenFileIDs.add(row.uploadedFileID))
          row,
    ],
  );
}

int _byCollectionThenGeneratedID(UploadedFileRow a, UploadedFileRow b) =>
    a.collectionID == b.collectionID
    ? a.generatedID.compareTo(b.generatedID)
    : a.collectionID!.compareTo(b.collectionID!);

Future<List<EnteFile>> _loadUnchangedFiles(List<UploadedFileRow> rows) async {
  final filesByGeneratedID = {
    for (final file in await FilesDB.instance.getFilesByGeneratedIDs(
      rows.map((row) => row.generatedID).toList(),
    ))
      file.generatedID!: file,
  };
  return [
    for (final row in rows)
      if (filesByGeneratedID[row.generatedID] case final file?
          when file.uploadedFileID == row.uploadedFileID &&
              file.collectionID == row.collectionID &&
              file.fileType == row.fileType)
        file,
  ];
}

Future<Set<int>> _failedFaceAnalysesWithRemoteData(
  MLDataDB mlDataDB,
  Set<int> filesWithFDStatus,
) async {
  final failed = (await mlDataDB.getErroredFileIDs()).intersection(
    filesWithFDStatus,
  );
  if (failed.isEmpty) return failed;
  await mlDataDB.pruneResolvedFaceErrorResults(failed.toList());
  final unresolved = (await mlDataDB.getErroredFileIDs()).intersection(failed);
  if (unresolved.isNotEmpty) {
    _logger.info(
      "Fetching remote ML for ${unresolved.length} files whose face analysis failed locally",
    );
  }
  return unresolved;
}

// Throttles remote embedding checks for files owned by others when local
// indexing is disabled.
int _lastFetchTimeForOthersIndexed = 0;

Future<_OnlineMLIndexingCandidates> _getOnlineFilesForMlIndexingCandidates({
  bool forOwnedRemoteHydration = false,
}) async {
  final mlDataDB = MLDataDB.instance;
  final time = DateTime.now();
  final Map<int, int> faceIndexedFileIDs = await mlDataDB.faceIndexedFileIds();
  final Map<int, int> clipIndexedFileIDs = await mlDataDB
      .clipIndexedFileWithVersion();
  final bool petEnabled =
      flagService.petEnabled &&
      localSettings.petRecognitionEnabled &&
      localSettings.isMLLocalIndexingEnabled;
  final Map<int, int> petIndexedFileIDs = petEnabled
      ? await mlDataDB.petIndexedFileIds()
      : const {};
  bool shouldRunFaces(int fileID) =>
      _shouldRunIndexingWithFileId(fileID, faceIndexedFileIDs, faceMlVersion);
  bool shouldRunClip(int fileID) =>
      _shouldRunIndexingWithFileId(fileID, clipIndexedFileIDs, clipMlVersion);
  bool shouldRunPets(int fileID) =>
      petEnabled &&
      _shouldRunIndexingWithFileId(fileID, petIndexedFileIDs, petMlVersion);
  bool needsIndexing(int fileID) =>
      shouldRunFaces(fileID) || shouldRunClip(fileID) || shouldRunPets(fileID);

  final Set<int> filesWithFDStatus = await mlDataDB.getFileIDsWithFDData(
    type: DataType.mlData,
  );
  final Set<int> failedFacesWithRemoteData = localSettings.remoteFetchEnabled
      ? await _failedFaceAnalysesWithRemoteData(mlDataDB, filesWithFDStatus)
      : const {};
  bool shouldHydrateOnly(int fileID) =>
      !needsIndexing(fileID) && failedFacesWithRemoteData.contains(fileID);
  final userID = Configuration.instance.getUserID();
  bool isCandidate(UploadedFileRow row) {
    final fileID = row.uploadedFileID;
    if (!forOwnedRemoteHydration) {
      return needsIndexing(fileID) || shouldHydrateOnly(fileID);
    }
    return (row.ownerID == null || row.ownerID == userID) &&
        filesWithFDStatus.contains(fileID) &&
        (shouldRunFaces(fileID) ||
            shouldRunClip(fileID) ||
            shouldHydrateOnly(fileID));
  }

  final (:visible, :hidden) = await _getIndexableFileRows();
  final visibleFiles = await _loadUnchangedFiles([
    for (final row in visible)
      if (isCandidate(row)) row,
  ]);
  final hiddenFiles = await _loadUnchangedFiles([
    for (final row in hidden)
      if (isCandidate(row)) row,
  ]);
  final sortedBylocalID = <FileMLInstruction>[
    for (final file in [
      ...visibleFiles.where((file) => (file.localID ?? '').isNotEmpty),
      ...visibleFiles.where((file) => (file.localID ?? '').isEmpty),
      ...hiddenFiles,
    ])
      shouldHydrateOnly(file.uploadedFileID!)
          ? FileMLInstruction.hydrationOnly(file)
          : FileMLInstruction(
              file: file,
              mode: MLMode.enteGallery,
              shouldRunFaces: shouldRunFaces(file.uploadedFileID!),
              shouldRunClip: shouldRunClip(file.uploadedFileID!),
              shouldRunPets: shouldRunPets(file.uploadedFileID!),
            ),
  ];
  final splitResult = sortedBylocalID.splitMatch(
    (i) => filesWithFDStatus.contains(i.file.uploadedFileID!),
  );

  _logger.info(
    "Getting list of  ${sortedBylocalID.length} files to index for ML took ${DateTime.now().difference(time).inMilliseconds} ms",
  );
  return _OnlineMLIndexingCandidates(
    matched: splitResult.matched,
    unmatched: splitResult.unmatched,
  );
}

Future<List<FileMLInstruction>> getFilesForMlIndexing() async {
  _logger.info('getFilesForMlIndexing called');
  final candidateSplit = await _getOnlineFilesForMlIndexingCandidates();
  if (!localSettings.isMLLocalIndexingEnabled) {
    final carryOverCandidates = await getLocalGalleryCarryOverCandidates(
      candidateSplit.unmatched,
    );
    final time = DateTime.now().millisecondsSinceEpoch;
    if ((time - _lastFetchTimeForOthersIndexed) > 1000 * 60 * 60 * 24) {
      final filesOwnedByOthers = [];
      for (final instruction in candidateSplit.unmatched) {
        if (instruction.file.isUploaded && !instruction.file.isOwner) {
          filesOwnedByOthers.add(instruction);
        }
      }
      if (filesOwnedByOthers.isNotEmpty) {
        _lastFetchTimeForOthersIndexed = time;
      }
      _logger.info(
        'Checking index for ${filesOwnedByOthers.length} owned by others',
      );
      return [
        ...candidateSplit.matched,
        ...filesOwnedByOthers,
        ...carryOverCandidates,
      ];
    }
    return [...candidateSplit.matched, ...carryOverCandidates];
  }
  return [...candidateSplit.matched, ...candidateSplit.unmatched];
}

Future<List<FileMLInstruction>> getLocalGalleryFilesForMlIndexing() async {
  _logger.info('getLocalGalleryFilesForMlIndexing called');
  final mlDataDB = MLDataDB.localGalleryInstance;
  final Map<int, int> faceIndexedFileIDs = await mlDataDB.faceIndexedFileIds();
  final Map<int, int> clipIndexedFileIDs = await mlDataDB
      .clipIndexedFileWithVersion();
  final bool petEnabled =
      flagService.petEnabled && localSettings.petRecognitionEnabled;
  final Map<int, int> petIndexedFileIDs = petEnabled
      ? await mlDataDB.petIndexedFileIds()
      : const {};
  final Set<int> queuedFileIDs = {};

  final enteFiles = await SearchService.instance.getAllFilesForSearch();
  final candidateFiles = <EnteFile>[];
  final localIds = <String>[];
  final List<FileMLInstruction> instructions = [];

  for (final EnteFile enteFile in enteFiles) {
    if (enteFile.fileType == FileType.other) {
      continue;
    }
    if ((enteFile.localID ?? '').isEmpty ||
        (enteFile.uploadedFileID != null && enteFile.uploadedFileID != -1)) {
      continue;
    }
    final localID = enteFile.localID!;
    candidateFiles.add(enteFile);
    localIds.add(localID);
  }
  candidateFiles.sort((first, second) {
    final result = second.creationTime!.compareTo(first.creationTime!);
    if (result != 0) return result;
    return second.generatedID!.compareTo(first.generatedID!);
  });

  final localIdToIntId = await OfflineFilesDB.instance.ensureLocalIntIds(
    localIds,
  );

  for (final enteFile in candidateFiles) {
    final localID = enteFile.localID!;
    final localIntId = localIdToIntId[localID];
    if (localIntId == null) {
      continue;
    }
    if (queuedFileIDs.contains(localIntId)) {
      continue;
    }
    queuedFileIDs.add(localIntId);
    final shouldRunFaces = _shouldRunIndexingWithFileId(
      localIntId,
      faceIndexedFileIDs,
      faceMlVersion,
    );
    final shouldRunClip = _shouldRunIndexingWithFileId(
      localIntId,
      clipIndexedFileIDs,
      clipMlVersion,
    );
    final shouldRunPets =
        petEnabled &&
        _shouldRunIndexingWithFileId(
          localIntId,
          petIndexedFileIDs,
          petMlVersion,
        );
    if (!shouldRunFaces && !shouldRunClip && !shouldRunPets) {
      continue;
    }
    instructions.add(
      FileMLInstruction(
        file: enteFile,
        mode: MLMode.localGallery,
        localGalleryFileKey: localIntId,
        shouldRunFaces: shouldRunFaces,
        shouldRunClip: shouldRunClip,
        shouldRunPets: shouldRunPets,
      ),
    );
  }
  _logger.info(
    "Getting list of ${instructions.length} files to index for offline ML",
  );
  return instructions;
}

Stream<List<FileMLInstruction>> fetchEmbeddingsAndInstructions(
  int yieldSize, {
  required MLMode mode,
  required String client,
  MlRunControl? control,
  Future<void> Function()? afterRemoteBatch,
}) async* {
  if (control?.stopRequested ?? false) return;
  if (mode == MLMode.localGallery) {
    final List<FileMLInstruction> filesToIndex =
        await getLocalGalleryFilesForMlIndexing();
    final List<List<FileMLInstruction>> chunks = filesToIndex.chunks(yieldSize);
    for (final batch in chunks) {
      if (control?.stopRequested ?? false) return;
      yield batch;
    }
    return;
  }
  final mlDataDB = MLDataDB.instance;
  final List<FileMLInstruction> filesToIndex = await getFilesForMlIndexing();
  final List<List<FileMLInstruction>> chunks = filesToIndex.chunks(
    embeddingFetchLimit,
  );
  List<FileMLInstruction> batchToYield = [];

  for (final chunk in chunks) {
    if (control?.stopRequested ?? false) return;
    if (!localSettings.remoteFetchEnabled) {
      _logger.warning("remoteFetchEnabled is false, skiping embedding fetch");
      final batches = chunk.chunks(yieldSize);
      for (final batch in batches) {
        if (control?.stopRequested ?? false) return;
        yield batch;
      }
      continue;
    }
    final hydratedInstructions = await hydrateRemoteMLDataForInstructions(
      chunk,
      mlDataDB: mlDataDB,
    );
    if (control?.stopRequested ?? false) return;
    final pendingInstructions = await carryOverLocalGalleryMLData(
      hydratedInstructions,
      client: client,
      control: control,
    );
    await afterRemoteBatch?.call();
    if (control?.stopRequested ?? false) return;
    for (final instruction in pendingInstructions) {
      if (instruction.pendingML) {
        batchToYield.add(instruction);
        if (batchToYield.length == yieldSize) {
          _logger.info("queueing indexing for  $yieldSize");
          yield batchToYield;
          batchToYield = [];
        }
      }
    }
  }
  if (batchToYield.isNotEmpty && !(control?.stopRequested ?? false)) {
    _logger.info("queueing indexing for  ${batchToYield.length}");
    yield batchToYield;
  }
}

Future<RemoteMLHydrationSummary> hydrateOwnedRemoteMLData({
  required MLDataDB mlDataDB,
  MlRunControl? control,
  int? skipHydrationIfCandidateFileCountAtMost,
}) async {
  final ownedCandidates = (await _getOnlineFilesForMlIndexingCandidates(
    forOwnedRemoteHydration: true,
  )).matched;
  if (ownedCandidates.isEmpty) {
    return const RemoteMLHydrationSummary();
  }
  if (skipHydrationIfCandidateFileCountAtMost != null &&
      ownedCandidates.length <= skipHydrationIfCandidateFileCountAtMost) {
    return RemoteMLHydrationSummary(
      candidateFiles: ownedCandidates.length,
      remainingLocalMl: ownedCandidates.length,
      skippedDueToCandidateThreshold: true,
    );
  }

  int hydratedFaces = 0;
  int hydratedClips = 0;
  int remainingLocalMl = 0;
  for (
    int start = 0;
    start < ownedCandidates.length;
    start += embeddingFetchLimit
  ) {
    if (control?.stopRequested ?? false) {
      break;
    }
    final end = math.min(start + embeddingFetchLimit, ownedCandidates.length);
    final chunk = ownedCandidates.sublist(start, end);
    final facePendingBefore = chunk.where((i) => i.shouldRunFaces).length;
    final clipPendingBefore = chunk.where((i) => i.shouldRunClip).length;
    final pendingAfterHydration = await hydrateRemoteMLDataForInstructions(
      chunk,
      mlDataDB: mlDataDB,
    );
    hydratedFaces +=
        facePendingBefore - chunk.where((i) => i.shouldRunFaces).length;
    hydratedClips +=
        clipPendingBefore - chunk.where((i) => i.shouldRunClip).length;
    remainingLocalMl += pendingAfterHydration.length;
  }

  return RemoteMLHydrationSummary(
    candidateFiles: ownedCandidates.length,
    hydratedFaces: hydratedFaces,
    hydratedClips: hydratedClips,
    remainingLocalMl: remainingLocalMl,
  );
}

bool _isRecoverableMlFetchForbidden(Object error) =>
    error is rust_db.MlDbError_Forbidden;

Future<List<rust_db.HydratedFile>> _hydrate(
  Iterable<FileMLInstruction> instructions,
  MLDataDB mlDataDB,
) => mlDataDB.hydrate([
  for (final instruction in instructions)
    rust_db.HydrationRequest(
      fileId: instruction.file.uploadedFileID!,
      key: _fileKeyOrNull(instruction.file),
      faces: instruction.shouldRunFaces,
      clip: instruction.shouldRunClip,
    ),
]);

Uint8List? _fileKeyOrNull(EnteFile file) {
  try {
    return getFileKey(file);
  } catch (e) {
    _logger.warning(
      "No file key for ML hydration of ${file.uploadedFileID}",
      e,
    );
    return null;
  }
}

bool _isCollectionNotAccessible(DioException e) =>
    e.response?.statusCode == 403 &&
    e.response?.data is Map &&
    (e.response!.data as Map)['code'] == 'COLLECTION_NOT_ACCESSIBLE';

bool _isFileMissingFromAlbum(DioException e) =>
    (e.response?.statusCode == 404 || e.response?.statusCode == 410) &&
    e.response?.data is Map &&
    (e.response!.data as Map)['code'] == 'FILE_NOT_FOUND_IN_ALBUM';

Future<List<rust_db.HydratedFile>> _hydrateWithStaleFileRecovery(
  Map<int, FileMLInstruction> pendingIndex,
  MLDataDB mlDataDB,
) async {
  try {
    return await _hydrate(pendingIndex.values, mlDataDB);
  } catch (e) {
    if (!_isRecoverableMlFetchForbidden(e)) rethrow;

    await CollectionsService.instance.sync();

    final uncachedCollectionFiles = <int, List<int>>{};
    final droppedIds = <int>{};
    for (final entry in pendingIndex.entries) {
      final collectionIds = await FilesDB.instance.getAllCollectionIDsOfFile(
        entry.key,
      );
      if (collectionIds.isEmpty ||
          !collectionIds.contains(entry.value.file.collectionID)) {
        droppedIds.add(entry.key);
      }
      for (final cid in collectionIds) {
        final c = CollectionsService.instance.getCollectionByID(cid);
        if (c == null || c.isDeleted) {
          uncachedCollectionFiles.putIfAbsent(cid, () => []).add(entry.key);
        }
      }
    }

    final deadCollections = <int>{};
    final missingMappings = <(int, int)>{};
    for (final MapEntry(key: cid, value: fileIds)
        in uncachedCollectionFiles.entries) {
      for (final fileId in fileIds) {
        try {
          await collectionsGateway.getFile(collectionID: cid, fileID: fileId);
        } on DioException catch (probeError) {
          if (_isCollectionNotAccessible(probeError)) {
            deadCollections.add(cid);
            break;
          } else if (_isFileMissingFromAlbum(probeError)) {
            missingMappings.add((cid, fileId));
          } else {
            rethrow;
          }
        }
      }
    }

    for (final cid in deadCollections) {
      await FilesDB.instance.deleteCollection(cid);
    }
    for (final (cid, fileId) in missingMappings) {
      await FilesDB.instance.removeFromCollection(cid, [fileId]);
    }

    final staleFiles = <EnteFile>[];
    if (deadCollections.isNotEmpty || missingMappings.isNotEmpty) {
      for (final entry in pendingIndex.entries) {
        final remaining = await FilesDB.instance.getAllCollectionIDsOfFile(
          entry.key,
        );
        if (remaining.isEmpty) {
          droppedIds.add(entry.key);
          staleFiles.add(entry.value.file);
        } else if (deadCollections.contains(entry.value.file.collectionID) ||
            missingMappings.contains((
              entry.value.file.collectionID,
              entry.key,
            ))) {
          droppedIds.add(entry.key);
        }
      }
      Bus.instance.fire(
        LocalPhotosUpdatedEvent(
          staleFiles,
          type: EventType.deletedFromRemote,
          source: "mlStaleFileCleanup",
        ),
      );
      for (final cid in {
        ...deadCollections,
        for (final (cid, _) in missingMappings) cid,
      }) {
        Bus.instance.fire(
          CollectionUpdatedEvent(
            cid,
            const [],
            "mlStaleFileCleanup",
            type: EventType.deletedFromRemote,
          ),
        );
      }
    }

    if (droppedIds.isEmpty) rethrow;
    for (final id in droppedIds) {
      pendingIndex.remove(id);
    }
    _logger.info(
      "Pruned ${deadCollections.length} inaccessible collections "
      "(${missingMappings.length} missing mappings, ${droppedIds.length} dropped), "
      "retrying ${pendingIndex.length}",
    );
    if (pendingIndex.isEmpty) return [];
    return _hydrate(pendingIndex.values, mlDataDB);
  }
}

Future<List<FileMLInstruction>> hydrateRemoteMLDataForInstructions(
  List<FileMLInstruction> instructions, {
  required MLDataDB mlDataDB,
}) async {
  if (instructions.isEmpty) {
    return <FileMLInstruction>[];
  }
  final Map<int, FileMLInstruction> pendingIndex = {};
  for (final instruction in instructions) {
    if (instruction.isLocalGallery) {
      continue;
    }
    pendingIndex[instruction.file.uploadedFileID!] = instruction;
  }
  if (pendingIndex.isEmpty) {
    return instructions.where((instruction) => instruction.pendingML).toList();
  }
  _logger.info("fetching embeddings for ${pendingIndex.length} files");
  final hydrated = await _hydrateWithStaleFileRecovery(pendingIndex, mlDataDB);
  int found = 0;
  int absent = 0;
  int unavailable = 0;
  int unreadable = 0;
  for (final file in hydrated) {
    final instruction = pendingIndex[file.fileId];
    if (instruction == null) {
      continue;
    }
    switch (file.hydration) {
      case rust_db.Hydration_Found(
        :final storedFaces,
        :final storedClip,
        :final json,
      ):
        found++;
        instruction.remoteMLStateKnown = true;
        if (storedFaces) instruction.shouldRunFaces = false;
        if (storedClip) instruction.shouldRunClip = false;
        if (json != null) instruction.existingRemoteMLJson = json;
      case rust_db.Hydration_Absent():
        absent++;
        instruction.remoteMLStateKnown = true;
      case rust_db.Hydration_Unavailable():
        unavailable++;
        pendingIndex.remove(file.fileId);
      case rust_db.Hydration_Unreadable(:final message):
        unreadable++;
        _logger.warning(
          "Ignoring unreadable ML data for file id ${file.fileId}: $message",
        );
    }
  }
  _logger.info(
    "ML hydration: found $found, absent $absent, unavailable $unavailable, unreadable $unreadable",
  );
  return pendingIndex.values
      .where((instruction) => instruction.pendingML)
      .toList();
}

Future<String> getImagePathForML(EnteFile enteFile) async {
  String? imagePath;

  final stopwatch = Stopwatch()..start();
  File? file;
  final bool isVideo = enteFile.fileType == FileType.video;
  if (isVideo) {
    try {
      file = await getThumbnailForUploadedFile(enteFile);
    } on PlatformException catch (e, s) {
      _logger.severe(
        "Could not get thumbnail for $enteFile due to PlatformException",
        e,
        s,
      );
      throw ThumbnailRetrievalException(e.toString(), s);
    }
  } else {
    if (enteFile.fileSize != null && enteFile.fileSize! > maxFileDownloadSize) {
      throw FileTooLargeForMLException(enteFile.fileSize!);
    }
    try {
      if (Platform.isIOS) {
        originFetchTracker.record(
          localID: enteFile.localID,
          modificationTime: enteFile.modificationTime,
        );
      }
      file = await downloadAndLoadFileForMlWithDecryptionRetry(
        () => getFile(enteFile, isOrigin: true, throwOnDecryptionFailure: true),
      );
    } on RepeatedFileDecryptionError {
      rethrow;
    } catch (e, s) {
      _logger.severe("Could not get file for $enteFile", e, s);
    }
  }
  imagePath = file?.path;
  stopwatch.stop();
  _logger.info(
    "Getting file data for fileID ${enteFile.uploadedFileID} took ${stopwatch.elapsedMilliseconds} ms",
  );

  if (imagePath == null) {
    final fileIdentifier = isLocalGalleryMode
        ? "localID ${enteFile.localID}"
        : "uploadedFileID ${enteFile.uploadedFileID}";
    _logger.severe(
      "Failed to get any data for enteFile with $fileIdentifier and format ${enteFile.displayName.split('.').last} and size ${enteFile.fileSize} since its file path is null (isVideo: $isVideo)",
    );
    throw CouldNotRetrieveAnyFileData();
  }

  return imagePath;
}

bool _shouldRunIndexingWithFileId(
  int fileId,
  Map<int, int> indexedFileIds,
  int newestVersion,
) {
  return !indexedFileIds.containsKey(fileId) ||
      indexedFileIds[fileId]! < newestVersion;
}

Future<MLResult> analyzeImageRust({
  required int enteFileID,
  required String imagePath,
  required bool runFaces,
  required bool runClip,
  required bool runPets,
  required String assetsDir,
  required bool enableWebGpu,
  required bool useLiteRt,
}) async {
  try {
    await rust_ml.setMlExecutionConfig(enableWebgpu: enableWebGpu);

    final fileFormat = getExtension(imagePath);
    rust_ml.MlAnalysis analysis;
    try {
      analysis = await rust_ml.analyzeImageRust(
        req: rust_ml.AnalyzeImageRequest(
          fileId: enteFileID,
          imagePath: imagePath,
          runFaces: runFaces,
          runClip: runClip,
          runPets: runPets,
          assetsDir: assetsDir,
          useLitert: useLiteRt,
        ),
      );
    } on rust_ml.RustMlError_ModelDownloadNetwork catch (e) {
      throw ModelDownloadNetworkException(e.message);
    } on rust_ml.RustMlError_CorruptModel catch (e) {
      throw RustCorruptModelException(e.message);
    } on rust_ml.RustMlError_InvalidImage catch (e) {
      // A Rust image error is deterministic for this file. In particular, a
      // decode error may be a resource-limit rejection, so retrying it through
      // an unbounded Dart decoder can exhaust the mobile process.
      throw InvalidImageFormatException(
        "Rust image processing failed for fileID $enteFileID "
        "(format: $fileFormat); primary_error: $e",
      );
    } catch (e, s) {
      _logger.severe(
        "Rust pipeline failed (non-image) for fileID $enteFileID (format: $fileFormat)",
        e,
        s,
      );
      rethrow;
    }

    try {
      return _mlResult(analysis, enteFileID: enteFileID, runPets: runPets);
    } catch (_) {
      analysis.dispose();
      rethrow;
    }
  } catch (e, s) {
    if (e is ModelDownloadNetworkException ||
        e is RustCorruptModelException ||
        isExpectedMlSkipError(e)) {
      rethrow;
    }
    _logger.severe("Could not analyze image with Rust pipeline", e, s);
    rethrow;
  }
}

MLResult _mlResult(
  rust_ml.MlAnalysis analysis, {
  required int enteFileID,
  required bool runPets,
}) {
  final result = MLResult(
    fileId: enteFileID,
    analysis: analysis,
    facesRan: analysis.facesRan(),
    clipRan: analysis.clipRan(),
    remoteFlags:
        mlIndexFlagRuntimeRust |
        (analysis.usedCoreml() ? mlIndexFlagCoreML : 0) |
        (analysis.usedWebgpu() ? mlIndexFlagWebGPU : 0) |
        (analysis.usedLitert() ? mlIndexFlagLiteRT : 0),
  );

  if (runPets) {
    final petFaces = analysis.petFaces();
    if (petFaces != null) {
      result.petFaces = petFaces
          .map((face) {
            final detection = FaceDetectionRelative(
              score: face.detection.score,
              box: face.detection.boxXyxy.toList(growable: false),
              allKeypoints: face.detection.keypoints
                  .map((point) => point.toList(growable: false))
                  .toList(growable: false),
            );
            final alignment = AlignmentResult(
              // Rust already aligned pet faces; no Dart matrix is needed.
              affineMatrix: const [],
              center: face.alignment.center.toList(growable: false),
              size: face.alignment.cropSize,
              rotation: face.alignment.angle,
            );
            return PetFaceResult(
              fileId: enteFileID,
              petFaceId: face.petFaceId,
              detection: detection,
              alignment: alignment,
              species: face.species,
              embedding: Embedding.from(face.faceEmbedding),
            );
          })
          .toList(growable: false);
    }

    final petBodies = analysis.petBodies();
    if (petBodies != null) {
      result.petBodies = petBodies
          .map((body) {
            return PetBodyResult(
              boxXyxy: body.boxXyxy.toList(growable: false),
              score: body.score,
              cocoClass: body.cocoClass,
              petBodyId: body.petBodyId,
              embedding: Embedding.from(body.bodyEmbedding),
            );
          })
          .toList(growable: false);
    }
  }

  return result;
}

bool isExpectedMlSkipError(Object error) {
  return error is RepeatedFileDecryptionError ||
      error is ThumbnailRetrievalException ||
      error is InvalidImageFormatException ||
      error is FileTooLargeForMLException;
}

String formatExpectedMlSkipReasonForLogs(Object error) {
  return switch (error) {
    RepeatedFileDecryptionError() =>
      "origin decryption failed after three retries with identical ciphertext",
    InvalidImageFormatException() => "image decode failed",
    ThumbnailRetrievalException() => "thumbnail retrieval failed",
    FileTooLargeForMLException() => "file is too large for mobile indexing",
    _ => error.toString().split('\n').first.trim(),
  };
}
