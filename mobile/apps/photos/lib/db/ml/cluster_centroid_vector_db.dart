import "package:photos/db/ml/store_cluster_centroid_vector_db.dart";

typedef ClusterCentroidMatches = ({
  List<(String, double)> matches,
  bool reachedCount,
});

abstract class ClusterCentroidVectorDB {
  static ClusterCentroidVectorDB get instance =>
      StoreClusterCentroidVectorDB.instance;
  static ClusterCentroidVectorDB get localGalleryInstance =>
      StoreClusterCentroidVectorDB.localGalleryInstance;

  Future<bool> isReady();
  Future<void> warmup();
  Future<Map<String, ClusterCentroidMatches>> bulkSearchNearestForClusters(
    Set<String> queryClusterIDs, {
    required Set<String> candidateClusterIDs,
    required int count,
    double? maxDistance,
  });
}
