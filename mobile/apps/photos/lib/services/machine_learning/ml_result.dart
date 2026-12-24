import "package:logging/logging.dart";
import 'package:photos/models/ml/ml_typedefs.dart';
import 'package:photos/services/machine_learning/face_ml/face_alignment/alignment_result.dart';
import 'package:photos/services/machine_learning/face_ml/face_detection/detection.dart';
import "package:photos/src/rust/api/ml_indexing_api.dart" show MlAnalysis;

class MLResult {
  final int fileId;
  final MlAnalysis analysis;
  final bool facesRan;
  final bool clipRan;
  List<PetFaceResult>? petFaces;
  List<PetBodyResult>? petBodies;

  // Bitmask attached to remotely stored embeddings, describing the runtime and
  // execution providers used to produce this result.
  final int remoteFlags;

  bool get ranML => facesRan || clipRan || petsRan;
  bool get petsRan => petFaces != null || petBodies != null;

  MLResult({
    required this.fileId,
    required this.analysis,
    required this.facesRan,
    required this.clipRan,
    required this.remoteFlags,
  });
}

T getFileIdFromFaceId<T extends Object>(String faceId) {
  final String faceIdSplit = faceId.substring(0, faceId.indexOf('_'));
  try {
    if (T == int) {
      return int.parse(faceIdSplit) as T;
    }
    if (T == String) {
      return faceIdSplit as T;
    }
  } catch (e) {
    Logger("FaceID").severe("Error parsing faceId: $faceId with type $T", e);
  }
  throw ArgumentError("Unsupported type: $T");
}

int? tryGetFileIdFromFaceId(String faceId) {
  try {
    return int.tryParse(faceId.substring(0, faceId.indexOf('_')));
  } catch (e, s) {
    Logger("FaceID").severe("Error parsing faceId: $faceId", e, s);
    return null;
  }
}

class PetFaceResult {
  final FaceDetectionRelative detection;
  final AlignmentResult alignment;
  final int species;
  final Embedding embedding;
  final int fileId;
  final String petFaceId;

  PetFaceResult({
    required this.fileId,
    required this.petFaceId,
    required this.detection,
    required this.alignment,
    required this.species,
    required this.embedding,
  });

  Map<String, dynamic> toJson() => {
    'detection': detection.toJson(),
    'alignment': alignment.toJson(),
    'species': species,
    'embedding': embedding,
    'fileId': fileId,
    'petFaceId': petFaceId,
  };

  static PetFaceResult fromJson(Map<String, dynamic> json) {
    return PetFaceResult(
      detection: FaceDetectionRelative.fromJson(json['detection']),
      alignment: AlignmentResult.fromJson(json['alignment']),
      species: json['species'],
      embedding: Embedding.from(json['embedding']),
      fileId: json['fileId'],
      petFaceId: json['petFaceId'],
    );
  }
}

class PetBodyResult {
  final List<double> boxXyxy;
  final double score;
  final int cocoClass;
  final String petBodyId;
  final Embedding embedding;

  PetBodyResult({
    required this.boxXyxy,
    required this.score,
    required this.cocoClass,
    required this.petBodyId,
    required this.embedding,
  });

  Map<String, dynamic> toJson() => {
    'boxXyxy': boxXyxy,
    'score': score,
    'cocoClass': cocoClass,
    'petBodyId': petBodyId,
    'embedding': embedding,
  };

  static PetBodyResult fromJson(Map<String, dynamic> json) {
    return PetBodyResult(
      boxXyxy: (json['boxXyxy'] as List)
          .map((e) => (e as num).toDouble())
          .toList(),
      score: (json['score'] as num).toDouble(),
      cocoClass: json['cocoClass'],
      petBodyId: json['petBodyId'],
      embedding: Embedding.from(json['embedding']),
    );
  }
}
