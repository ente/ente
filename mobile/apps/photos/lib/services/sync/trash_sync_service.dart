import 'dart:async';
import "dart:convert";
import 'dart:io';
import "dart:math";

import "package:ente_crypto/ente_crypto.dart";
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:logging/logging.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/core/event_bus.dart';
import "package:photos/db/files_db.dart";
import 'package:photos/db/trash_db.dart';
import 'package:photos/events/collection_updated_event.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/force_reload_trash_page_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/trash_updated_event.dart';
import 'package:photos/gateways/trash/models/trash_item_request.dart';
import "package:photos/gateways/trash/trash_gateway.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/trash_file.dart';
import 'package:photos/models/ignored_file.dart';
import "package:photos/models/metadata/file_magic.dart";
import "package:photos/services/collections_service.dart";
import 'package:photos/services/ignored_files_service.dart';
import "package:photos/utils/file_key.dart";
import 'package:shared_preferences/shared_preferences.dart';

class TrashSyncService {
  final _logger = Logger("TrashSyncService");

  final _trashDB = TrashDB.instance;
  static const kLastTrashSyncTime = "last_trash_sync_time";
  late SharedPreferences _prefs;
  final TrashGateway _gateway;

  TrashSyncService(this._prefs, this._gateway) {
    _logger.info("TrashSyncService constructor");
  }

  void init(SharedPreferences preferences) {
    _prefs = preferences;
  }

  Future<void> syncTrash() async {
    final lastSyncTime = _getSyncTime();
    bool isLocalTrashUpdated = false;
    _logger.info('sync trash sinceTime : $lastSyncTime');
    final diff = await getTrashFilesDiff(lastSyncTime);
    if (diff.trashedFiles.isNotEmpty) {
      isLocalTrashUpdated = true;
      _logger.info("inserting ${diff.trashedFiles.length} items in trash");
      await _trashDB.insertMultiple(diff.trashedFiles);
    }
    if (diff.deletedUploadIDs.isNotEmpty) {
      _logger.info("discard ${diff.deletedUploadIDs.length} deleted items");
      final itemsDeleted = await _trashDB.delete(diff.deletedUploadIDs);
      isLocalTrashUpdated = isLocalTrashUpdated || itemsDeleted > 0;
    }
    if (diff.restoredFiles.isNotEmpty) {
      _logger.info("discard ${diff.restoredFiles.length} restored items");
      final itemsDeleted = await _trashDB.delete(
        diff.restoredFiles.map((e) => e.uploadedFileID!).toList(),
      );
      isLocalTrashUpdated = isLocalTrashUpdated || itemsDeleted > 0;
    }

    await _updateIgnoredFiles(diff);
    await _removeTrashedFilesFromActiveDB(diff);

    if (diff.lastSyncedTimeStamp > lastSyncTime) {
      await _setSyncTime(diff.lastSyncedTimeStamp);
    }
    if (isLocalTrashUpdated) {
      _logger.fine(
        'local trash updated, fire ${(TrashUpdatedEvent).toString()}',
      );
      Bus.instance.fire(TrashUpdatedEvent());
    }
    if (diff.hasMore && diff.lastSyncedTimeStamp > lastSyncTime) {
      return await syncTrash();
    } else if (diff.trashedFiles.isNotEmpty ||
        diff.deletedUploadIDs.isNotEmpty) {
      Bus.instance.fire(
        CollectionUpdatedEvent(0, <EnteFile>[], "trash_change"),
      );
    }
  }

  Future<void> _updateIgnoredFiles(TrashDiff diff) async {
    final ignoredFiles = <IgnoredFile>[];
    for (TrashFile t in diff.trashedFiles) {
      final file = IgnoredFile.fromTrashItem(t);
      if (file != null) {
        ignoredFiles.add(file);
      }
    }
    if (ignoredFiles.isNotEmpty) {
      _logger.info('updating ${ignoredFiles.length} ignored files ');
      await IgnoredFilesService.instance.cacheAndInsert(ignoredFiles);
    }
  }

