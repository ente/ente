import 'dart:async';
import "dart:io";
import 'dart:typed_data';

import 'package:ente_crypto/ente_crypto.dart';
import 'package:ente_photos_platform/ente_photos_platform.dart';
import "package:ente_pure_utils/ente_pure_utils.dart"
    show deleteFileSystemEntityIfPresent;
import "package:exif_reader/exif_reader.dart";
import 'package:logging/logging.dart';
import 'package:native_video_editor/native_video_editor.dart';
import 'package:path/path.dart';
import 'package:photo_manager/photo_manager.dart';
import "package:photos/core/configuration.dart";
import 'package:photos/core/constants.dart';
import 'package:photos/core/error-reporting/super_logging.dart';
import 'package:photos/core/errors.dart';
import "package:photos/models/ffmpeg/ffprobe_props.dart";
import "package:photos/models/file/extensions/file_props.dart";
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import "package:photos/models/location/location.dart";
import 'package:photos/module/download/file.dart';
import 'package:photos/module/download/thumbnail.dart';
import 'package:photos/module/live_photo/upload.dart';
import "package:photos/module/metadata/exif.dart";
import 'package:photos/module/metadata/location.dart';
import "package:photos/module/metadata/video.dart";
import 'package:photos/module/upload/model/media_upload_data.dart';
import "package:photos/module/upload/upload_artifact.dart";
import "package:photos/module/upload/video_dimensions.dart";
import "package:photos/services/sync/origin_fetch_tracker.dart";
import "package:photos/src/rust/api/motion_photo_api.dart";
import "package:photos/utils/apple_photos_errors.dart";
import "package:photos/utils/device_storage_error.dart";
import "package:photos/utils/image_util.dart";
import 'package:sentry_flutter/sentry_flutter.dart';
import "package:uuid/uuid.dart";

final _logger = Logger("UploadData");
var _reportedOriginStageFailure = false;
var _reportedOriginStageSuccess = false;

Future<MediaUploadData> getUploadDataFromEnteFile(EnteFile file) async {
  if (file.isSharedMediaToAppSandbox) {
    return await _getMediaUploadDataFromAppCache(file);
  } else {
    return await _getMediaUploadDataFromAssetFile(file);
  }
}

Future<String> getFileContentIdentity(EnteFile file) async {
  if (file.isSharedMediaToAppSandbox) {
    final sourceFile = File(getSharedMediaFilePath(file));
    if (!sourceFile.existsSync()) {
      throw InvalidFileError(
        "source missing in sandbox",
        InvalidReason.sourceFileMissing,
      );
    }
    return CryptoUtil.bin2base64(await CryptoUtil.getHash(sourceFile));
  }

  final asset = await _getAsset(file);
  final sourceFile = await _getOriginFile(asset, file);
  try {
    final sourceHash = CryptoUtil.bin2base64(
      await CryptoUtil.getHash(sourceFile),
    );
    if (file.fileType == FileType.livePhoto && Platform.isIOS) {
      return await getLivePhotoFileHash(file, sourceHash);
    }
    return sourceHash;
  } finally {
    if (Platform.isIOS ||
        isStagedOriginArtifactPath(
          sourceFile.path,
          tempDirectory: Configuration.instance.getTempDirectory(),
        )) {
      final deleted = await deleteFileSystemEntityIfPresent(sourceFile);
      if (!deleted) {
        _logger.info(
          "Origin file was already removed after content identity check: ${sourceFile.path}",
        );
      }
    }
  }
}

