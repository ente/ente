import 'dart:async';
import 'dart:convert';
import 'dart:io';

import "package:dio/dio.dart";
import 'package:ente_crypto/ente_crypto.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import "package:permission_handler/permission_handler.dart";
import 'package:photos/core/configuration.dart';
import "package:photos/core/constants.dart";
import 'package:photos/core/errors.dart';
import 'package:photos/core/event_bus.dart';
import "package:photos/core/network/network.dart";
import 'package:photos/db/files_db.dart';
import 'package:photos/db/upload_locks_db.dart';
import "package:photos/events/backup_preview_event.dart";
import "package:photos/events/backup_updated_event.dart";
import "package:photos/events/file_uploaded_event.dart";
import 'package:photos/events/files_updated_event.dart';
import 'package:photos/events/local_photos_updated_event.dart';
import "package:photos/gateways/files/file_upload_gateway.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/models/backup/backup_item.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import "package:photos/models/user_details.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/metadata/exif.dart";
import 'package:photos/module/upload/model/media_upload_data.dart';
import "package:photos/module/upload/service/existing_upload_resolver.dart";
import "package:photos/module/upload/service/multipart.dart";
import 'package:photos/module/upload/service/upload_artifact_lifecycle.dart';
import 'package:photos/module/upload/service/upload_queue.dart';
import 'package:photos/module/upload/service/upload_transport.dart';
import "package:photos/module/upload/upload_data.dart";
import "package:photos/module/upload/upload_metadata.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/account/user_service.dart";
import 'package:photos/services/collections_service.dart';
import 'package:photos/services/file_magic_service.dart';
import "package:photos/services/process_activity.dart"
    show isBackgroundEngineActive;
import 'package:photos/services/sync/local_sync_service.dart';
import 'package:photos/services/sync/sync_service.dart';
import "package:photos/utils/device_storage_error.dart";
import "package:photos/utils/file_key.dart";
import "package:photos/utils/network_util.dart";
import 'package:shared_preferences/shared_preferences.dart';
import "package:uuid/uuid.dart";

class FileUploader {
  static const kMaximumConcurrentUploads = 4;
  static const kMaximumConcurrentVideoUploads = 2;
  static const kMaxFileSize10Gib = 10737418240;
  static const kMaxFileSize20Gib = 21474836480;
  static const kBlockedUploadsPollFrequency = Duration(seconds: 2);
  static const _longRunningUploadThreshold = Duration(minutes: 50);
  static const k20MBStorageBuffer = 20 * 1024 * 1024;
  static const _lastStaleFileCleanupTime = "lastStaleFileCleanupTime";

  final _logger = Logger("FileUploader");
  late final Dio _dio = NetworkClient.instance.getDio();
  FileUploadGateway get _gateway => fileUploadGateway;
  final _queue = UploadQueue(
    (change) => Bus.instance.fire(BackupUpdatedEvent(change)),
  );
  final UploadLocksDB _uploadLocks;
  final Future<MediaUploadData> Function(EnteFile) _getUploadData;
  final bool Function(int) _allowUpload;
  final String Function() _getTempDirectory;
  late final UploadArtifactLifecycle _uploadArtifactLifecycle =
      UploadArtifactLifecycle(_uploadLocks, FilesDB.instance);
  late final ExistingUploadResolver _existingUploadResolver =
      ExistingUploadResolver.forApp();
  final kSafeBufferForLockExpiry = const Duration(hours: 4).inMicroseconds;
  Map<String, BackupItem> get allBackups => _queue.backupItems;

  bool get isUploading => _queue.isUploading;

  bool get hasPendingUploads => _queue.hasPendingUploads;
  late ProcessType _processType;
  late SharedPreferences _prefs;
  bool _hasStartedBackgroundUploadPolling = false;

  late MultiPartUploader _multiPartUploader;
  UploadTransport? _uploadTransport;
  Timer? _rateLimitTimer;
  StreamSubscription<LocalPhotosUpdatedEvent>? _localPhotosUpdatedSubscription;

  FileUploader._privateConstructor()
    : _uploadLocks = UploadLocksDB.instance,
      _getUploadData = getUploadDataFromEnteFile,
      _allowUpload = CollectionsService.instance.allowUpload,
      _getTempDirectory = Configuration.instance.getTempDirectory;

  @visibleForTesting
  FileUploader.forTesting({
    required UploadLocksDB uploadLocks,
    ProcessType processType = ProcessType.foreground,
    Future<MediaUploadData> Function(EnteFile)? getUploadData,
    bool Function(int)? allowUpload,
    String Function()? getTempDirectory,
    MultiPartUploader? multiPartUploader,
  }) : _uploadLocks = uploadLocks,
       _getUploadData = getUploadData ?? getUploadDataFromEnteFile,
       _allowUpload = allowUpload ?? CollectionsService.instance.allowUpload,
       _getTempDirectory =
           getTempDirectory ?? Configuration.instance.getTempDirectory {
    _processType = processType;
    if (multiPartUploader != null) {
      _multiPartUploader = multiPartUploader;
    }
  }