  // Self-heal stale active rows if a collection delete tombstone was missed.
  Future<void> _removeTrashedFilesFromActiveDB(TrashDiff diff) async {
    final restoredIDs = diff.restoredFiles
        .map((e) => e.uploadedFileID)
        .nonNulls
        .toSet();
    final trashedUploadIDs = <int>{
      ...diff.trashedFiles.map((f) => f.uploadedFileID).nonNulls,
      ...diff.deletedUploadIDs,
    };
    trashedUploadIDs.removeAll(restoredIDs);
    if (trashedUploadIDs.isEmpty) {
      return;
    }
    final staleFiles = await FilesDB.instance.getAllRowsForUploadedFileIDs(
      trashedUploadIDs.toList(),
    );
    if (staleFiles.isEmpty) {
      return;
    }
    final staleUploadIDs = staleFiles
        .map((f) => f.uploadedFileID!)
        .toSet()
        .toList();
    _logger.warning(
      "Pruning ${staleUploadIDs.length} trashed files still present in active DB",
    );
    final ignoredFromStale = <IgnoredFile>[];
    for (final file in staleFiles) {
      final hasLocalID = file.localID?.isNotEmpty ?? false;
      final hasAndroidKey =
          (file.title?.isNotEmpty ?? false) &&
          (file.deviceFolder?.isNotEmpty ?? false);
      if (hasLocalID && (!Platform.isAndroid || hasAndroidKey)) {
        ignoredFromStale.add(
          IgnoredFile(
            file.localID,
            file.title ?? '',
            file.deviceFolder ?? '',
            kIgnoreReasonTrash,
          ),
        );
      }
    }
    if (ignoredFromStale.isNotEmpty) {
      await IgnoredFilesService.instance.cacheAndInsert(ignoredFromStale);
    }
    await FilesDB.instance.deleteMultipleUploadedFiles(staleUploadIDs);
    final staleByCollection = <int, List<EnteFile>>{};
    for (final file in staleFiles) {
      final collectionID = file.collectionID;
      if (collectionID != null) {
        staleByCollection.putIfAbsent(collectionID, () => []).add(file);
      }
    }
    for (final entry in staleByCollection.entries) {
      Bus.instance.fire(
        CollectionUpdatedEvent(
          entry.key,
          entry.value,
          "syncTrashCleanup",
          type: EventType.deletedFromRemote,
        ),
      );
    }
    Bus.instance.fire(
      LocalPhotosUpdatedEvent(
        staleFiles,
        type: EventType.deletedFromRemote,
        source: "syncTrashCleanup",
      ),
    );
  }

  Future<bool> _setSyncTime(int time) async {
    return _prefs.setInt(kLastTrashSyncTime, time);
  }

  int _getSyncTime() {
    return _prefs.getInt(kLastTrashSyncTime) ?? 0;
  }

  Future<void> trashFilesOnServer(List<TrashRequest> trashRequestItems) async {
    final includedFileIDs = <int>{};
    final uniqueItems = <TrashRequest>[];
    final ownedCollectionIDs = CollectionsService.instance
        .getAllOwnedCollectionIDs();
    for (final item in trashRequestItems) {
      if (!includedFileIDs.contains(item.fileID)) {
        if (ownedCollectionIDs.contains(item.collectionID)) {
          uniqueItems.add(item);
          includedFileIDs.add(item.fileID);
        } else {
          final fileCollectionIDs = await FilesDB.instance
              .getAllCollectionIDsOfFile(item.fileID);
          bool foundAnotherOwnedCollection = false;
          for (final collectionID in fileCollectionIDs) {
            if (ownedCollectionIDs.contains(collectionID)) {
              final newItem = TrashRequest(item.fileID, collectionID);
              uniqueItems.add(newItem);
              includedFileIDs.add(item.fileID);
              foundAnotherOwnedCollection = true;
              break;
            }
          }
          if (!foundAnotherOwnedCollection) {
            _logger.severe(
              "File ${item.fileID} is not owned by the user and has no other owned collection",
            );
          }
        }
      }
    }
    final batchedItems = uniqueItems.chunks(batchSize);
    for (final batch in batchedItems) {
      final items = batch.map((item) => item.toJson()).toList();
      await _trashFiles(items);
    }
  }

