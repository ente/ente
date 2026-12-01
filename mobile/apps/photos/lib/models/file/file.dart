import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:photo_manager/photo_manager.dart';
import 'package:photos/core/constants.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/location/location.dart';
import "package:photos/models/metadata/capture_time.dart";
import "package:photos/models/metadata/file_magic.dart";
import "package:photos/module/download/file_url.dart";

//Todo: files with no location data have lat and long set to 0.0. This should ideally be null.
class EnteFile {
  int? generatedID;
  int? uploadedFileID;
  int? ownerID;
  int? collectionID;
  String? localID;
  String? title;
  String? deviceFolder;
  int? _creationTime;
  int? get creationTime => _creationTime;

  set creationTime(int? value) {
    _creationTime = value;
    _localCaptureTime = null;
  }

  int? modificationTime;
  int? updationTime;
  int? addedTime;
  Location? location;
  late FileType fileType;
  int? fileSubType;
  int? duration;
  String? exif;
  String? hash;
  int? metadataVersion;
  String? encryptedKey;
  String? keyDecryptionNonce;
  String? fileDecryptionHeader;
  String? thumbnailDecryptionHeader;
  String? metadataDecryptionHeader;
  int? fileSize;

  String? _mMdEncodedJson;
  String? get mMdEncodedJson => _mMdEncodedJson;

  set mMdEncodedJson(String? value) {
    if (_mMdEncodedJson == value) return;
    _mMdEncodedJson = value;
    _mmd = null;
  }

  int mMdVersion = 0;
  MagicMetadata? _mmd;

  MagicMetadata get magicMetadata =>
      _mmd ??= MagicMetadata.fromEncodedJson(mMdEncodedJson ?? '{}');

  set magicMetadata(MagicMetadata? val) => _mmd = val;

  String? _pubMmdEncodedJson;
  String? get pubMmdEncodedJson => _pubMmdEncodedJson;

  set pubMmdEncodedJson(String? value) {
    if (_pubMmdEncodedJson == value) return;
    _pubMmdEncodedJson = value;
    _pubMmd = null;
    _galleryMetadataDecoded = false;
    _localCaptureTime = null;
  }

  int pubMmdVersion = 0;
  PubMagicMetadata? _pubMmd;
  int _width = 0;
  int _height = 0;
  String? _captureDateTime;
  String? _captureOffsetTime;
  int? _editedTime;
  bool _galleryMetadataDecoded = false;
  int? _localCaptureTime;

  PubMagicMetadata? get pubMagicMetadata =>
      _pubMmd ??= PubMagicMetadata.fromEncodedJson(pubMmdEncodedJson ?? '{}');

  set pubMagicMetadata(PubMagicMetadata? val) {
    _pubMmd = val;
    _localCaptureTime = null;
    if (val == null) {
      _galleryMetadataDecoded = false;
      return;
    }
    _width = val.w ?? 0;
    _height = val.h ?? 0;
    _captureDateTime = val.dateTime;
    _captureOffsetTime = val.offsetTime;
    _editedTime = val.editedTime;
    _galleryMetadataDecoded = true;
  }

  // in Version 1, live photo hash is stored as zip's hash.
  // in V2: LivePhoto hash is stored as imgHash:vidHash
  // in V3: Safeguard for concurrent multipart uploads
  static const kCurrentMetadataVersion = 3;
  static const kMetadataSimplifiedEncVersion = 4;

  static final _logger = Logger('File');

  EnteFile();