  static FileUploader instance = FileUploader._privateConstructor();

  Future<void> init(SharedPreferences preferences, bool isBackground) async {
    _prefs = preferences;
    _processType = isBackground
        ? ProcessType.background
        : ProcessType.foreground;
    final currentTime = DateTime.now().microsecondsSinceEpoch;
    await _uploadLocks.releaseLocksAcquiredByOwnerBefore(
      _processType.toString(),
      currentTime,
    );
    await _uploadLocks.releaseAllLocksAcquiredBefore(
      currentTime - kSafeBufferForLockExpiry,
    );
    if (!isBackground) {
      final isBGTaskDead = !await isBackgroundEngineActive();
      if (isBGTaskDead) {
        await _uploadLocks.releaseLocksAcquiredByOwnerBefore(
          ProcessType.background.toString(),
          currentTime,
        );
        _logger.info("BG task was found dead, cleared all locks");
      } else {
        _logger.info("BG task is alive, not clearing locks");
      }
      if (!_hasStartedBackgroundUploadPolling) {
        _hasStartedBackgroundUploadPolling = true;
        // ignore: unawaited_futures
        _pollBackgroundUploadStatus();
      }
    }
    _uploadTransport ??= UploadTransport(
      _dio,
      _gateway,
      shouldUseUploadProxy: () =>
          !flagService.disableCFWorker &&
          (localSettings.cfUploadProxyEnabled ??
              flagService.cloudflareUploadWorker) &&
          endpointConfig.isProduction,
      clearQueue: clearQueue,
    );
    _multiPartUploader = MultiPartUploader(
      _dio,
      _uploadLocks,
      flagService,
      _gateway,
    );
    if (currentTime - (_prefs.getInt(_lastStaleFileCleanupTime) ?? 0) >
        tempDirCleanUpInterval) {
      await removeStaleFiles();
      await _prefs.setInt(_lastStaleFileCleanupTime, currentTime);
    }
    if (_localPhotosUpdatedSubscription != null) {
      await _localPhotosUpdatedSubscription!.cancel();
    }
    _localPhotosUpdatedSubscription = Bus.instance
        .on<LocalPhotosUpdatedEvent>()
        .listen((event) {
          if (event.type == EventType.deletedFromDevice ||
              event.type == EventType.deletedFromEverywhere) {
            final deletedGeneratedIDs = event.updatedFiles
                .map((file) => file.generatedID)
                .toSet();
            removeFromQueueWhere(
              (file) => deletedGeneratedIDs.contains(file.generatedID),
              InvalidFileError(
                "File already deleted",
                InvalidReason.assetDeletedEvent,
              ),
            );
          }
        });
  }

  Future<EnteFile> upload(EnteFile file, int collectionID) {
    if (file.localID == null || file.localID!.isEmpty) {
      return Future.error(Exception("file's localID can not be null or empty"));
    }
    final request = _queue.add(file, collectionID);
    if (request.disposition == UploadQueueDisposition.added) {
      _pollQueue();
      return request.item.completer.future;
    }
    if (request.disposition == UploadQueueDisposition.sameCollection) {
      return request.item.completer.future;
    }
    debugPrint(
      "Wait on another upload on same local ID to finish before "
      "adding it to new collection",
    );
    return request.item.completer.future.then((uploadedFile) async {
      _logger.info(
        "original upload completer resolved, try adding the file to another "
        "collection",
      );

      final fileInCollection = uploadedFile.copyWith();
      await CollectionsService.instance.addOrCopyToCollection(collectionID, [
        fileInCollection,
      ]);
      return fileInCollection;
    });
  }

  int getCurrentSessionUploadCount() {
    return _queue.sessionUploadCount;
  }

  void clearQueue(final Error reason) {
    _queue.clear(reason);
  }

  Future<void> validateUploadEligibility() async {
    try {
      await _gateway.validateUploadEligibility();
    } on DioException catch (e) {
      if (e.response?.statusCode == 402) {
        final error = NoActiveSubscriptionError();
        clearQueue(error);
        throw error;
      } else if (e.response?.statusCode == 426) {
        final error = StorageLimitExceededError();
        clearQueue(error);
        throw error;
      }
      rethrow;
    }
  }

  void removeFromQueueWhere(
    final bool Function(EnteFile) fn,
    final Error reason,
  ) {
    final removedCount = _queue.removeWhere(fn, reason);
    _logger.info('number of entries removed from queue $removedCount');
  }

  void _pollQueue() {
    if (SyncService.instance.shouldStopSync()) {
      clearQueue(SyncStopRequestedError());
      return;
    }
    if (_rateLimitTimer?.isActive ?? false) {
      return;
    }
    final pendingItem = _queue.startNext(
      maximumConcurrentUploads: kMaximumConcurrentUploads,
      maximumConcurrentVideoUploads: kMaximumConcurrentVideoUploads,
    );
    if (pendingItem != null) {
      _encryptAndUploadFileToCollection(pendingItem);
    }
  }

