import "package:photos/core/configuration.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/services/filter/collection_ignore.dart";
import "package:photos/services/filter/dedupe_by_upload_id.dart";
import "package:photos/services/filter/filter.dart";
import "package:photos/services/filter/only_uploaded_files_filter.dart";
import "package:photos/services/filter/shared.dart";
import "package:photos/services/filter/upload_ignore.dart";
import "package:photos/services/ignored_files_service.dart";

class DBFilterOptions {
  Set<int>? ignoredCollectionIDs;
  bool dedupeUploadID;
  bool hideIgnoredForUpload;
  bool ignoreSavedFiles;
  bool onlyUploadedFiles;

  bool ignoreSharedItems = false;

  DBFilterOptions({
    this.ignoredCollectionIDs,
    this.hideIgnoredForUpload = false,
    this.dedupeUploadID = true,
    this.ignoreSavedFiles = false,
    this.onlyUploadedFiles = false,
    this.ignoreSharedItems = false,
  });

  static DBFilterOptions dedupeOption = DBFilterOptions(dedupeUploadID: true);
}

Future<List<EnteFile>> applyDBFilters(
  List<EnteFile> files,
  DBFilterOptions? options,
) async {
  if (options == null) {
    return files;
  }
  return (await DBFilter.resolve(options)).apply(files);
}

class DBFilter {
  final DBFilterOptions options;
  final Map<String, String> idToIgnoreReason;
  final int userID;

  DBFilter._(this.options, this.idToIgnoreReason, this.userID);

  static Future<DBFilter> resolve(DBFilterOptions options) async => DBFilter._(
    options,
    options.hideIgnoredForUpload
        ? await IgnoredFilesService.instance.idToIgnoreReasonMap
        : const {},
    Configuration.instance.getUserID() ?? 0,
  );

  List<EnteFile> apply(List<EnteFile> files) {
    final List<Filter> filters = [];
    if (options.ignoreSharedItems) {
      filters.add(SkipSharedFileFilter(userID));
    }
    if (idToIgnoreReason.isNotEmpty) {
      filters.add(UploadIgnoreFilter(idToIgnoreReason));
    }
    if (options.dedupeUploadID) {
      filters.add(DedupeUploadIDFilter());
    }

    if ((options.ignoredCollectionIDs ?? <int>{}).isNotEmpty ||
        options.ignoreSavedFiles) {
      final collectionIgnoreFilter = CollectionsAndSavedFileFilter(
        options.ignoredCollectionIDs ?? <int>{},
        userID,
        files,
        options.ignoreSavedFiles,
      );
      filters.add(collectionIgnoreFilter);
    }

    if (options.onlyUploadedFiles) {
      filters.add(OnlyUploadedFilesFilter());
    }

    final List<EnteFile> filterFiles = [];
    for (final file in files) {
      if (filters.every((f) => f.filter(file))) {
        filterFiles.add(file);
      }
    }
    if (options.dedupeUploadID) {
      return _hidePendingLocalDuplicates(filterFiles);
    }
    return filterFiles;
  }
}

List<EnteFile> _hidePendingLocalDuplicates(List<EnteFile> files) {
  final uploadedLocalIDs = {
    for (final file in files)
      if (file.isUploaded && file.localID != null) file.localID!,
  };
  final seenPendingLocalIDs = <String>{};
  return files.where((file) {
    final localID = file.localID;
    if (file.isUploaded || localID == null) return true;
    return !uploadedLocalIDs.contains(localID) &&
        seenPendingLocalIDs.add(localID);
  }).toList();
}