  EnteFile.from(EnteFile file) {
    generatedID = file.generatedID;
    uploadedFileID = file.uploadedFileID;
    ownerID = file.ownerID;
    collectionID = file.collectionID;
    localID = file.localID;
    title = file.title;
    deviceFolder = file.deviceFolder;
    creationTime = file.creationTime;
    modificationTime = file.modificationTime;
    updationTime = file.updationTime;
    addedTime = file.addedTime;
    location = file.location;
    fileType = file.fileType;
    fileSubType = file.fileSubType;
    duration = file.duration;
    exif = file.exif;
    hash = file.hash;
    metadataVersion = file.metadataVersion;
    encryptedKey = file.encryptedKey;
    keyDecryptionNonce = file.keyDecryptionNonce;
    fileDecryptionHeader = file.fileDecryptionHeader;
    thumbnailDecryptionHeader = file.thumbnailDecryptionHeader;
    metadataDecryptionHeader = file.metadataDecryptionHeader;
    fileSize = file.fileSize;
    mMdEncodedJson = file.mMdEncodedJson;
    mMdVersion = file.mMdVersion;
    magicMetadata = file.magicMetadata;
    pubMmdEncodedJson = file.pubMmdEncodedJson;
    pubMmdVersion = file.pubMmdVersion;
    pubMagicMetadata = file.pubMagicMetadata;
    debugCaption = file.debugCaption;
  }

  Future<AssetEntity?> get getAsset {
    if (localID == null) {
      return Future.value(null);
    }
    return AssetEntity.fromId(localID!);
  }

  void applyMetadata(Map<String, dynamic> metadata) {
    localID = metadata["localID"];
    title = metadata["title"];
    deviceFolder = metadata["deviceFolder"];
    creationTime = metadata["creationTime"] ?? 0;
    modificationTime = metadata["modificationTime"] ?? creationTime;
    final latitude = double.tryParse(metadata["latitude"].toString());
    final longitude = double.tryParse(metadata["longitude"].toString());
    if (latitude == null || longitude == null) {
      location = null;
    } else {
      location = Location(latitude: latitude, longitude: longitude);
    }
    fileType = getFileType(metadata["fileType"] ?? -1);
    fileSubType = metadata["subType"] ?? -1;
    duration = metadata["duration"] ?? 0;
    exif = metadata["exif"];
    hash = metadata["hash"];
    // handle past live photos upload from web client
    if (hash == null &&
        fileType == FileType.livePhoto &&
        metadata.containsKey('imageHash') &&
        metadata.containsKey('videoHash')) {
      hash =
          '${metadata['imageHash']}$kLivePhotoHashSeparator${metadata['videoHash']}';
    }
    metadataVersion = metadata["version"] ?? 0;
  }

  Map<String, dynamic> get metadata {
    final metadata = <String, dynamic>{};
    metadata["localID"] = isSharedMediaToAppSandbox ? null : localID;
    metadata["title"] = title;
    metadata["deviceFolder"] = deviceFolder;
    metadata["creationTime"] = creationTime;
    metadata["modificationTime"] = modificationTime;
    metadata["fileType"] = fileType.index;
    if (location != null &&
        location!.latitude != null &&
        location!.longitude != null) {
      metadata["latitude"] = location!.latitude;
      metadata["longitude"] = location!.longitude;
    }
    if (fileSubType != null) {
      metadata["subType"] = fileSubType;
    }
    if (duration != null) {
      metadata["duration"] = duration;
    }
    if (hash != null) {
      metadata["hash"] = hash;
    }
    if (metadataVersion != null) {
      metadata["version"] = metadataVersion;
    }
    return metadata;
  }

  String get downloadUrl =>
      FileUrl.getLegacyUrl(uploadedFileID!, FileUrlType.download);

  String? get caption {
    return pubMagicMetadata?.caption;
  }

  String? debugCaption;

  String get displayName {
    if (pubMagicMetadata != null && pubMagicMetadata!.editedName != null) {
      return pubMagicMetadata!.editedName!;
    }
    if (title == null && kDebugMode) _logger.severe('File title is null');
    return title ?? '';
  }

  int get height {
    _decodeGalleryMetadata();
    return _height;
  }

  int get width {
    _decodeGalleryMetadata();
    return _width;
  }

  int get localCaptureTime {
    cacheLocalCaptureTime();
    return _localCaptureTime!;
  }

  void cacheLocalCaptureTime() {
    _localCaptureTime ??= _resolveLocalCaptureTime();
  }

  DateTime get localCaptureDateTime => wallClockDateTime(localCaptureTime);

