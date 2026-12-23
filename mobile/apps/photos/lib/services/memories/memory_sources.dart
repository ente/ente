import "package:collection/collection.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/memories_db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/metadata/common_keys.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/filter/db_filters.dart";
import "package:photos/services/search_service.dart";
import "package:photos/src/rust/api/memories_api.dart" as rust;

MemoriesDB get memoriesDB =>
    isLocalGalleryMode ? MemoriesDB.localGalleryInstance : MemoriesDB.instance;

/// Whether the user's settings allow [file] to appear in memories. Photos owned
/// by someone else are left out when shared photos are turned off.
bool isAllowedInMemories(EnteFile file) =>
    isLocalGalleryMode ||
    localSettings.includeSharedPhotosInMemories ||
    file.isOwner;

Future<Map<int, EnteFile>> getFilesAndMapForMemories({
  bool useGeneratedIds = false,
  bool requireLocalId = false,
  bool useLocalIntIds = false,
  List<int>? uploadedFileIDs,
  bool excludeScreenshots = false,
}) async {
  final uploadRows = uploadedFileIDs == null
      ? null
      : await FilesDB.instance.getAllRowsForUploadedFileIDs(uploadedFileIDs);
  final sourceFiles = uploadRows == null
      ? await SearchService.instance.getAllFilesForSearch()
      : await applyDBFilters(
          uploadRows.sorted(_galleryOrder),
          DBFilterOptions(dedupeUploadID: true),
        );
  final skippedCollectionIDs = {
    ...CollectionsService.instance.archivedOrHiddenCollectionIds(),
    if (excludeScreenshots) ..._screenshotCollectionIDs(),
  };
  final screenshotFolders = excludeScreenshots
      ? _screenshotNames(sourceFiles.map((file) => file.deviceFolder))
      : const <String>{};
  final excludedUploadFileIDs = <int>{};
  if (skippedCollectionIDs.isNotEmpty) {
    final filesInSkippedCollections = uploadRows == null
        ? await FilesDB.instance.getAllFilesFromCollections(
            skippedCollectionIDs,
          )
        : uploadRows.where(
            (file) => skippedCollectionIDs.contains(file.collectionID),
          );
    for (final skippedFile in filesInSkippedCollections) {
      final skippedUploadID = skippedFile.uploadedFileID;
      if (skippedUploadID != null && skippedUploadID != -1) {
        excludedUploadFileIDs.add(skippedUploadID);
      }
    }
  }
  final candidateFiles = <EnteFile>[];
  for (final file in sourceFiles) {
    final localId = file.localID;
    final hasLocalId = localId != null && localId.isNotEmpty;
    if (requireLocalId && !hasLocalId) {
      continue;
    }
    final hasId = useLocalIntIds
        ? hasLocalId
        : useGeneratedIds
        ? file.generatedID != null &&
              (file.uploadedFileID != null || hasLocalId)
        : file.uploadedFileID != null;
    if (hasId && file.creationTime != null) {
      if (excludedUploadFileIDs.contains(file.uploadedFileID)) {
        continue;
      }
      if (file.magicMetadata.visibility == archiveVisibility ||
          file.magicMetadata.visibility == hiddenVisibility) {
        continue;
      }
      if (screenshotFolders.contains(file.deviceFolder)) {
        continue;
      }
      final collectionID = file.collectionID;
      if (collectionID != null && skippedCollectionIDs.contains(collectionID)) {
        continue;
      }
      candidateFiles.add(file);
    }
  }
  final Map<String, int> localIdToIntId = useLocalIntIds
      ? await OfflineFilesDB.instance.ensureLocalIntIds(
          candidateFiles
              .map((file) => file.localID)
              .whereType<String>()
              .where((id) => id.isNotEmpty),
        )
      : <String, int>{};
  final allFileIdsToFile = <int, EnteFile>{};
  for (final file in candidateFiles) {
    final localIntId = useLocalIntIds ? localIdToIntId[file.localID] : null;
    final mappedFile = localIntId != null
        ? (file.copyWith(generatedID: localIntId)
            ..localDateTime = file.localDateTime)
        : file;
    final key = useLocalIntIds
        ? localIntId
        : useGeneratedIds
        ? mappedFile.generatedID
        : mappedFile.uploadedFileID;
    if (key != null) {
      allFileIdsToFile[key] = mappedFile;
    }
  }
  return allFileIdsToFile;
}

int _galleryOrder(EnteFile a, EnteFile b) {
  final byTime = (b.localDateTime ?? b.creationTime ?? 0).compareTo(
    a.localDateTime ?? a.creationTime ?? 0,
  );
  if (byTime != 0) return byTime;
  final byModification = (b.modificationTime ?? 0).compareTo(
    a.modificationTime ?? 0,
  );
  if (byModification != 0) return byModification;
  return (b.generatedID ?? 0).compareTo(a.generatedID ?? 0);
}

bool isJunkAlbumName(String? name) =>
    name != null && rust.isJunkAlbumName(name: name.toLowerCase());

Set<String> _screenshotNames(Iterable<String?> names) => {
  for (final name in names.nonNulls.toSet())
    if (rust.isScreenshotName(name: name)) name,
};

Set<int> _screenshotCollectionIDs() {
  if (isLocalGalleryMode) {
    return <int>{};
  }
  return {
    for (final collection in CollectionsService.instance.getCollectionsForUI(
      includedShared: true,
    ))
      if (rust.isScreenshotName(name: collection.displayName)) collection.id,
  };
}

Future<Set<int>> getCollectionIDsToExclude() async {
  if (isLocalGalleryMode) {
    return <int>{};
  }
  final collections = CollectionsService.instance.getCollectionsForUI();

  final excludedCollectionIDs = Set<int>.from(
    CollectionsService.instance.archivedOrHiddenCollectionIds(),
  );
  for (final collection in collections) {
    if (isJunkAlbumName(collection.displayName)) {
      excludedCollectionIDs.add(collection.id);
    }
  }

  return excludedCollectionIDs;
}
