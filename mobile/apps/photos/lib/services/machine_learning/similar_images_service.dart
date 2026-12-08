import "dart:io" show File;

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:flutter/foundation.dart" show kDebugMode;
import "package:flutter_rust_bridge/flutter_rust_bridge.dart" show Int64List;
import 'package:logging/logging.dart';
import "package:path_provider/path_provider.dart";
import "package:photos/db/ml/clip_vector_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/similar_files.dart";
import "package:photos/services/favorites_service.dart";
import "package:photos/services/search_service.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/utils/cache_util.dart";

class SimilarImagesService {
  static const double closeDistanceThreshold = 0.001;
  static const double _groupedClipEmbeddingLossRefreshRatio = 0.05;

  final _logger = Logger("SimilarImagesService");

  SimilarImagesService._privateConstructor();
  static final SimilarImagesService instance =
      SimilarImagesService._privateConstructor();

  Future<List<SimilarFiles>> getSimilarFiles(
    double distanceThreshold, {
    bool exact = false,
    bool forceRefresh = false,
  }) async {
    try {
      final now = DateTime.now();
      final List<SimilarFiles> result = await _getSimilarFiles(
        distanceThreshold,
        exact,
        forceRefresh,
      );
      final duration = DateTime.now().difference(now);
      _logger.info(
        "Found ${result.length} similar files in ${duration.inSeconds} seconds for threshold $distanceThreshold and exact $exact",
      );
      return result;
    } catch (e, s) {
      _logger.severe("failed to get similar files", e, s);
      rethrow;
    }
  }

  Future<List<SimilarFiles>> _getSimilarFiles(
    double distanceThreshold,
    bool exact,
    bool forceRefresh,
  ) async {
    final w = (kDebugMode ? EnteWatch('getSimilarFiles') : null)?..start();
    final mlDataDB = MLDataDB.instance;
    _logger.info("Checking migration and filling clip vector DB");
    await mlDataDB.checkMigrateFillClipVectorDB();
    w?.log("checkMigrateFillClipVectorDB");

    final Map<int, int> clipIndexedFiles = await mlDataDB
        .clipIndexedFileWithVersion();
    final Set<int> clipIndexedFileIDs = clipIndexedFiles.keys.toSet();
    w?.log("getClipIndexedFiles");

    final allFiles = Set<EnteFile>.from(
      await SearchService.instance.getAllFilesForSearch(),
    );
    final allFileIdsToFile = <int, EnteFile>{};
    final candidates = <rust.Candidate>[];
    for (final file in allFiles) {
      if (file.uploadedFileID != null &&
          file.isOwner &&
          !file.isVideo &&
          clipIndexedFileIDs.contains(file.uploadedFileID!)) {
        allFileIdsToFile[file.uploadedFileID!] = file;
        candidates.add(
          rust.Candidate(
            fileId: file.uploadedFileID!,
            createdAtMicros: file.creationTime ?? 0,
          ),
        );
      }
    }
    w?.log("getAllFilesForSearch");

    if (forceRefresh) {
      return _performFullSearch(
        candidates,
        allFileIdsToFile,
        distanceThreshold,
        exact,
      );
    }

    final SimilarFilesCache? cachedData = await _readCachedSimilarFiles();
    if (cachedData == null) {
      _logger.warning("No cached similar files found");
    } else {
      _logger.info(
        "Cached similar files found with ${cachedData.similarFilesJsonStringList.length} groups",
      );
    }

    bool needsFullRefresh = false;
    if (cachedData != null) {
      final Set<int> cachedFileIDs = cachedData.allCheckedFileIDs;
      final currentFileIDs = allFileIdsToFile.keys.toSet();

      if (cachedData.version != SimilarFilesCache.currentVersion ||
          cachedData.distanceThreshold != distanceThreshold ||
          cachedData.exact != exact) {
        needsFullRefresh = true;
      }

      if (currentFileIDs.length < 1000) {
        needsFullRefresh = true;
      }

      if (DateTime.fromMillisecondsSinceEpoch(
        cachedData.cachedTime,
      ).isBefore(DateTime.now().subtract(const Duration(days: 30)))) {
        needsFullRefresh = true;
      }

      if (!needsFullRefresh) {
        final newFileIDs = currentFileIDs.difference(cachedFileIDs);
        if (newFileIDs.length > currentFileIDs.length * 0.2) {
          needsFullRefresh = true;
        }
      }

      if (!needsFullRefresh) {
        final Set<int> cacheGroupedFileIDs = await cachedData
            .getGroupedFileIDs();
        final deletedFromGroups = cacheGroupedFileIDs.intersection(
          cachedFileIDs.difference(currentFileIDs),
        );
        final totalInGroups = cacheGroupedFileIDs.length;
        if (totalInGroups > 0 &&
            deletedFromGroups.length > totalInGroups * 0.2) {
          needsFullRefresh = true;
        }

        if (!needsFullRefresh && totalInGroups > 0) {
          final groupedFilesWithoutClipEmbeddings = cacheGroupedFileIDs
              .difference(clipIndexedFileIDs);
          if (groupedFilesWithoutClipEmbeddings.length >
              totalInGroups * _groupedClipEmbeddingLossRefreshRatio) {
            _logger.info(
              "Refreshing similar images cache because ${groupedFilesWithoutClipEmbeddings.length} of $totalInGroups grouped files no longer have CLIP embeddings",
            );
            needsFullRefresh = true;
          }
        }
      }
    }

    if (cachedData == null || needsFullRefresh) {
      return _performFullSearch(
        candidates,
        allFileIdsToFile,
        distanceThreshold,
        exact,
      );
    } else {
      return await _performIncrementalUpdate(
        cachedData,
        candidates,
        allFileIdsToFile,
        distanceThreshold,
        exact,
      );
    }
  }

