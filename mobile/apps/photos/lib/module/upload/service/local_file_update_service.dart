import 'dart:async';

import 'package:logging/logging.dart';
import "package:photos/core/configuration.dart";
import 'package:photos/core/errors.dart';
import 'package:photos/core/event_bus.dart';
import 'package:photos/db/file_updation_db.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import 'package:photos/events/sync_status_update_event.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/module/download/file.dart';
import "package:photos/module/upload/upload_data.dart";
import 'package:photos/utils/device_storage_error.dart';
import 'package:shared_preferences/shared_preferences.dart';

class LocalFileUpdateService {
  static final instance = LocalFileUpdateService._privateConstructor();

  static const _oldMigrationKeys = [
    'fm_badCreationTime',
    'fm_badCreationTimeCompleted',
    'fm_missingLocationV2ImportDone',
    'fm_missingLocationV2MigrationDone',
    'fm_badLocationImportDone',
    'fm_badLocationMigrationDone',
    'fm_ios_live_photo_size',
    'fm_import_ios_live_photo_size',
    'fm_ios_live_photo_check',
    'fm_import_ios_live_photo_check',
    'fm_android_missing_gps_check_done',
  ];

  final FileUpdationDB _fileUpdationDB = FileUpdationDB.instance;
  final Logger _logger = Logger("LocalFileUpdateService");
  late SharedPreferences _prefs;

  Completer<void>? _existingMigration;

  LocalFileUpdateService._privateConstructor();

  void init(SharedPreferences preferences) {
    _prefs = preferences;
  }

  Future<void> markUpdatedFilesForReUpload() async {
    if (_existingMigration != null) {
      _logger.info("migration is already in progress, skipping");
      return _existingMigration!.future;
    }
    _existingMigration = Completer<void>();
    try {
      await _markFilesWhichAreActuallyUpdated();
      _cleanUpOlderMigration().ignore();
    } catch (e, s) {
      if (isDeviceStorageFullError(e)) {
        _logger.warning('Device storage is full during migration', e);
        Bus.instance.fire(
          SyncStatusUpdate(SyncStatus.error, error: DeviceStorageFullError()),
        );
      } else {
        _logger.severe('failed to perform migration', e, s);
      }
    } finally {
      _existingMigration?.complete();
      _existingMigration = null;
    }
  }

  Future<void> _cleanUpOlderMigration() async {
    bool hasOldMigrationKey = false;
    for (String key in _oldMigrationKeys) {
      if (_prefs.containsKey(key)) {
        hasOldMigrationKey = true;
        break;
      }
    }
    if (hasOldMigrationKey) {
      await _fileUpdationDB.deleteByReasons([
        'missing_location',
        'badCreationTime',
        'missingLocationV2',
        'badLocationCord',
        'livePhotoSize',
        'livePhotoCheck',
        'androidMissingGPS',
      ]);
      for (var element in _oldMigrationKeys) {
        await _prefs.remove(element);
      }
    }
  }

  Future<void> _markFilesWhichAreActuallyUpdated() async {
    final sTime = DateTime.now().microsecondsSinceEpoch;
    // Limit each run to bound resource use.
    const int singleRunLimit = 10;
    final localIDsToProcess = await _fileUpdationDB
        .getLocalIDsForPotentialReUpload(
          singleRunLimit,
          FileUpdationDB.modificationTimeUpdated,
        );
    if (localIDsToProcess.isNotEmpty) {
      await _checkAndMarkFilesWithDifferentHashForFileUpdate(localIDsToProcess);
      final eTime = DateTime.now().microsecondsSinceEpoch;
      final d = Duration(microseconds: eTime - sTime);
      _logger.info(
        'Performed hashCheck for ${localIDsToProcess.length} updated files '
        'completed in ${d.inSeconds.toString()} secs',
      );
    }
  }

  Future<void> _checkAndMarkFilesWithDifferentHashForFileUpdate(
    List<String> localIDsToProcess,
  ) async {
    final int userID = Configuration.instance.getUserID()!;
    final List<EnteFile> result = await FilesDB.instance.getLocalFiles(
      localIDsToProcess,
    );
    final List<EnteFile> localFilesForUser = [];
    final Set<String> localIDsWithFile = {};
    for (EnteFile file in result) {
      if (file.ownerID == null || file.ownerID == userID) {
        localFilesForUser.add(file);
        localIDsWithFile.add(file.localID!);
      }
    }

    final Set<String> processedIDs = {};
    // if a file for localID doesn't exist, then mark it as processed
    // otherwise the app will be stuck in retrying same set of ids
    for (String localID in localIDsToProcess) {
      if (!localIDsWithFile.contains(localID)) {
        processedIDs.add(localID);
      }
    }
    _logger.info(
      "files to process ${localIDsToProcess.length} for reupload, "
      "missing localFile cnt ${processedIDs.length}",
    );

    for (EnteFile file in localFilesForUser) {
      if (processedIDs.contains(file.localID)) {
        continue;
      }
      if (!file.isUploaded) {
        _logger.info("File ${file.tag} is not uploaded, skipping hash check");
        processedIDs.add(file.localID!);
        continue;
      }
      final localID = file.localID!;
      try {
        final contentHash = await getFileContentIdentity(file);
        if (file.hash != null && file.hash == contentHash) {
          _logger.info("Skip file update as hash matched ${file.tag}");
        } else {
          _logger.info(
            "Marking for file update as hash did not match ${file.tag}",
          );
          await clearCache(file);
          await FilesDB.instance.markFilesForReUpload(
            userID,
            localID,
            file.title,
            file.location,
            file.creationTime!,
            file.modificationTime!,
            file.fileType,
          );
        }
        processedIDs.add(localID);
      } on InvalidFileError catch (e) {
        if (e.reason == InvalidReason.livePhotoToImageTypeChanged ||
            e.reason == InvalidReason.imageToLivePhotoTypeChanged) {
          late FileType fileType;
          if (e.reason == InvalidReason.livePhotoToImageTypeChanged) {
            fileType = FileType.image;
          } else if (e.reason == InvalidReason.imageToLivePhotoTypeChanged) {
            fileType = FileType.livePhoto;
          }
          await FilesDB.instance.markFilesForReUpload(
            userID,
            localID,
            file.title,
            file.location,
            file.creationTime!,
            file.modificationTime!,
            fileType,
          );
          _logger.info('fileType changed for ${file.tag} to ${e.reason} for ');
        } else if (e.reason == InvalidReason.assetTrashed) {
          _logger.info(
            "Skipping hash check for trashed device file ${file.tag}",
          );
          final uploadedFileID = file.uploadedFileID;
          if (uploadedFileID != null) {
            await FilesDB.instance.clearLocalIDsForUploadedFileIDs([
              uploadedFileID,
            ]);
            final updatedFile = file.copyWith()..localID = null;
            Bus.instance.fire(
              LocalPhotosUpdatedEvent(
                [updatedFile],
                type: EventType.deletedFromDevice,
                source: "assetTrashed",
              ),
            );
          }
        } else {
          _logger.severe("failed to check hash: invalid file ${file.tag}", e);
        }
        processedIDs.add(localID);
      } catch (e, s) {
        _logger.severe("Failed to check hash", e, s);
      }
    }
    await _fileUpdationDB.deleteByLocalIDs(
      processedIDs.toList(),
      FileUpdationDB.modificationTimeUpdated,
    );
  }
}
