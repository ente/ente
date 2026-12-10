import "dart:async";

import "package:collection/collection.dart";
import "package:logging/logging.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/core/user_config.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/photo_review_db.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/force_reload_home_gallery_event.dart";
import "package:photos/events/photo_review_updated_event.dart";
import "package:photos/events/user_logged_out_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/models/photo_review/photo_review_models.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/filter/db_filters.dart";
import "package:photos/services/ignored_files_service.dart";

class PhotoReviewService {
  PhotoReviewService._privateConstructor() {
    Bus.instance.on<FilesUpdatedEvent>().listen((_) => _overviewFuture = null);
    Bus.instance.on<ForceReloadHomeGalleryEvent>().listen(
      (_) => _overviewFuture = null,
    );
    Bus.instance.on<UserLoggedOutEvent>().listen((_) => _overviewFuture = null);
  }

  static final PhotoReviewService instance =
      PhotoReviewService._privateConstructor();

  static final _logger = Logger("PhotoReviewService");

  final PhotoReviewDB _db = PhotoReviewDB.instance;
  Future<ReviewOverview>? _overviewFuture;
  (int, bool)? _overviewScope;
  Set<int> _overviewIgnoredCollections = {};
  Set<String> _overviewIgnoredFiles = {};

  static String fileKey(EnteFile file) {
    if (file.uploadedFileID != null) return "u:${file.uploadedFileID}";
    if (file.localID != null) return "l:${file.localID}";
    return "g:${file.generatedID}";
  }

  Future<ReviewOverview> loadOverview() async {
    final ignoredFiles =
        (await IgnoredFilesService.instance.idToIgnoreReasonMap).keys.toSet();
    final scope = (
      Configuration.instance.getUserIDV2(),
      backupPreferenceService.hasSelectedAllFoldersForBackup ||
          isLocalGalleryMode,
    );
    final ignoredCollections = CollectionsService.instance
        .archivedOrHiddenCollectionIds();
    if (_overviewScope != scope ||
        !const SetEquality<int>().equals(
          _overviewIgnoredCollections,
          ignoredCollections,
        ) ||
        !const SetEquality<String>().equals(
          _overviewIgnoredFiles,
          ignoredFiles,
        )) {
      _overviewFuture = null;
      _overviewScope = scope;
      _overviewIgnoredCollections = ignoredCollections;
      _overviewIgnoredFiles = ignoredFiles;
    }
    final cached = _overviewFuture;
    if (cached != null) return cached;
    final future = _loadOverview();
    _overviewFuture = future;
    try {
      return await future;
    } catch (_) {
      if (identical(_overviewFuture, future)) _overviewFuture = null;
      rethrow;
    }
  }

  Future<ReviewOverview> _loadOverview() async {
    final files = await _loadFiles(galleryLoadStartTime, galleryLoadEndTime);
    final decisions = await _db.getAllDecisions();
    final months = await _db.getMonthRecords();
    final index = await _reconcileDecisions(
      files,
      ReviewDecisionIndex(decisions),
      loadAllDecisions: decisions.length <= files.length,
    );
    return buildOverview(files, index.records.toList(), months);
  }

  Future<ReviewMonthData> loadMonth(ReviewMonthKey key) async {
    final data = await _loadMonthFilesAndDecisions(key);
    final files = data.files;
    final index = data.index;
    final decisions = <String, ReviewDecision>{};
    final undoable = <(EnteFile, ReviewDecisionRecord)>[];
    for (final file in files) {
      final record = index.lookup(file);
      if (record == null || record.decision == ReviewDecision.deleted) {
        continue;
      }
      decisions[fileKey(file)] = record.decision;
      undoable.add((file, record));
    }
    undoable.sort((a, b) => a.$2.updatedAt.compareTo(b.$2.updatedAt));
    return ReviewMonthData(
      files: files,
      decisions: decisions,
      history: [for (final (file, record) in undoable) (file, record.decision)],
      record: await _db.getMonthRecord(key.key),
    );
  }

  Future<ReviewMonthSummary?> loadMonthSummary(ReviewMonthKey key) async {
    final data = await _loadMonthFilesAndDecisions(key);
    final record = await _db.getMonthRecord(key.key);
    return buildOverview(data.files, data.index.records.toList(), {
      key.key: ?record,
    }).months.firstOrNull;
  }

  Future<void> recordDecision(
    EnteFile file,
    ReviewMonthKey month,
    ReviewDecision decision,
  ) async {
    final now = _now();
    await _db.saveDecisions(
      [_recordFor(file, month, decision, now)],
      month.key,
      now,
    );
    _notifyUpdated([month]);
  }