  Future<List<SimilarFiles>> _performIncrementalUpdate(
    SimilarFilesCache cachedData,
    List<rust.Candidate> candidates,
    Map<int, EnteFile> allFileIdsToFile,
    double distanceThreshold,
    bool exact,
  ) async {
    _logger.info("Performing incremental update for similar files");
    final cachedFileIDs = cachedData.allCheckedFileIDs;
    final currentFileIDsSet = allFileIdsToFile.keys.toSet();
    if (_closeGroupLostFile(cachedData, currentFileIDsSet)) {
      return _performFullSearch(
        candidates,
        allFileIdsToFile,
        distanceThreshold,
        exact,
      );
    }
    final existingGroups = await cachedData.similarFilesList();
    final deletedFiles = cachedFileIDs.difference(currentFileIDsSet);

    if (deletedFiles.isNotEmpty) {
      for (final group in existingGroups) {
        final filesInGroupToDelete = [];
        for (final fileInGroup in group.files) {
          if (deletedFiles.contains(fileInGroup.uploadedFileID ?? -1)) {
            filesInGroupToDelete.add(fileInGroup);
          }
        }
        for (final fileToDelete in filesInGroupToDelete) {
          group.removeFile(fileToDelete);
        }
      }
    }
    existingGroups.removeWhere((group) => group.length <= 1);

    final newFileIDs = currentFileIDsSet.difference(cachedFileIDs);
    if (newFileIDs.isEmpty) {
      if (deletedFiles.isNotEmpty) {
        await _cacheSimilarFiles(
          existingGroups,
          currentFileIDsSet,
          distanceThreshold,
          exact,
          cachedData.cachedTime,
        );
      }
      return existingGroups;
    }

    final extended = await ClipVectorDB.instance.extendSimilarGroups(
      candidates,
      groups: [
        for (final group in existingGroups)
          rust.Group(
            fileIds: Int64List.fromList(group.fileIds.toList()),
            furthestDistance: group.furthestDistance,
          ),
      ],
      checkedFileIDs: cachedFileIDs,
      maxDistance: distanceThreshold,
      exact: exact,
    );
    final groups = _similarFiles(extended.groups, allFileIdsToFile);
    await _cacheSimilarFiles(
      groups,
      currentFileIDsSet,
      distanceThreshold,
      exact,
      extended.regrouped
          ? DateTime.now().millisecondsSinceEpoch
          : cachedData.cachedTime,
    );
    return groups;
  }