  Future<EnteFile?> _encryptAndUploadFileToCollection(
    UploadQueueItem item, {
    bool forcedUpload = false,
  }) async {
    final file = item.file;
    final collectionID = item.collectionID;
    final stopwatch = Stopwatch()..start();
    try {
      final uploadedFile = await _tryToUpload(
        file,
        collectionID,
        forcedUpload,
        onSendProgress: (sent, total) =>
            _queue.updateBackupProgress(item, file.localID!, sent, total),
        onUploadRestart: () => _queue.resetBackupProgress(item, file.localID!),
      );
      stopwatch.stop();
      if (stopwatch.elapsed >= _longRunningUploadThreshold) {
        _logger.info(
          "Long-running upload completed in ${stopwatch.elapsed} for ${file.tag}",
        );
      }
      _queue.complete(item, uploadedFile);
      return uploadedFile;
    } catch (e) {
      if (e is LockAlreadyAcquiredError &&
          _processType == ProcessType.foreground) {
        return _queue.moveToBackground(item);
      }
      if (isDeviceStorageFullError(e)) {
        final error = DeviceStorageFullError();
        _logger.warning("Device storage is full for ${file.tag}", e);
        SyncService.instance.stopSync();
        clearQueue(error);
        _queue.fail(item, error);
        return null;
      }
      _queue.fail(item, e);
      if (e is DioException && e.response?.statusCode == 429) {
        _rateLimitTimer?.cancel();
        _rateLimitTimer = Timer(const Duration(seconds: 5), () {
          for (var i = 0; i < kMaximumConcurrentUploads; i++) {
            _pollQueue();
          }
        });
      }
      return null;
    } finally {
      _queue.finishAttempt(item);
      _pollQueue();
    }
  }

  Future<void> removeStaleFiles() =>
      _uploadArtifactLifecycle.removeStaleFiles();

  Future<void> checkNetworkForUpload({bool isForceUpload = false}) async {
    if (isForceUpload) {
      return;
    }
    final canUploadUnderCurrentNetworkConditions = await canUseHighBandwidth();

    if (!canUploadUnderCurrentNetworkConditions) {
      throw WiFiUnavailableError();
    }
  }

  Future<void> verifyMediaLocationAccess() async {
    if (Platform.isAndroid) {
      final bool hasPermission = await Permission.accessMediaLocation.isGranted;
      if (!hasPermission) {
        if (isProcessBg) {
          _logger.severe(
            "Media location access not granted in background isolate - cannot request permission",
          );
          throw NoMediaLocationAccessError();
        }
        final permissionStatus = await Permission.accessMediaLocation.request();
        if (!permissionStatus.isGranted) {
          _logger.severe(
            "Media location access denied with permission status: ${permissionStatus.name}",
          );
          throw NoMediaLocationAccessError();
        }
      }
    }
  }

  Future<EnteFile> forceUpload(EnteFile file, int collectionID) {
    return _uploadArtifactLifecycle.runForceUpload(() async {
      final localID = file.localID!;
      final backupOwner = _queue.backupOwner(localID);
      if (backupOwner != null) {
        _queue.markBackupUploading(backupOwner, localID);
      }
      try {
        final result = await _tryToUpload(
          file,
          collectionID,
          true,
          onSendProgress: backupOwner == null
              ? null
              : (sent, total) => _queue.updateBackupProgress(
                  backupOwner,
                  localID,
                  sent,
                  total,
                ),
          onUploadRestart: backupOwner == null
              ? null
              : () => _queue.resetBackupProgress(backupOwner, localID),
        );
        if (backupOwner != null) {
          _queue.markBackupUploaded(backupOwner, localID);
        }
        return result;
      } catch (error) {
        if (backupOwner != null) {
          _queue.markBackupForRetry(backupOwner, localID, error);
        }
        rethrow;
      }
    });
  }

