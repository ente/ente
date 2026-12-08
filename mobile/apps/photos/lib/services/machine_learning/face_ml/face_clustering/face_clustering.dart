import "package:logging/logging.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/store_face_clustering.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";

enum FaceClusteringResult { completed, stale, stopped }

const int kMaxStaleFaceClusteringAttempts = 3;

abstract class FaceClustering {
  static FaceClustering get instance => StoreFaceClustering.instance;
  static FaceClustering get localGalleryInstance =>
      StoreFaceClustering.localGalleryInstance;

  Future<BigInt?> getClusterMutationEpoch();

  Future<FaceClusteringResult> clusterAllFaces({
    required Map<int, int> fileIDToCreationTime,
    required Map<String, List<String>> rejectedClusterIDsByFaceID,
    required MlRunControl control,
    BigInt? expectedEpoch,
  });

  Future<Map<String, String>> reclusterFaces(
    List<String> faceIDs, {
    required Map<int, int> fileIDToCreationTime,
    required double distanceThreshold,
  });
}

Future<bool> runFaceClusteringWithStaleRetry({
  required MlRunControl control,
  required Future<void> Function() syncFeedback,
  required Future<BigInt?> Function() getClusterMutationEpoch,
  required Future<Map<String, List<String>>> Function() loadRejectedClusters,
  required Future<Map<int, int>> Function() loadFileCreationTimes,
  required Future<FaceClusteringResult> Function({
    required Map<int, int> fileIDToCreationTime,
    required Map<String, List<String>> rejectedClusterIDsByFaceID,
    required MlRunControl control,
    BigInt? expectedEpoch,
  })
  clusterAllFaces,
  Logger? logger,
}) async {
  for (var attempt = 1; attempt <= kMaxStaleFaceClusteringAttempts; attempt++) {
    if (control.stopRequested) return false;
    await syncFeedback();
    if (control.stopRequested) return false;
    final expectedEpoch = await getClusterMutationEpoch();
    final rejectedClusterIDsByFaceID = await loadRejectedClusters();
    final fileIDToCreationTime = await loadFileCreationTimes();
    if (control.stopRequested) return false;

    final result = await clusterAllFaces(
      fileIDToCreationTime: fileIDToCreationTime,
      rejectedClusterIDsByFaceID: rejectedClusterIDsByFaceID,
      control: control,
      expectedEpoch: expectedEpoch,
    );
    switch (result) {
      case FaceClusteringResult.completed:
        return true;
      case FaceClusteringResult.stopped:
        return false;
      case FaceClusteringResult.stale:
        logger?.info(
          "Face clustering aborted as stale (attempt $attempt/$kMaxStaleFaceClusteringAttempts)"
          "${attempt < kMaxStaleFaceClusteringAttempts ? '; retrying with fresh epoch' : ''}",
        );
    }
  }
  return false;
}
