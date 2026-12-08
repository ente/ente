import "package:photos/db/ml/store_clip_vector_db.dart";
import "package:photos/services/machine_learning/semantic_search/query_result.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;

abstract class ClipVectorDB {
  static ClipVectorDB get instance => StoreClipVectorDB.instance;
  static ClipVectorDB get localGalleryInstance =>
      StoreClipVectorDB.localGalleryInstance;

  Future<bool> isReady();
  Future<void> warmup();
  Future<List<QueryResult>> searchSimilaritiesWithinThreshold(
    List<double> query,
    double minimumSimilarity,
  );
  Future<List<rust.Group>> similarGroups(
    List<rust.Candidate> candidates, {
    required double maxDistance,
    required bool exact,
  });
  Future<rust.Extended> extendSimilarGroups(
    List<rust.Candidate> candidates, {
    required List<rust.Group> groups,
    required Set<int> checkedFileIDs,
    required double maxDistance,
    required bool exact,
  });
}