  Future<EnteFile> _tryToUpload(
    EnteFile file,
    int collectionID,
    bool forcedUpload, {
    ProgressCallback? onSendProgress,
    VoidCallback? onUploadRestart,
  }) async {
    await checkNetworkForUpload(isForceUpload: forcedUpload);
    if (!forcedUpload) {
      final fileOnDisk = await FilesDB.instance.getFile(file.generatedID!);
      final wasAlreadyUploaded =
          fileOnDisk != null &&
          fileOnDisk.uploadedFileID != null &&
          (fileOnDisk.updationTime ?? -1) != -1 &&
          (fileOnDisk.collectionID ?? -1) == collectionID;
      if (wasAlreadyUploaded) {
        _logger.info("File is already uploaded ${fileOnDisk.tag}");
        return fileOnDisk;
      }
    }

    if ((file.localID ?? '') == '') {
      _logger.severe('Trying to upload file with missing localID');
      return file;
    }
    if (!_allowUpload(collectionID)) {
      _logger.warning('Upload not allowed for collection $collectionID');
      if (!file.isUploaded && file.generatedID != null) {
        _logger.info("Deleting file entry for " + file.toString());
        await FilesDB.instance.deleteByGeneratedID(file.generatedID!);
      }
      return file;
    }

    final String lockKey = file.localID!;
    bool isMultipartUpload = false;

    late final bool acquiredLock;
    try {
      acquiredLock = await _uploadLocks.tryAcquireLock(
        lockKey,
        _processType.toString(),
        DateTime.now().microsecondsSinceEpoch,
      );
    } catch (e, s) {
      _logger.severe(
        "Upload lock database failure for ${file.tag}: "
        "targetCollectionID=$collectionID, requestOwner=$_processType, "
        "forcedUpload=$forcedUpload",
        e,
        s,
      );
      rethrow;
    }
    if (!acquiredLock) {
      final lockInfo = await _uploadLocks.getLockData(lockKey);
      _logger.warning(
        "Upload already active for ${file.tag}: "
        "targetCollectionID=$collectionID, requestOwner=$_processType, "
        "forcedUpload=$forcedUpload, lock=$lockInfo",
      );
      throw LockAlreadyAcquiredError();
    }

    try {
      late final MediaUploadData mediaUploadData;
      try {
        mediaUploadData = await _getUploadData(file);
      } catch (e) {
        if (e is InvalidFileError) {
          _logInvalidUploadError(file, e);
          await _onInvalidFileError(file, e);
        }
        rethrow;
      }

      var hasExistingMultiPart = false;
      String? encryptedFilePath;
      String? encryptedThumbnailPath;
      var uploadCompleted = false;
      var uploadHardFailure = false;
      var isCommitting = false;

      try {
        final String? existingMultipartEncFileName = await _uploadLocks
            .getEncryptedFileName(
              lockKey,
              mediaUploadData.fileHash,
              collectionID,
            );
        final sourceLength = await mediaUploadData.sourceFile.length();
        hasExistingMultiPart = existingMultipartEncFileName != null;
        final tempDirectory = _getTempDirectory();
        final String uniqueID =
            '${const Uuid().v4().toString()}_${file.generatedID}';

        encryptedFilePath = hasExistingMultiPart
            ? '$tempDirectory$existingMultipartEncFileName'
            : '$tempDirectory$uploadTempFilePrefix${uniqueID}_file.encrypted';
        encryptedThumbnailPath =
            '$tempDirectory$uploadTempFilePrefix${uniqueID}_thumb.encrypted';
        late final int encFileSize;
        late final int encThumbSize;

        final bool isUpdatedFile =
            file.uploadedFileID != null && file.updationTime == -1;
        _logger.info(
          'starting ${forcedUpload ? 'forced' : ''} '
          '${isUpdatedFile ? 're-upload' : 'upload'} of ${file.toString()}',
        );

        Uint8List? key;
        final FileEncryptResult? multiPartFileEncResult = hasExistingMultiPart
            ? await _multiPartUploader.getEncryptionResult(
                lockKey,
                mediaUploadData.fileHash,
                collectionID,
                existingMultipartEncFileName,
              )
            : null;
        if (isUpdatedFile) {
          key = getFileKey(file);
        } else {
          key = multiPartFileEncResult?.key;
          final mappedFile = await _existingUploadResolver.resolve(
            fileHash: mediaUploadData.fileHash,
            fileToUpload: file,
            targetCollectionID: collectionID,
            ownerID: Configuration.instance.getUserID(),
          );
          if (mappedFile != null) {
            debugPrint(
              "File success mapped to existing uploaded ${file.toString()}",
            );
            // Treat as completed so _onUploadDone clears the source export.
            uploadCompleted = true;
            final thumbnail = mediaUploadData.thumbnail;
            if (thumbnail != null && !mediaUploadData.isDeleted) {
              await _emitMappedBackupPreview(mappedFile, thumbnail);
            }
            return mappedFile;
          }
        }

        final encryptedFileExists = File(encryptedFilePath).existsSync();

        // A missing encrypted file cannot be resumed because its nonce is lost.
        if (hasExistingMultiPart) {
          if (!encryptedFileExists) {
            throw MultiPartFileMissingError(
              'multiPartResume: encryptedFile missing',
            );
          }
          final bool updateWithDiffKey =
              isUpdatedFile &&
              multiPartFileEncResult != null &&
              !listEquals(key, multiPartFileEncResult.key);
          if (updateWithDiffKey) {
            throw MultiPartError('multiPart update resumed with differentKey');
          }
        } else if (encryptedFileExists) {
          _logger.severe('File exists without multipart entry, deleting file');
          await File(encryptedFilePath).delete();
        }
        await _checkIfWithinStorageLimit(mediaUploadData.sourceFile);
        final encryptedFile = File(encryptedFilePath);

        final estimatedEncSize = CryptoUtil.estimateEncryptedSize(sourceLength);
        final estimatedCount = _multiPartUploader.calculatePartCount(
          estimatedEncSize,
        );

        FileEncryptResult? fileAttributes = multiPartFileEncResult;
        String? fileMd5 = fileAttributes?.fileMd5;
        List<String>? partMd5s = fileAttributes?.partMd5s;

        if (fileAttributes == null) {
          final result = await CryptoUtil.encryptFileWithMD5(
            mediaUploadData.sourceFile.path,
            encryptedFilePath,
            key: key,
            multiPartChunkSizeInBytes: (estimatedCount > 1)
                ? _multiPartUploader.multipartPartSizeForUpload
                : null,
          );
          fileAttributes = result;
          fileMd5 = result.fileMd5;
          partMd5s = result.partMd5s;
        }

        late final Uint8List? thumbnailData;
        if (mediaUploadData.thumbnail == null &&
            file.fileType == FileType.video) {
          thumbnailData = base64Decode(blackThumbnailBase64);
        } else {
          thumbnailData = mediaUploadData.thumbnail;
        }
        encFileSize = await encryptedFile.length();
        if (!CryptoUtil.validateStreamEncryptionSizes(
          sourceLength,
          encFileSize,
        )) {
          throw EncSizeMismatchError("source $sourceLength, enc $encFileSize");
        }

        final EncryptionResult encryptedThumbnailData =
            await CryptoUtil.encryptChaCha(thumbnailData!, fileAttributes.key);
        if (File(encryptedThumbnailPath).existsSync()) {
          await File(encryptedThumbnailPath).delete();
        }
        final encryptedThumbnailFile = File(encryptedThumbnailPath);
        await encryptedThumbnailFile.writeAsBytes(
          encryptedThumbnailData.encryptedData!,
        );
        encThumbSize = await encryptedThumbnailFile.length();
        final thumbnailMd5 = await computeMd5(encryptedThumbnailPath);

        final count = _multiPartUploader.calculatePartCount(encFileSize);

        late String fileObjectKey;
        late String thumbnailObjectKey;

        if (count <= 1) {
          final singlePartFileMd5 = fileMd5 ??= await computeMd5(
            encryptedFilePath,
          );
          thumbnailObjectKey = await _uploadTransport!.uploadSinglePart(
            encryptedThumbnailFile,
            encThumbSize,
            contentMd5: thumbnailMd5,
          );
          fileObjectKey = await _uploadTransport!.uploadSinglePart(
            encryptedFile,
            encFileSize,
            contentMd5: singlePartFileMd5,
            onSendProgress: onSendProgress,
          );
        } else {
          _logger.info(
            "Init multipartUpload $hasExistingMultiPart, isUpdate $isUpdatedFile",
          );
          if (hasExistingMultiPart) {
            isMultipartUpload = true;
            fileObjectKey = await _multiPartUploader.putExistingMultipartFile(
              encryptedFile,
              lockKey,
              mediaUploadData.fileHash,
              collectionID,
              existingMultipartEncFileName,
              onSendProgress: onSendProgress,
              onRestart: onUploadRestart,
            );
          } else {
            if (partMd5s == null || partMd5s.isEmpty) {
              throw MultiPartError("Missing part MD5s for multipart upload");
            }
            final multipartPartLength =
                fileAttributes.partSize ??
                _multiPartUploader.multipartPartSizeForUpload;
            final fileUploadURLs = await _multiPartUploader
                .getMultipartUploadURLs(
                  count: count,
                  contentLength: encFileSize,
                  partLength: multipartPartLength,
                  partMd5s: partMd5s,
                );
            final encFileName = encryptedFile.path.split('/').last;
            await _multiPartUploader.createTableEntry(
              lockKey,
              mediaUploadData.fileHash,
              collectionID,
              fileUploadURLs,
              encFileName,
              encFileSize,
              fileAttributes.key,
              fileAttributes.header,
              fileMd5: fileMd5,
              partMd5s: partMd5s,
            );
            isMultipartUpload = true;
            fileObjectKey = await _multiPartUploader.putMultipartFile(
              fileUploadURLs,
              encryptedFile,
              encFileSize,
              fileMd5: fileMd5,
              partMd5s: partMd5s,
              onSendProgress: onSendProgress,
            );
          }
          // Send the thumbnail last so multipart retries do not re-upload it.
          thumbnailObjectKey = await _uploadTransport!.uploadSinglePart(
            encryptedThumbnailFile,
            encThumbSize,
            contentMd5: thumbnailMd5,
          );
        }
        final videoCaptureTime = isUpdatedFile
            ? null
            : mediaUploadData.derivedMetadata.videoCaptureTime;
        final exifData = mediaUploadData.derivedMetadata.exifData;
        final ParsedExifDateTime? exifTime = exifData != null
            ? await tryParseExifDateTime(null, exifData)
            : videoCaptureTime;
        file.metadataVersion = EnteFile.kCurrentMetadataVersion;
        final preparedMetadata = await prepareUploadMetadata(
          file,
          mediaUploadData,
          exifTime,
        );

        final encryptedMetadataResult = await CryptoUtil.encryptChaCha(
          utf8.encode(jsonEncode(preparedMetadata.canonicalMetadata)),
          fileAttributes.key,
        );
        final fileDecryptionHeader = CryptoUtil.bin2base64(
          fileAttributes.header,
        );
        final thumbnailDecryptionHeader = CryptoUtil.bin2base64(
          encryptedThumbnailData.header!,
        );
        final encryptedMetadata = CryptoUtil.bin2base64(
          encryptedMetadataResult.encryptedData!,
        );
        final metadataDecryptionHeader = CryptoUtil.bin2base64(
          encryptedMetadataResult.header!,
        );
        if (SyncService.instance.shouldStopSync()) {
          throw SyncStopRequestedError();
        }
        final stillLocked = await _uploadLocks.isLocked(
          lockKey,
          _processType.toString(),
        );
        if (!stillLocked) {
          _logger.warning('file ${file.tag} report paused is missing');
          throw LockFreedError();
        }

        final pubMetadata = preparedMetadata.publicMetadata;
        final commitData = UploadCommitData(
          fileObjectKey: fileObjectKey,
          fileDecryptionHeader: fileDecryptionHeader,
          fileSize: encFileSize,
          thumbnailObjectKey: thumbnailObjectKey,
          thumbnailDecryptionHeader: thumbnailDecryptionHeader,
          thumbnailSize: encThumbSize,
          encryptedMetadata: encryptedMetadata,
          metadataDecryptionHeader: metadataDecryptionHeader,
        );
        EnteFile remoteFile;
        isCommitting = true;
        if (isUpdatedFile) {
          await CryptoUtil.decryptVerify(
            encryptedFilePath,
            fileDecryptionHeader,
            file.encryptedKey!,
            file.keyDecryptionNonce!,
            CollectionsService.instance.getCollectionKey(collectionID),
            chunkLimit: 1, // Verify at least first chunk
          );
          remoteFile = await _uploadTransport!.updateFile(
            file: file,
            data: commitData,
          );
          await FilesDB.instance.updateUploadedFileAcrossCollections(
            remoteFile,
          );
          // The update response does not carry public magic metadata, so derived values
          // (width/height, mediaType, exif, camera) that change when the file is
          // edited would stay stale. Refresh them here. updatePublicMagicMetadata
          // merges into the existing pub mmd, preserving user-editable keys
          // (editedTime/editedName/caption).
          if (pubMetadata.isNotEmpty) {
            try {
              await FileMagicService.instance.updatePublicMagicMetadata([
                remoteFile,
              ], pubMetadata);
            } catch (e, s) {
              _logger.warning(
                "Failed to refresh public metadata on re-upload of ${file.tag}",
                e,
                s,
              );
            }
          }
        } else {
          final encryptedFileKeyData = CryptoUtil.encryptSync(
            fileAttributes.key,
            CollectionsService.instance.getCollectionKey(collectionID),
          );
          final encryptedKey = CryptoUtil.bin2base64(
            encryptedFileKeyData.encryptedData!,
          );
          final keyDecryptionNonce = CryptoUtil.bin2base64(
            encryptedFileKeyData.nonce!,
          );
          PreparedPublicMetadata? preparedPublicMetadata;
          if (pubMetadata.isNotEmpty) {
            preparedPublicMetadata = await preparePublicMetadata(
              file,
              pubMetadata,
              fileAttributes.key,
            );
          }
          await CryptoUtil.decryptVerify(
            encryptedFilePath,
            fileDecryptionHeader,
            encryptedKey,
            keyDecryptionNonce,
            CollectionsService.instance.getCollectionKey(collectionID),
            chunkLimit: 1, // Verify at least first chunk
          );

          remoteFile = await _uploadTransport!.createFile(
            file: file,
            collectionID: collectionID,
            encryptedKey: encryptedKey,
            keyDecryptionNonce: keyDecryptionNonce,
            data: commitData,
            pubMagicMetadata: preparedPublicMetadata?.request.toJson(),
          );
          if (preparedPublicMetadata != null) {
            remoteFile
              ..pubMmdEncodedJson = preparedPublicMetadata.encodedJson
              ..pubMmdVersion = preparedPublicMetadata.version
              ..pubMagicMetadata = preparedPublicMetadata.decodedMetadata;
          }
          if (mediaUploadData.isDeleted) {
            _logger.info("File found to be deleted");
            remoteFile.localID = null;
          }
          await FilesDB.instance.update(remoteFile);
        }
        await _uploadLocks.deleteMultipartTrack(lockKey);

        Bus.instance.fire(
          LocalPhotosUpdatedEvent([remoteFile], source: "uploadCompleted"),
        );
        _logger.info("File upload complete for " + remoteFile.toString());
        uploadCompleted = true;
        Bus.instance.fire(FileUploadedEvent(remoteFile));
        Bus.instance.fire(
          BackupPreviewEvent(
            remoteFile,
            thumbnail: isUpdatedFile || mediaUploadData.isDeleted
                ? null
                : mediaUploadData.thumbnail,
          ),
        );
        return remoteFile;
      } catch (e, s) {
        if (isDeviceStorageFullError(e)) {
          uploadHardFailure = true;
        } else if (!(e is NoActiveSubscriptionError ||
            e is StorageLimitExceededError ||
            e is WiFiUnavailableError ||
            e is SilentlyCancelUploadsError ||
            e is InvalidFileError ||
            e is FileTooLargeForPlanError)) {
          _logger.severe("File upload failed for " + file.toString(), e, s);
        }
        if ((e is StorageLimitExceededError ||
            e is FileTooLargeForPlanError ||
            e is NoActiveSubscriptionError ||
            e is InvalidFileError)) {
          // These failures cannot be retried without user intervention.
          uploadHardFailure = true;
        }
        if (e is InvalidFileError) {
          _logInvalidUploadError(file, e);
          await _onInvalidFileError(file, e);
        }
        if ((isMultipartUpload || hasExistingMultiPart) &&
            shouldDiscardMultipartUpload(e, duringCommit: isCommitting)) {
          await _uploadLocks.deleteMultipartTrack(lockKey);
          hasExistingMultiPart = false;
          isMultipartUpload = false;
          if (encryptedFilePath != null) {
            await _deleteArtifact(File(encryptedFilePath));
          }
        }
        rethrow;
      } finally {
        await _onUploadDone(
          mediaUploadData,
          uploadCompleted,
          uploadHardFailure,
          file,
          encryptedFilePath,
          encryptedThumbnailPath,
          isMultiPartUpload: isMultipartUpload || hasExistingMultiPart,
        );
      }
    } finally {
      try {
        await _uploadLocks.releaseLock(lockKey, _processType.toString());
      } catch (e, s) {
        _logger.warning("Failed to release upload lock for ${file.tag}", e, s);
      }
    }
  }

