import "package:flutter_test/flutter_test.dart";
import "package:photos/services/machine_learning/face_ml/face_clustering/face_clustering.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";

void main() {
  test(
    "retries with a fresh epoch and reloaded inputs after a stale result",
    () async {
      final control = MlRunControl();
      var syncCalls = 0;
      var epochCalls = 0;
      var rejectedCalls = 0;
      var fileTimeCalls = 0;
      final seenEpochs = <BigInt?>[];
      final seenCreationTimes = <Map<int, int>>[];

      final completed = await runFaceClusteringWithStaleRetry(
        control: control,
        syncFeedback: () async {
          syncCalls++;
        },
        getClusterMutationEpoch: () async {
          epochCalls++;
          return BigInt.from(10 + epochCalls);
        },
        loadRejectedClusters: () async {
          rejectedCalls++;
          return {
            "1_0": ["c_$rejectedCalls"],
          };
        },
        loadFileCreationTimes: () async {
          fileTimeCalls++;
          return {1: 100 * fileTimeCalls};
        },
        clusterAllFaces:
            ({
              required fileIDToCreationTime,
              required rejectedClusterIDsByFaceID,
              required control,
              expectedEpoch,
            }) async {
              seenEpochs.add(expectedEpoch);
              seenCreationTimes.add(fileIDToCreationTime);
              return seenEpochs.length == 1
                  ? FaceClusteringResult.stale
                  : FaceClusteringResult.completed;
            },
      );

      expect(completed, isTrue);
      expect(syncCalls, 2);
      expect(epochCalls, 2);
      expect(rejectedCalls, 2);
      expect(fileTimeCalls, 2);
      expect(seenEpochs, [BigInt.from(11), BigInt.from(12)]);
      expect(seenCreationTimes, [
        {1: 100},
        {1: 200},
      ]);
    },
  );

  test("stops immediately without retrying when control stops a run", () async {
    final control = MlRunControl();
    var attempts = 0;

    final completed = await runFaceClusteringWithStaleRetry(
      control: control,
      syncFeedback: () async {},
      getClusterMutationEpoch: () async => BigInt.one,
      loadRejectedClusters: () async => const {},
      loadFileCreationTimes: () async => const {1: 100},
      clusterAllFaces:
          ({
            required fileIDToCreationTime,
            required rejectedClusterIDsByFaceID,
            required control,
            expectedEpoch,
          }) async {
            attempts++;
            control.requestStop(MlStopReason.foregroundActive);
            return FaceClusteringResult.stopped;
          },
    );

    expect(completed, isFalse);
    expect(attempts, 1);
  });

  test("stops retrying once max stale attempts are exhausted", () async {
    final control = MlRunControl();
    var attempts = 0;

    final completed = await runFaceClusteringWithStaleRetry(
      control: control,
      syncFeedback: () async {},
      getClusterMutationEpoch: () async => BigInt.from(attempts + 1),
      loadRejectedClusters: () async => const {},
      loadFileCreationTimes: () async => const {1: 100},
      clusterAllFaces:
          ({
            required fileIDToCreationTime,
            required rejectedClusterIDsByFaceID,
            required control,
            expectedEpoch,
          }) async {
            attempts++;
            return FaceClusteringResult.stale;
          },
    );

    expect(completed, isFalse);
    expect(attempts, kMaxStaleFaceClusteringAttempts);
  });
}
