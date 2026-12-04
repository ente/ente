import "package:photos/models/ml/face/detection.dart";
import 'package:photos/services/machine_learning/face_ml/face_filtering/face_filtering_constants.dart';

class FileInfo {
  int? imageWidth;
  int? imageHeight;
  FileInfo({this.imageWidth, this.imageHeight});
}

class Face {
  final String faceID;
  final List<double> embedding;
  Detection detection;
  final double score;
  final double blur;

  FileInfo? fileInfo;
  final int fileID;

  bool get isBlurry => blur < kLaplacianHardThreshold;

  bool get hasHighScore => score > kMinimumQualityFaceScore;

  bool get isHighQuality => (!isBlurry) && hasHighScore;

  Face(
    this.faceID,
    this.fileID,
    this.embedding,
    this.score,
    this.detection,
    this.blur, {
    this.fileInfo,
  });

  factory Face.empty(int fileID, {bool error = false}) {
    return Face(
      "${fileID}_0_0_0_0",
      fileID,
      <double>[],
      error ? -1.0 : 0.0,
      Detection.empty(),
      0.0,
    );
  }

  // Keep toJson minimal and in sync with desktop. Derive fields such as fileID
  // from the serialized values.
  Map<String, dynamic> toJson() => {
    'faceID': faceID,
    'embedding': embedding,
    'detection': detection.toJson(),
    'score': score,
    'blur': blur,
  };
}