  bool _closeGroupLostFile(
    SimilarFilesCache cachedData,
    Set<int> currentFileIDs,
  ) {
    return cachedData
        .fileIDGroupsWithin(closeDistanceThreshold)
        .any(
          (fileIDs) =>
              fileIDs.any(currentFileIDs.contains) &&
              !currentFileIDs.containsAll(fileIDs),
        );
  }

  Future<List<SimilarFiles>> _performFullSearch(
    List<rust.Candidate> candidates,
    Map<int, EnteFile> allFileIdsToFile,
    double distanceThreshold,
    bool exact,
  ) async {
    _logger.info("Performing full search for similar files");
    final w = (kDebugMode ? EnteWatch('getSimilarFiles') : null)?..start();
    final groups = await ClipVectorDB.instance.similarGroups(
      candidates,
      maxDistance: distanceThreshold,
      exact: exact,
    );
    w?.log("similarGroups");

    final allSimilarFiles = _similarFiles(groups, allFileIdsToFile);
    await _cacheSimilarFiles(
      allSimilarFiles,
      allFileIdsToFile.keys.toSet(),
      distanceThreshold,
      exact,
      DateTime.now().millisecondsSinceEpoch,
    );
    return allSimilarFiles;
  }

  List<SimilarFiles> _similarFiles(
    List<rust.Group> groups,
    Map<int, EnteFile> allFileIdsToFile,
  ) {
    return [
      for (final group in groups)
        SimilarFiles(
          _sortGroupFiles([
            for (final fileID in group.fileIds.inner) ?allFileIdsToFile[fileID],
          ]),
          group.furthestDistance,
        ),
    ];
  }

  List<EnteFile> _sortGroupFiles(List<EnteFile> files) {
    return files..sort((a, b) {
      if (FavoritesService.instance.isFavoriteCache(a)) {
        return -1;
      } else if (FavoritesService.instance.isFavoriteCache(b)) {
        return 1;
      }
      final sizeComparison = (b.fileSize ?? 0).compareTo(a.fileSize ?? 0);
      if (sizeComparison != 0) return sizeComparison;
      return a.displayName.compareTo(b.displayName);
    });
  }

  Future<String> _getCachePath() async {
    return (await getApplicationSupportDirectory()).path +
        "/cache/similar_images_cache";
  }

  Future<void> _cacheSimilarFiles(
    List<SimilarFiles> similarGroups,
    Set<int> allCheckedFileIDs,
    double distanceThreshold,
    bool exact,
    int cachedTimeOfOriginalComputation,
  ) async {
    final cachePath = await _getCachePath();
    final similarGroupsJsonStringList = similarGroups
        .map((group) => group.toJsonString())
        .toList();
    final cacheObject = SimilarFilesCache(
      similarFilesJsonStringList: similarGroupsJsonStringList,
      allCheckedFileIDs: allCheckedFileIDs,
      distanceThreshold: distanceThreshold,
      exact: exact,
      cachedTime: cachedTimeOfOriginalComputation,
    );
    await writeToJsonFile<SimilarFilesCache>(
      cachePath,
      cacheObject,
      SimilarFilesCache.encodeToJsonString,
    );
  }

  Future<SimilarFilesCache?> _readCachedSimilarFiles() async {
    _logger.info("Reading similar files cache result from disk");
    final cache = decodeJsonFile<SimilarFilesCache>(
      await _getCachePath(),
      SimilarFilesCache.decodeFromJsonString,
    );
    return cache;
  }

  Future<void> clearCache() async {
    try {
      final cachePath = await _getCachePath();
      final file = File(cachePath);
      if (await file.exists()) {
        await file.delete();
        _logger.info("Cleared similar files cache at $cachePath");
      }
    } catch (e, s) {
      _logger.severe("Error clearing similar files cache", e, s);
      rethrow;
    }
  }
}