  Future<TrashDiff> getTrashFilesDiff(int sinceTime) async {
    try {
      final responseData = await _gateway.getDiff(sinceTime);
      int latestUpdatedAtTime = 0;
      final trashedFiles = <EnteTrashFile>[];
      final deletedUploadIDs = <int>[];
      final restoredFiles = <EnteTrashFile>[];

      final diff = responseData["diff"] as List;
      final bool hasMore = responseData["hasMore"] as bool;
      final startTime = DateTime.now();
      for (final item in diff) {
        final trash = EnteTrashFile();
        trash.createdAt = item['createdAt'];
        trash.updateAt = item['updatedAt'];
        latestUpdatedAtTime = max(latestUpdatedAtTime, trash.updateAt);
        if (item["isDeleted"]) {
          deletedUploadIDs.add(item["file"]["id"]);
          continue;
        }

        trash.deleteBy = item['deleteBy'];
        trash.uploadedFileID = item["file"]["id"];
        trash.collectionID = item["file"]["collectionID"];
        trash.updationTime = item["file"]["updationTime"];
        trash.fileSize = item['file']['info']?['fileSize'];
        trash.ownerID = item["file"]["ownerID"];
        trash.encryptedKey = item["file"]["encryptedKey"];
        trash.keyDecryptionNonce = item["file"]["keyDecryptionNonce"];
        trash.fileDecryptionHeader = item["file"]["file"]["decryptionHeader"];
        trash.thumbnailDecryptionHeader =
            item["file"]["thumbnail"]["decryptionHeader"];
        trash.metadataDecryptionHeader =
            item["file"]["metadata"]["decryptionHeader"];
        final fileDecryptionKey = getFileKey(trash);
        final encodedMetadata = await CryptoUtil.decryptChaCha(
          CryptoUtil.base642bin(item["file"]["metadata"]["encryptedData"]),
          fileDecryptionKey,
          CryptoUtil.base642bin(trash.metadataDecryptionHeader!),
        );
        final Map<String, dynamic> metadata = jsonDecode(
          utf8.decode(encodedMetadata),
        );
        trash.applyMetadata(metadata);
        if (item["file"]['magicMetadata'] != null) {
          final utfEncodedMmd = await CryptoUtil.decryptChaCha(
            CryptoUtil.base642bin(item["file"]['magicMetadata']['data']),
            fileDecryptionKey,
            CryptoUtil.base642bin(item["file"]['magicMetadata']['header']),
          );
          trash.mMdEncodedJson = utf8.decode(utfEncodedMmd);
          trash.mMdVersion = item["file"]['magicMetadata']['version'];
        }
        if (item["file"]['pubMagicMetadata'] != null) {
          final utfEncodedMmd = await CryptoUtil.decryptChaCha(
            CryptoUtil.base642bin(item["file"]['pubMagicMetadata']['data']),
            fileDecryptionKey,
            CryptoUtil.base642bin(item["file"]['pubMagicMetadata']['header']),
          );
          trash.pubMmdEncodedJson = utf8.decode(utfEncodedMmd);
          trash.pubMmdVersion = item["file"]['pubMagicMetadata']['version'];
          trash.pubMagicMetadata = PubMagicMetadata.fromEncodedJson(
            trash.pubMmdEncodedJson!,
          );
        }
        if (item['isRestored']) {
          restoredFiles.add(trash);
          continue;
        }
        trashedFiles.add(trash);
      }

      final endTime = DateTime.now();
      _logger.info(
        "time for parsing " +
            diff.length.toString() +
            ": " +
            Duration(
              microseconds:
                  (endTime.microsecondsSinceEpoch -
                  startTime.microsecondsSinceEpoch),
            ).inMilliseconds.toString(),
      );
      return TrashDiff(
        trashedFiles,
        restoredFiles,
        deletedUploadIDs,
        hasMore,
        latestUpdatedAtTime,
      );
    } catch (e, s) {
      _logger.severe("Failed to parse trash diff", e, s);
      rethrow;
    }
  }

  Future<void> _trashFiles(List<Map<String, dynamic>> items) async {
    await _gateway.trashFiles(items);
  }

  Future<void> deleteFromTrash(List<EnteTrashFile> files) async {
    final uniqueFileIds = files.map((e) => e.uploadedFileID!).toSet().toList();
    final batchedFileIDs = uniqueFileIds.chunks(batchSize);
    for (final batch in batchedFileIDs) {
      try {
        await _gateway.deleteFiles(batch);
        await _trashDB.delete(batch);
        Bus.instance.fire(TrashUpdatedEvent());
      } catch (e, s) {
        _logger.severe("failed to delete from trash", e, s);
        rethrow;
      }
    }
    unawaited(syncTrash());
  }

  Future<void> emptyTrash() async {
    await _gateway.emptyTrash(_getSyncTime());
    await _trashDB.clearTable();
    unawaited(syncTrash());
    Bus.instance.fire(TrashUpdatedEvent());
    Bus.instance.fire(ForceReloadTrashPageEvent());
  }
}

class TrashDiff {
  final List<EnteTrashFile> trashedFiles;
  final List<EnteTrashFile> restoredFiles;
  final List<int> deletedUploadIDs;
  final bool hasMore;
  final int lastSyncedTimeStamp;
  TrashDiff(
    this.trashedFiles,
    this.restoredFiles,
    this.deletedUploadIDs,
    this.hasMore,
    this.lastSyncedTimeStamp,
  );
}