  bool get hasTrustedCaptureDateTime {
    _decodeGalleryMetadata();
    return trustedCaptureWallClock(
          dateTime: _captureDateTime,
          offsetTime: _captureOffsetTime,
          editedTime: _editedTime,
        ) !=
        null;
  }

  bool get hasCaptureTime {
    if (creationTime == null) return false;
    if (creationTime != 0) return true;
    _decodeGalleryMetadata();
    return (_editedTime ?? 0) != 0 || hasTrustedCaptureDateTime;
  }

  int _resolveLocalCaptureTime() {
    _decodeGalleryMetadata();
    return resolveLocalCaptureTime(
      dateTime: _captureDateTime,
      offsetTime: _captureOffsetTime,
      editedTime: _editedTime,
      creationTime: creationTime ?? 0,
    );
  }

  void _decodeGalleryMetadata() {
    if (_galleryMetadataDecoded) return;
    if (_pubMmd != null) {
      _width = _pubMmd!.w ?? 0;
      _height = _pubMmd!.h ?? 0;
      _captureDateTime = _pubMmd!.dateTime;
      _captureOffsetTime = _pubMmd!.offsetTime;
      _editedTime = _pubMmd!.editedTime;
    } else {
      _width = 0;
      _height = 0;
      _captureDateTime = null;
      _captureOffsetTime = null;
      _editedTime = null;
      try {
        final metadata = jsonDecode(pubMmdEncodedJson ?? '{}');
        if (metadata is Map<String, dynamic>) {
          _width =
              PubMagicMetadata.safeParseInt(metadata[widthKey], widthKey) ?? 0;
          _height =
              PubMagicMetadata.safeParseInt(metadata[heightKey], heightKey) ??
              0;
          final dateTime = metadata[dateTimeKey];
          _captureDateTime = dateTime is String ? dateTime : null;
          final offsetTime = metadata[offsetTimeKey];
          _captureOffsetTime = offsetTime is String ? offsetTime : null;
          _editedTime = PubMagicMetadata.safeParseInt(
            metadata[editTimeKey],
            editTimeKey,
          );
        }
      } on FormatException catch (error, stackTrace) {
        _logger.severe(
          "Failed to decode public metadata for file $tag",
          error,
          stackTrace,
        );
      }
    }
    _galleryMetadataDecoded = true;
  }

  bool get hasDimensions {
    return height != 0 && width != 0;
  }

  bool get isRemoteOnlyFile => localID == null && uploadedFileID != null;

  bool get isUploaded {
    return uploadedFileID != null;
  }

  bool get isSharedMediaToAppSandbox {
    return localID != null && localID!.startsWith(sharedMediaIdentifier);
  }

  bool get hasLocation {
    return location != null &&
        ((location!.longitude ?? 0) != 0 || (location!.latitude ?? 0) != 0);
  }

  @override
  String toString() {
    return '''File(generatedID: $generatedID, localID: $localID, title: $title, 
      type: $fileType, uploadedFileId: $uploadedFileID, modificationTime: $modificationTime, 
      ownerID: $ownerID, collectionID: $collectionID, updationTime: $updationTime)''';
  }

  // Soft refreshes mutate in place because gallery groups retain this object.
  void applyUploadedData(EnteFile uploadedFile) {
    uploadedFileID = uploadedFile.uploadedFileID;
    collectionID = uploadedFile.collectionID;
    updationTime = uploadedFile.updationTime;
    ownerID = uploadedFile.ownerID;
    encryptedKey = uploadedFile.encryptedKey;
    keyDecryptionNonce = uploadedFile.keyDecryptionNonce;
    fileDecryptionHeader = uploadedFile.fileDecryptionHeader;
    thumbnailDecryptionHeader = uploadedFile.thumbnailDecryptionHeader;
    metadataDecryptionHeader = uploadedFile.metadataDecryptionHeader;
    if (uploadedFile.metadataVersion != null) {
      metadataVersion = uploadedFile.metadataVersion;
    }
    if (uploadedFile.fileSize != null) {
      fileSize = uploadedFile.fileSize;
    }
    if (uploadedFile.pubMmdEncodedJson != null) {
      pubMmdEncodedJson = uploadedFile.pubMmdEncodedJson;
      pubMmdVersion = uploadedFile.pubMmdVersion;
    }
  }