  Future<void> removeDecision(EnteFile file, ReviewMonthKey month) async {
    await _db.deleteDecision(
      fileKey(file),
      month.key,
      _now(),
      generatedID: file.generatedID,
      uploadedFileID: file.uploadedFileID,
    );
    _notifyUpdated([month]);
  }

  Future<void> recordDeletion(
    ReviewMonthKey month, {
    required List<EnteFile> removed,
    required List<EnteFile> kept,
  }) async {
    final now = _now();
    final freedBytes = removed
        .followedBy(kept)
        .fold<int>(0, (sum, file) => sum + (file.fileSize ?? 0));
    await _db.recordDeletion(
      [
        for (final file in removed)
          _recordFor(file, month, ReviewDecision.deleted, now),
        for (final file in kept)
          _recordFor(file, month, ReviewDecision.keep, now),
      ],
      month.key,
      freedBytes,
      now,
    );
    _notifyUpdated([month]);
  }

  Future<void> markMonthsReviewed(Iterable<ReviewMonthKey> months) async {
    final monthKeys = months.toList();
    await _db.markMonthsReviewed(
      monthKeys.map((month) => month.key).toList(),
      _now(),
    );
    _notifyUpdated(monthKeys);
  }

  Future<void> unmarkMonthReviewed(ReviewMonthKey month) async {
    await _db.unmarkMonthReviewed(month.key, _now());
    _notifyUpdated([month]);
  }

  Future<void> resetMonths(Iterable<ReviewMonthKey> months) async {
    final monthKeys = months.toList();
    await _db.resetMonths(monthKeys.map((month) => month.key).toList());
    _notifyUpdated(monthKeys);
  }

  static ReviewOverview buildOverview(
    List<EnteFile> files,
    List<ReviewDecisionRecord> decisions,
    Map<String, ReviewMonthRecord> monthRecords,
  ) {
    final index = ReviewDecisionIndex(decisions);
    final buckets = <ReviewMonthKey, _ReviewMonthAccumulator>{};
    for (final file in files) {
      final creationTime = file.creationTime;
      if (creationTime == null) continue;
      final key = ReviewMonthKey.fromCreationTime(creationTime);
      final bucket = buckets[key] ??= _ReviewMonthAccumulator(file);
      bucket.totalCount++;
      final record = index.lookup(file);
      if (record == null || record.decision == ReviewDecision.deleted) {
        continue;
      }
      bucket.decidedCount++;
      if (record.decision == ReviewDecision.queued) bucket.queuedCount++;
    }
    final summaries = <ReviewMonthSummary>[];
    for (final entry in buckets.entries) {
      final record = monthRecords[entry.key.key];
      summaries.add(
        ReviewMonthSummary(
          key: entry.key,
          cover: entry.value.cover,
          totalCount: entry.value.totalCount,
          decidedCount: entry.value.decidedCount,
          queuedCount: entry.value.queuedCount,
          markedReviewed: record?.markedReviewed ?? false,
          lastReviewedAt: record?.updatedAt ?? 0,
        ),
      );
    }
    return buildOverviewFromMonths(summaries);
  }

  static ReviewOverview buildOverviewFromMonths(
    Iterable<ReviewMonthSummary> months,
  ) {
    final summaries = months.toList()..sort((a, b) => a.key.compareTo(b.key));
    final byYear = groupBy(summaries, (month) => month.key.year);
    final years = [
      for (final year in byYear.keys.toList()..sort())
        ReviewYearSummary(year: year, months: byYear[year]!),
    ];
    return ReviewOverview(years: years, bannerMonths: _bannerMonths(summaries));
  }

  static List<ReviewMonthSummary> _bannerMonths(
    List<ReviewMonthSummary> months,
  ) {
    final inProgress =
        months
            .where((month) => month.state == ReviewMonthState.inProgress)
            .toList()
          ..sort((a, b) => b.lastReviewedAt.compareTo(a.lastReviewedAt));
    final untouched = months.lastWhereOrNull(
      (month) => month.state == ReviewMonthState.normal,
    );
    return [...inProgress, ?untouched];
  }

  static ReviewMonthKey? nextMonthToReview(
    ReviewOverview overview,
    ReviewMonthKey after,
  ) {
    final months = overview.months.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    for (final month in months) {
      if (month.key.compareTo(after) > 0 && !month.isCompleted) {
        return month.key;
      }
    }
    return null;
  }

  Future<({List<EnteFile> files, ReviewDecisionIndex index})>
  _loadMonthFilesAndDecisions(ReviewMonthKey key) async {
    final files = await _loadFiles(key.startMicros, key.endMicros);
    final index = await _reconcileDecisions(
      files,
      ReviewDecisionIndex(
        await _db.getDecisionsForFiles(
          files.map(fileKey).toList(),
          [for (final file in files) ?file.localID],
          generatedIDs: [for (final file in files) ?file.generatedID],
        ),
      ),
    );
    return (files: files, index: index);
  }