  Future<void> _emitMappedBackupPreview(
    EnteFile mappedFile,
    Uint8List thumbnail,
  ) async {
    try {
      final currentFile = await FilesDB.instance.getUploadedFile(
        mappedFile.uploadedFileID!,
        mappedFile.collectionID!,
      );
      if (currentFile != null) {
        Bus.instance.fire(
          BackupPreviewEvent(currentFile, thumbnail: thumbnail),
        );
      }
    } catch (e, s) {
      _logger.warning("Could not read mapped file for backup preview", e, s);
    }
  }

  Future<void> _deleteArtifact(FileSystemEntity entity) async {
    try {
      await deleteFileSystemEntityIfPresent(entity);
    } catch (e, s) {
      _logger.warning("Failed to delete upload artifact ${entity.path}", e, s);
    }
  }

  Future<void> _onUploadDone(
    MediaUploadData? mediaUploadData,
    bool uploadCompleted,
    bool uploadHardFailure,
    EnteFile file,
    String? encryptedFilePath,
    String? encryptedThumbnailPath, {
    bool isMultiPartUpload = false,
  }) async {
    if (mediaUploadData != null) {
      // delete the file from app's internal cache if it was copied to app
      // for upload. On iOS, only remove the file from photo_manager/app cache
      // when upload is either completed or cannot be retried automatically.
      // Shared Media should only be cleared when the upload
      // succeeds.
      // A Live Photo source is an app-created archive, and each retry rebuilds
      // it, so it must be removed after every attempt.
      final bool shouldDeleteSource = file.isSharedMediaToAppSandbox
          ? uploadCompleted
          : Platform.isIOS &&
                (file.fileType == FileType.livePhoto ||
                    uploadCompleted ||
                    uploadHardFailure);
      if (shouldDeleteSource) {
        await _deleteArtifact(mediaUploadData.sourceFile);
      }
    }
    if (encryptedFilePath != null) {
      if (isMultiPartUpload && !uploadCompleted) {
        if (File(encryptedFilePath).existsSync()) {
          _logger.info(
            "skip delete for multipart encrypted file $encryptedFilePath",
          );
        }
      } else {
        await _deleteArtifact(File(encryptedFilePath));
      }
    }
    if (encryptedThumbnailPath != null) {
      await _deleteArtifact(File(encryptedThumbnailPath));
    }
  }

