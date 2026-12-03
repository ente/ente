import "dart:async";

import "package:logging/logging.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/gateways/files/file_data_gateway.dart";
import "package:photos/models/file/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/filedata/model/file_data.dart";
import "package:photos/utils/file_key.dart";
import "package:photos/utils/gzip.dart";
import "package:shared_preferences/shared_preferences.dart";

class FileDataService {
  final _logger = Logger("FileDataService");
  final SharedPreferences _prefs;
  final FileDataGateway _gateway;
  late Map<int, PreviewInfo> previewIds;
  Future<void>? _syncFDStatusFuture;

  FileDataService(this._prefs, this._gateway) {
    _logger.info("FileDataService constructor called");
    previewIds = <int, PreviewInfo>{};
  }

  // Update the local preview cache without syncing after every upload.
  void appendPreview(int id, String objectId, int objectSize) {
    if (previewIds.containsKey(id)) return;
    previewIds[id] = PreviewInfo(objectId: objectId, objectSize: objectSize);
  }

  Future<void> putFileData(EnteFile file, FileDataEntity data) async {
    data.validate();
    final ChaChaEncryptionResult encryptionResult = await gzipAndEncryptJson(
      data.remoteRawData,
      getFileKey(file),
    );

    try {
      await _gateway.putFileData(
        fileID: file.uploadedFileID!,
        type: data.type.toJson(),
        encryptedData: encryptionResult.encData,
        decryptionHeader: encryptionResult.header,
      );
    } catch (e, s) {
      _logger.severe("putDerivedMetaData failed", e, s);
      rethrow;
    }
  }

  Future<void> syncFDStatus() {
    final existing = _syncFDStatusFuture;
    if (existing != null) {
      _logger.info("syncFDStatus already running, joining existing run");
      return existing;
    }
    final future = _syncFDStatusInternal();
    _syncFDStatusFuture = future;
    return future.whenComplete(() {
      if (identical(_syncFDStatusFuture, future)) {
        _syncFDStatusFuture = null;
      }
    });
  }

  Future<void> _syncFDStatusInternal() async {
    if (isLocalGalleryMode) {
      _logger.fine("Skipping file data sync in local gallery mode");
      return;
    }
    try {
      bool hasMoreData = false;
      do {
        final lastTime = _prefs.getInt("fd.lastSyncTime") ?? 0;
        final res = await _gateway.getStatusDiff(lastUpdatedAt: lastTime);
        final data = (res["diff"] ?? []) as List;
        final List<FDStatus> result = [];
        int maxUpdatedAt = lastTime;
        for (var entry in data) {
          result.add(FDStatus.fromJson(entry));
          if (entry["updatedAt"] > maxUpdatedAt) {
            maxUpdatedAt = entry["updatedAt"];
          }
        }
        await MLDataDB.instance.putFDStatus(result);
        await _prefs.setInt("fd.lastSyncTime", maxUpdatedAt);
        _logger.info('found ${result.length} fd entries');
        hasMoreData = result.isNotEmpty;
        previewIds = await MLDataDB.instance.getFileIDsVidPreview();
      } while (hasMoreData);
    } catch (e) {
      if (previewIds.isEmpty) {
        previewIds = await MLDataDB.instance.getFileIDsVidPreview();
      }
      _logger.severe("Failed to syncDiff", e);
      rethrow;
    }
  }
}
