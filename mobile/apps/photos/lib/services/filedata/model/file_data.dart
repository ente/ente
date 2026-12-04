import "package:photos/models/ml/face/face.dart";

const _faceKey = 'face';
const _clipKey = 'clip';

enum DataType {
  mlData('mldata');

  final String value;
  const DataType(this.value);

  String toJson() => value;
}

class FileDataEntity {
  final int fileID;
  final Map<String, dynamic> remoteRawData;
  final DataType type;

  FileDataEntity(this.fileID, this.remoteRawData, this.type);

  void validate() {
    if (type == DataType.mlData) {
      if (remoteRawData[_faceKey] == null) {
        throw Exception('Face embedding is null');
      }
      if (remoteRawData[_clipKey] == null) {
        throw Exception('Clip embedding is null');
      }
    } else {
      throw Exception('Invalid type ${type.value}');
    }
  }

  static FileDataEntity empty(int fileID, DataType type) {
    final Map<String, dynamic> json = {};
    return FileDataEntity(fileID, json, type);
  }

  void putFace(RemoteFaceEmbedding faceEmbedding) {
    assert(type == DataType.mlData, 'Invalid type ${type.value}');
    remoteRawData[_faceKey] = faceEmbedding.toJson();
  }

  void putClip(RemoteClipEmbedding clipEmbedding) {
    assert(type == DataType.mlData, 'Invalid type ${type.value}');
    remoteRawData[_clipKey] = clipEmbedding.toJson();
  }

  bool get hasFace => remoteRawData[_faceKey] != null;

  bool get hasClip => remoteRawData[_clipKey] != null;
}

class RemoteFaceEmbedding {
  final List<Face> faces;
  final int version;
  final String client;
  final int height;
  final int width;

  // Bits are defined in ml_versions.dart; absent on the wire means legacy 0.
  final int flags;

  RemoteFaceEmbedding(
    this.faces,
    this.version, {
    required this.client,
    required this.height,
    required this.width,
    this.flags = 0,
  });

  Map<String, dynamic> toJson() => {
    'faces': faces.map((x) => x.toJson()).toList(),
    'version': version,
    'client': client,
    'height': height,
    'width': width,
    if (flags != 0) 'flags': flags,
  };
}

class RemoteClipEmbedding {
  final int version;
  final String client;
  final List<double> embedding;

  // Bits are defined in ml_versions.dart; absent on the wire means legacy 0.
  final int flags;

  RemoteClipEmbedding(
    this.embedding, {
    required this.version,
    required this.client,
    this.flags = 0,
  });

  Map<String, dynamic> toJson() => {
    'embedding': embedding,
    'version': version,
    'client': client,
    if (flags != 0) 'flags': flags,
  };
}

class FDStatus {
  final int fileID;
  final int userID;
  final String type;
  final bool isDeleted;
  final int size;
  final int updatedAt;
  final String? objectID;
  final String? objectNonce;
  FDStatus({
    required this.fileID,
    required this.userID,
    required this.type,
    required this.size,
    required this.updatedAt,
    this.isDeleted = false,
    this.objectID,
    this.objectNonce,
  });

  factory FDStatus.fromJson(Map<String, dynamic> json) {
    return FDStatus(
      fileID: json['fileID'] as int,
      userID: json['userID'] as int,
      type: json['type'] as String,
      isDeleted: json['isDeleted'] as bool? ?? false,
      size: json['size'] as int,
      objectID: json['objectID'] as String?,
      objectNonce: json['objectNonce'] as String?,
      updatedAt: json['updatedAt'] as int,
    );
  }
}

class PreviewInfo {
  final String objectId;
  final int objectSize;
  String? nonce;
  PreviewInfo({required this.objectId, required this.objectSize, this.nonce});
}