  // Keep the client buffer 30 MB below the server buffer for thumbnail and
  // encryption overhead. Cached user details make this check best-effort.
  Future<void> _checkIfWithinStorageLimit(File fileToBeUploaded) async {
    try {
      final UserDetails? userDetails = UserService.instance
          .getCachedUserDetails();
      if (userDetails == null) {
        return;
      }
      final num freeStorage = userDetails.getFreeStorage() + k20MBStorageBuffer;
      final int fileSize = await fileToBeUploaded.length();
      if (fileSize > freeStorage) {
        _logger.warning(
          'Storage limit exceeded fileSize $fileSize and '
          'freeStorage $freeStorage',
        );
        throw StorageLimitExceededError();
      }
      final estimatedEncryptedSize = CryptoUtil.estimateEncryptedSize(fileSize);
      final maxFileSize = flagService.flags.internalUser
          ? kMaxFileSize20Gib
          : kMaxFileSize10Gib;
      if (estimatedEncryptedSize > maxFileSize) {
        _logger.warning(
          'Encrypted file size exceeds $maxFileSize sourceSize $fileSize '
          'estimatedEncryptedSize $estimatedEncryptedSize',
        );
        throw InvalidFileError(
          'encrypted file size above $maxFileSize',
          InvalidReason.tooLargeFile,
        );
      }
    } catch (e) {
      if (e is StorageLimitExceededError || e is InvalidFileError) {
        rethrow;
      } else {
        _logger.severe('Error checking storage limit', e);
      }
    }
  }

