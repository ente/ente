import "package:photos/settings/local_settings.dart";

class FaceClusteringService {
  static const kRecommendedDistanceThreshold = 0.24;

  static double defaultDistanceThreshold = kRecommendedDistanceThreshold;

  static void init(LocalSettings settings) {
    final savedDistance = settings.defaultClusteringDistanceOverride;
    if (savedDistance != null) {
      defaultDistanceThreshold = savedDistance.clamp(0.0, 1.0);
    }
  }
}
