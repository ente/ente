import "package:photos/services/machine_learning/semantic_search/query_result.dart";
import "package:photos/services/machine_learning/semantic_search/store_clip_similarity_scan.dart";

abstract class ClipSimilarityScan {
  static ClipSimilarityScan get instance => StoreClipSimilarityScan.instance;

  Future<Map<String, List<QueryResult>>> computeSimilarities(
    Map<String, List<double>> textQueryToEmbeddingMap,
    Map<String, double> minimumSimilarityMap,
  );
}