  void _logInvalidUploadError(EnteFile file, InvalidFileError e) {
    if (e.reason == InvalidReason.assetTrashed) {
      _logger.info("Skipping trashed device file ${file.tag}");
    } else {
      _logger.severe("File upload ignored for " + file.toString(), e);
    }
  }

  Future _onInvalidFileError(EnteFile file, InvalidFileError e) async {
    try {
      if (e.reason == InvalidReason.assetTrashed) {
        if (file.isUploaded) {
          final uploadedFileID = file.uploadedFileID;
          if (uploadedFileID != null) {
            await FilesDB.instance.clearLocalIDsForUploadedFileIDs([
              uploadedFileID,
            ]);
          }
          final updatedFile = file.copyWith()..localID = null;
          Bus.instance.fire(
            LocalPhotosUpdatedEvent(
              [updatedFile],
              type: EventType.deletedFromDevice,
              source: "assetTrashed",
            ),
          );
        } else {
          await FilesDB.instance.deleteLocalFile(file);
          Bus.instance.fire(
            LocalPhotosUpdatedEvent(
              [file],
              type: EventType.deletedFromDevice,
              source: "assetTrashed",
            ),
          );
        }
        return;
      }
      final bool canIgnoreFile =
          file.localID != null &&
          file.deviceFolder != null &&
          file.title != null &&
          !file.isSharedMediaToAppSandbox;
      final bool deleteEntry =
          !file.isUploaded && (!canIgnoreFile || e.reason.isLivePhotoErr);

      if (e.reason != InvalidReason.thumbnailMissing || !canIgnoreFile) {
        _logger.severe(
          "Invalid file, localDelete: $deleteEntry, ignored: $canIgnoreFile",
          e,
        );
      }
      if (deleteEntry) {
        await FilesDB.instance.deleteLocalFile(file);
        if (file.isSharedMediaToAppSandbox) {
          await deleteFileSystemEntityIfPresent(
            File(getSharedMediaFilePath(file)),
          );
        }
        Bus.instance.fire(
          LocalPhotosUpdatedEvent(
            [file],
            type: EventType.deletedFromDevice,
            source: "invalidFile",
          ),
        );
      }
      if (canIgnoreFile) {
        await LocalSyncService.instance.ignoreUpload(file, e);
      }
    } catch (e, s) {
      if (isDeviceStorageFullError(e)) {
        rethrow;
      }
      _logger.severe("Failed to handle invalid file error", e, s);
    }
  }