  Future<List<EnteFile>> _loadFiles(int startMicros, int endMicros) async {
    final ownerID = Configuration.instance.getUserIDV2();
    final filterOptions = DBFilterOptions(
      hideIgnoredForUpload: true,
      dedupeUploadID: true,
      ignoredCollectionIDs: CollectionsService.instance
          .archivedOrHiddenCollectionIds(),
      ignoreSavedFiles: true,
      ignoreSharedItems: true,
    );
    final includeLocalOnly =
        backupPreferenceService.hasSelectedAllFoldersForBackup ||
        isLocalGalleryMode;
    final FileLoadResult result;
    if (includeLocalOnly) {
      result = await FilesDB.instance.getAllLocalAndUploadedFiles(
        startMicros,
        endMicros,
        ownerID,
        filterOptions: filterOptions,
        localDateTimeOrder: false,
      );
    } else {
      result = await FilesDB.instance.getAllPendingOrUploadedFiles(
        startMicros,
        endMicros,
        ownerID,
        filterOptions: filterOptions,
        localDateTimeOrder: false,
      );
    }
    _logger.info(
      "Loaded ${result.files.length} files for review in [$startMicros, $endMicros]",
    );
    return result.files;
  }

  Future<ReviewDecisionIndex> _reconcileDecisions(
    List<EnteFile> files,
    ReviewDecisionIndex index, {
    bool loadAllDecisions = false,
  }) async {
    final updated = <String, ReviewDecisionRecord>{};
    for (final file in files) {
      final record = index.lookup(file);
      final creationTime = file.creationTime;
      if (record == null || creationTime == null) continue;
      final key = fileKey(file);
      final monthKey = ReviewMonthKey.fromCreationTime(creationTime).key;
      if (record.fileKey == key && record.monthKey == monthKey) {
        continue;
      }
      updated[record.fileKey] = ReviewDecisionRecord(
        fileKey: key,
        uploadedFileID: file.uploadedFileID,
        generatedID: record.generatedID ?? file.generatedID,
        localID: file.localID,
        monthKey: monthKey,
        decision: record.decision,
        updatedAt: record.updatedAt,
      );
    }
    if (updated.isEmpty) return index;
    await _db.rekeyDecisions(updated);
    if (loadAllDecisions) {
      return ReviewDecisionIndex(await _db.getAllDecisions());
    }
    return ReviewDecisionIndex(
      await _db.getDecisionsForFiles(
        files.map(fileKey).toList(),
        [for (final file in files) ?file.localID],
        generatedIDs: [for (final file in files) ?file.generatedID],
      ),
    );
  }

  void _notifyUpdated(Iterable<ReviewMonthKey> monthKeys) {
    _overviewFuture = null;
    Bus.instance.fire(PhotoReviewUpdatedEvent(monthKeys));
  }

  ReviewDecisionRecord _recordFor(
    EnteFile file,
    ReviewMonthKey month,
    ReviewDecision decision,
    int updatedAt,
  ) {
    return ReviewDecisionRecord(
      fileKey: fileKey(file),
      uploadedFileID: file.uploadedFileID,
      generatedID: file.generatedID,
      localID: file.localID,
      monthKey: month.key,
      decision: decision,
      updatedAt: updatedAt,
    );
  }

  static int _now() => DateTime.now().microsecondsSinceEpoch;
}

class _ReviewMonthAccumulator {
  _ReviewMonthAccumulator(this.cover);

  final EnteFile cover;
  int totalCount = 0;
  int decidedCount = 0;
  int queuedCount = 0;
}

class ReviewDecisionIndex {
  ReviewDecisionIndex(List<ReviewDecisionRecord> records) {
    for (final record in records) {
      _byFileKey[record.fileKey] = record;
      if (record.uploadedFileID != null) continue;
      final localID = record.localID;
      if (localID != null) _byLocalID[localID] = record;
      final generatedID = record.generatedID;
      if (generatedID != null) _byGeneratedID[generatedID] = record;
    }
  }

  final Map<String, ReviewDecisionRecord> _byFileKey = {};
  final Map<String, ReviewDecisionRecord> _byLocalID = {};
  final Map<int, ReviewDecisionRecord> _byGeneratedID = {};

  Iterable<ReviewDecisionRecord> get records => _byFileKey.values;

  ReviewDecisionRecord? lookup(EnteFile file) {
    final direct = _byFileKey[PhotoReviewService.fileKey(file)];
    if (direct != null) return direct;
    if (file.isUploaded) return _byGeneratedID[file.generatedID];
    return _byLocalID[file.localID] ?? _byGeneratedID[file.generatedID];
  }
}