Future<MediaUploadData> _getMediaUploadDataFromAssetFile(EnteFile file) async {
  File? sourceFile;
  Uint8List? thumbnailData;
  bool isDeleted;
  String fileHash;
  Map<String, IfdTag>? exifData;
  String? cameraMake;
  String? cameraModel;
  FFProbeProps? videoProps;

  final asset = await _getAsset(file);
  file.fileSubType = asset.subtype;
  if (file.fileType == FileType.video) {
    file.duration = asset.duration;
  }
  sourceFile = await _getOriginFile(asset, file);
  try {
    if (shouldReadExif(file)) {
      exifData = await tryExifFromFile(sourceFile);
      if (exifData != null) {
        cameraMake = extractPrintableExifValue(exifData['Image Make']);
        cameraModel = extractPrintableExifValue(exifData['Image Model']);
      }
    }
    if (file.fileType == FileType.video) {
      videoProps = await getVideoProps(sourceFile);
    }
    await _decorateEnteFileData(file, asset, sourceFile, exifData, videoProps);
    fileHash = CryptoUtil.bin2base64(await CryptoUtil.getHash(sourceFile));

    if (file.fileType == FileType.livePhoto && Platform.isIOS) {
      final livePhoto = await prepareLivePhotoForUpload(
        file,
        sourceFile,
        fileHash,
      );
      sourceFile = livePhoto.sourceFile;
      fileHash = livePhoto.fileHash;
    }

    thumbnailData = await _getThumbnailForUpload(asset, file);
    isDeleted = !(await asset.exists);
    int? h, w;
    if (file.fileType == FileType.video) {
      final dimensions = await getVideoUploadDimensions(sourceFile);
      w = dimensions?.width;
      h = dimensions?.height;
    } else if (asset.width != 0 && asset.height != 0) {
      w = asset.width;
      h = asset.height;
      if (Platform.isAndroid &&
          file.fileType == FileType.image &&
          shouldSwapDimensionsForExifOrientation(exifData)) {
        final temp = w;
        w = h;
        h = temp;
      }
    }
    int? motionPhotoStartingIndex;
    if (Platform.isAndroid && asset.type == AssetType.image) {
      try {
        final videoIndex = await getMotionVideoIndex(filePath: sourceFile.path);
        motionPhotoStartingIndex = videoIndex?.start.toInt();
      } catch (e) {
        _logger.severe('error while detecthing motion photo start index', e);
      }
    }
    return MediaUploadData(
      sourceFile: sourceFile,
      thumbnail: thumbnailData,
      isDeleted: isDeleted,
      fileHash: fileHash,
      derivedMetadata: DerivedMediaMetadata(
        height: h,
        width: w,
        cameraMake: cameraMake,
        cameraModel: cameraModel,
        motionPhotoStartIndex: motionPhotoStartingIndex,
        exifData: exifData,
        videoCaptureTime: videoCaptureTime(videoProps),
      ),
    );
  } catch (_) {
    if (Platform.isIOS ||
        isStagedOriginArtifactPath(
          sourceFile!.path,
          tempDirectory: Configuration.instance.getTempDirectory(),
        )) {
      final deleted = await deleteFileSystemEntityIfPresent(sourceFile!);
      if (!deleted) {
        _logger.info(
          "Origin file was already removed after upload prep failure: ${sourceFile.path}",
        );
      }
    }
    rethrow;
  }
}

Future<AssetEntity> _getAsset(EnteFile file) async {
  // The timeout safeguards against
  // https://github.com/CaiJingLong/flutter_photo_manager/issues/467.
  final asset = await file.getAsset
      .timeout(const Duration(seconds: 3))
      .catchError((e) async {
        if (e is TimeoutException) {
          _logger.info("Asset fetch timed out for " + file.toString());
          return await file.getAsset;
        }
        throw e;
      });
  if (asset == null) {
    throw InvalidFileError("", InvalidReason.assetDeleted);
  }
  if (asset.isTrashed) {
    throw InvalidFileError("id: ${file.localID}", InvalidReason.assetTrashed);
  }
  _assertFileType(asset, file);
  return asset;
}