  Future<void> _pollBackgroundUploadStatus() async {
    final blockedUploads = _queue.backgroundItems;
    for (final upload in blockedUploads) {
      try {
        final file = upload.file;
        final isStillLocked = await _uploadLocks.isLocked(
          file.localID!,
          ProcessType.background.toString(),
        );
        if (!isStillLocked) {
          final dbFile = await FilesDB.instance.getFile(file.generatedID!);
          final persistedState =
              "targetCollectionID=${upload.collectionID}, "
              "backgroundLockPresent=false, "
              "persistedFile=${dbFile != null}, "
              "uploadedFileID=${dbFile?.uploadedFileID}, "
              "updationTime=${dbFile?.updationTime}, "
              "persistedCollectionID=${dbFile?.collectionID}";
          if (dbFile?.uploadedFileID != null) {
            _logger.info(
              "Background upload success detected ${file.tag}: "
              "$persistedState",
            );
            _queue.complete(upload, dbFile!);
          } else {
            _logger.warning(
              "Background upload failure detected ${file.tag}: "
              "$persistedState",
            );
            // The upload is marked as in background but has no background lock.
            // Release any foreground lock and complete it with an error.
            final releasedForegroundLocks = await _uploadLocks.releaseLock(
              file.localID!,
              ProcessType.foreground.toString(),
            );
            if (releasedForegroundLocks > 0) {
              _logger.warning(
                "Released a foreground upload lock while reconciling "
                "${file.tag}: targetCollectionID=${upload.collectionID}",
              );
            }
            _queue.fail(upload, SilentlyCancelUploadsError());
          }
        }
      } catch (e, s) {
        _logger.severe(
          "Background upload status polling stopped while checking "
          "${upload.file.tag}: targetCollectionID=${upload.collectionID}",
          e,
          s,
        );
        rethrow;
      }
    }
    Future.delayed(kBlockedUploadsPollFrequency, () async {
      await _pollBackgroundUploadStatus();
    });
  }
}

enum ProcessType { background, foreground }
