import "package:photos/models/ml/ml_versions.dart";

class ClipEmbedding {
  final int fileID;
  final List<double> embedding;
  int version;

  bool get isEmpty => embedding.isEmpty;

  ClipEmbedding({
    required this.fileID,
    required this.embedding,
    required this.version,
  });

  factory ClipEmbedding.empty(int fileID) {
    return ClipEmbedding(
      fileID: fileID,
      embedding: <double>[],
      version: clipMlVersion,
    );
  }
}