Future<File> _getOriginFile(AssetEntity asset, EnteFile file) async {
  if (Platform.isIOS) {
    final modifiedDateSecond = asset.modifiedDateSecond;
    originFetchTracker.record(
      localID: file.localID,
      modificationTime: modifiedDateSecond == null
          ? null
          : modifiedDateSecond * Duration.microsecondsPerSecond,
    );
  }
  File? sourceFile;
  try {
    sourceFile = await asset.originFile
        .timeout(const Duration(seconds: 15))
        .catchError((e) async {
          if (e is TimeoutException) {
            _logger.info("Origin file fetch timed out for " + file.tag);
            return await asset.originFile;
          }
          throw e;
        });
  } catch (e) {
    if (isPHPhotosNetworkError(e)) {
      throw InvalidFileError(
        phPhotosResourceUnavailableReason,
        InvalidReason.photosResourceUnavailable,
      );
    }
    rethrow;
  }
  if (sourceFile == null || !sourceFile.existsSync()) {
    throw InvalidFileError(
      "id: ${file.localID}",
      InvalidReason.sourceFileMissing,
    );
  }
  if (!Platform.isAndroid) {
    return sourceFile;
  }
  try {
    final handle = await sourceFile.open(mode: FileMode.read);
    await handle.close();
    return sourceFile;
  } on PathAccessException catch (originalError, originalStack) {
    final localID = asset.id;
    final uniqueID = '${const Uuid().v4()}_${file.generatedID ?? 'local'}';
    final stagedPath = join(
      Configuration.instance.getTempDirectory(),
      '$uploadTempFilePrefix$uniqueID$uploadStagedOriginSuffix',
    );
    final String? stagedFilePath;
    try {
      stagedFilePath = await LocalMediaClient.instance.stageOriginFile(
        localID: localID,
        targetPath: stagedPath,
      );
    } catch (stageError, stageStack) {
      if ('$stageError'.contains('ENOSPC') ||
          '$stageError'.contains('No space left on device')) {
        throw const DeviceStorageFullException();
      }
      _logOriginStageFailure(localID, stageError, stageStack);
      Error.throwWithStackTrace(originalError, originalStack);
    }
    if (stagedFilePath == null) {
      Error.throwWithStackTrace(originalError, originalStack);
    }
    _logger.info('Staged origin file via ContentResolver for localID=$localID');
    if (!_reportedOriginStageSuccess) {
      _reportedOriginStageSuccess = true;
      if (SuperLogging.sentryIsEnabled) {
        Sentry.captureMessage(
          'Staged origin file via ContentResolver',
          level: SentryLevel.info,
        ).ignore();
      }
    }
    return File(stagedFilePath);
  }
}

void _logOriginStageFailure(String localID, Object error, StackTrace stack) {
  if (!_reportedOriginStageFailure) {
    _reportedOriginStageFailure = true;
    _logger.severe(
      'ContentResolver origin staging failed for localID=$localID',
      error,
      stack,
    );
  } else {
    _logger.info(
      'ContentResolver origin staging failed for localID=$localID: $error',
    );
  }
}

Future<Uint8List?> _getThumbnailForUpload(
  AssetEntity asset,
  EnteFile file,
) async {
  try {
    final Uint8List? thumbnailData = await asset.thumbnailDataWithSize(
      const ThumbnailSize(thumbnailLargeSize, thumbnailLargeSize),
      quality: thumbnailQuality,
    );
    if (thumbnailData == null) {
      if (asset.type == AssetType.video) {
        return null;
      }
      throw InvalidFileError(
        "no thumbnail : ${file.fileType} ${file.tag}",
        InvalidReason.thumbnailMissing,
      );
    }
    return await compressThumbnailToSizeLimit(thumbnailData);
  } catch (e) {
    if (isDeviceStorageFullError(e)) {
      rethrow;
    }
    final String errMessage =
        "thumbErr for ${file.fileType}, ${extension(file.displayName)} ${file.tag}";
    _logger.warning(errMessage, e);
    if (asset.type == AssetType.video) {
      return null;
    }
    throw InvalidFileError(errMessage, InvalidReason.thumbnailMissing);
  }
}

// iOS Photos can turn a Live Photo into a regular image after import.
void _assertFileType(AssetEntity asset, EnteFile file) {
  final assetType = fileTypeFromAsset(asset);
  if (assetType == file.fileType) {
    return;
  }
  if (Platform.isIOS || Platform.isMacOS) {
    if (assetType == FileType.image && file.fileType == FileType.livePhoto) {
      throw InvalidFileError(
        'id ${asset.id}',
        InvalidReason.livePhotoToImageTypeChanged,
      );
    } else if (assetType == FileType.livePhoto &&
        file.fileType == FileType.image) {
      throw InvalidFileError(
        'id ${asset.id}',
        InvalidReason.imageToLivePhotoTypeChanged,
      );
    }
  }
  throw InvalidFileError(
    'fileType mismatch for id ${asset.id} assetType $assetType fileType ${file.fileType}',
    InvalidReason.unknown,
  );
}