  @override
  bool operator ==(Object o) {
    if (identical(this, o)) return true;

    return o is EnteFile &&
        o.generatedID == generatedID &&
        o.uploadedFileID == uploadedFileID &&
        o.localID == localID;
  }

  @override
  int get hashCode {
    return generatedID.hashCode ^ uploadedFileID.hashCode ^ localID.hashCode;
  }

  String get tag {
    return "local_" +
        localID.toString() +
        ":remote_" +
        uploadedFileID.toString() +
        ":generated_" +
        generatedID.toString();
  }

  String cacheKey() {
    // todo: Neeraj: 19thJuly'22: evaluate and add fileHash as the key?
    return localID ?? uploadedFileID?.toString() ?? generatedID.toString();
  }

  EnteFile copyWith({
    int? generatedID,
    int? uploadedFileID,
    int? ownerID,
    int? collectionID,
    String? localID,
    String? title,
    String? deviceFolder,
    int? creationTime,
    int? modificationTime,
    int? updationTime,
    int? addedTime,
    Location? location,
    FileType? fileType,
    int? fileSubType,
    int? duration,
    String? exif,
    String? hash,
    int? metadataVersion,
    String? encryptedKey,
    String? keyDecryptionNonce,
    String? fileDecryptionHeader,
    String? thumbnailDecryptionHeader,
    String? metadataDecryptionHeader,
    int? fileSize,
    String? mMdEncodedJson,
    int? mMdVersion,
    MagicMetadata? magicMetadata,
    String? pubMmdEncodedJson,
    int? pubMmdVersion,
    PubMagicMetadata? pubMagicMetadata,
  }) {
    return EnteFile()
      ..generatedID = generatedID ?? this.generatedID
      ..uploadedFileID = uploadedFileID ?? this.uploadedFileID
      ..ownerID = ownerID ?? this.ownerID
      ..collectionID = collectionID ?? this.collectionID
      ..localID = localID ?? this.localID
      ..title = title ?? this.title
      ..deviceFolder = deviceFolder ?? this.deviceFolder
      ..creationTime = creationTime ?? this.creationTime
      ..modificationTime = modificationTime ?? this.modificationTime
      ..updationTime = updationTime ?? this.updationTime
      ..addedTime = addedTime ?? this.addedTime
      ..location = location ?? this.location
      ..fileType = fileType ?? this.fileType
      ..fileSubType = fileSubType ?? this.fileSubType
      ..duration = duration ?? this.duration
      ..exif = exif ?? this.exif
      ..hash = hash ?? this.hash
      ..metadataVersion = metadataVersion ?? this.metadataVersion
      ..encryptedKey = encryptedKey ?? this.encryptedKey
      ..keyDecryptionNonce = keyDecryptionNonce ?? this.keyDecryptionNonce
      ..fileDecryptionHeader = fileDecryptionHeader ?? this.fileDecryptionHeader
      ..thumbnailDecryptionHeader =
          thumbnailDecryptionHeader ?? this.thumbnailDecryptionHeader
      ..metadataDecryptionHeader =
          metadataDecryptionHeader ?? this.metadataDecryptionHeader
      ..fileSize = fileSize ?? this.fileSize
      ..mMdEncodedJson = mMdEncodedJson ?? this.mMdEncodedJson
      ..mMdVersion = mMdVersion ?? this.mMdVersion
      ..magicMetadata = magicMetadata ?? this.magicMetadata
      ..pubMmdEncodedJson = pubMmdEncodedJson ?? this.pubMmdEncodedJson
      ..pubMmdVersion = pubMmdVersion ?? this.pubMmdVersion
      ..pubMagicMetadata = pubMagicMetadata ?? this.pubMagicMetadata;
  }
}