Future<void> _decorateEnteFileData(
  EnteFile file,
  AssetEntity asset,
  File sourceFile,
  Map<String, IfdTag>? exifData,
  FFProbeProps? videoProps,
) async {
  // Fetch missing Android Q+ location data lazily during upload.
  if (!file.hasLocation) {
    final latLong = await asset.latlngAsync();
    if (latLong != null) {
      file.location = Location(
        latitude: latLong.latitude,
        longitude: latLong.longitude,
      );
    }
  }
  if (file.isVideo) {
    _applyVideoLocation(file, videoProps);
  } else {
    await updateLocationFromEmbeddedMetadata(file, sourceFile, exifData);
  }
  if (Platform.isIOS) {
    final originalTitle = await asset.titleAsync;
    if (originalTitle.isNotEmpty) {
      file.title = originalTitle;
      return;
    }
  }
  if (file.title == null || file.title!.isEmpty) {
    _logger.warning("Title was missing ${file.tag}");
    file.title = await asset.titleAsync;
  }
}

Future<MediaUploadData> _getMediaUploadDataFromAppCache(EnteFile file) async {
  File sourceFile;
  Uint8List? thumbnailData;
  Map<String, IfdTag>? exifData;
  String? cameraMake;
  String? cameraModel;
  FFProbeProps? videoProps;
  const bool isDeleted = false;
  final localPath = getSharedMediaFilePath(file);
  sourceFile = File(localPath);
  if (!sourceFile.existsSync()) {
    _logger.warning("File doesn't exist in app sandbox");
    throw InvalidFileError(
      "source missing in sandbox",
      InvalidReason.sourceFileMissing,
    );
  }
  final thumbnailResult = await _getAppCacheThumbnailForUpload(file);
  thumbnailData = thumbnailResult.data;
  final fileHash = CryptoUtil.bin2base64(await CryptoUtil.getHash(sourceFile));
  ({int width, int height})? dimensions;
  if (file.fileType == FileType.image) {
    dimensions = await getImageDimensions(imagePath: localPath);
    exifData = await tryExifFromFile(sourceFile);
    if (exifData != null) {
      cameraMake = extractPrintableExifValue(exifData['Image Make']);
      cameraModel = extractPrintableExifValue(exifData['Image Model']);
      if (!file.hasLocation) {
        final exifLocation = locationFromExif(exifData);
        if (Location.isValidLocation(exifLocation)) {
          file.location = exifLocation;
        }
      }
    }
  } else if (file.fileType == FileType.video) {
    dimensions = await getVideoUploadDimensions(
      sourceFile,
      sourceVideoInfo: thumbnailResult.videoInfo,
    );
    videoProps = await getVideoProps(sourceFile);
    _applyVideoLocation(file, videoProps);
  }
  return MediaUploadData(
    sourceFile: sourceFile,
    thumbnail: thumbnailData,
    isDeleted: isDeleted,
    fileHash: fileHash,
    derivedMetadata: DerivedMediaMetadata(
      height: dimensions?.height,
      width: dimensions?.width,
      cameraMake: cameraMake,
      cameraModel: cameraModel,
      exifData: exifData,
      videoCaptureTime: videoCaptureTime(videoProps),
    ),
  );
}

void _applyVideoLocation(EnteFile file, FFProbeProps? videoProps) {
  final location = videoProps?.location;
  if (Platform.isAndroid && !file.hasLocation && location != null) {
    file.location = location;
  }
}

Future<({Uint8List? data, NativeVideoInfo? videoInfo})>
_getAppCacheThumbnailForUpload(EnteFile file) async {
  try {
    if (file.fileType == FileType.video) {
      final result = await getVideoThumbnailFromInAppCacheFile(file);
      return (data: result?.data, videoInfo: result?.info);
    }
    return (data: await getThumbnailFromInAppCacheFile(file), videoInfo: null);
  } catch (e, s) {
    _logger.warning("failed to generate thumbnail", e, s);
    if (file.fileType == FileType.video) {
      return (data: null, videoInfo: null);
    }
    throw InvalidFileError(
      "thumbnail failed for appCache fileType: ${file.fileType.toString()}",
      InvalidReason.thumbnailMissing,
    );
  }
}
