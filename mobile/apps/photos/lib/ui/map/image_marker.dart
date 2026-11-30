import "dart:math" as math;

import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:photos/models/file/file.dart";
import "package:photos/src/rust/api/map_cluster_api.dart";

class ImageMarker {
  final EnteFile imageFile;
  final double latitude;
  final double longitude;
  final MapMarkerGroup? group;

  int get imageCount => group?.imageCount ?? 1;

  ImageMarker({
    required this.imageFile,
    required this.latitude,
    required this.longitude,
    this.group,
  });

  MapCamera clusterCamera(MapCamera camera, double maxZoom) {
    final bounds = group!;
    final longitudeSpan = (bounds.east - bounds.west) % 360;
    final center = LatLng(
      (bounds.north + bounds.south) / 2,
      bounds.west > bounds.east ? longitude : bounds.west + longitudeSpan / 2,
    );
    final width = camera.crs.scale(camera.zoom) * longitudeSpan / 360;
    final height =
        (camera.projectAtZoom(LatLng(bounds.north, longitude)).dy -
                camera.projectAtZoom(LatLng(bounds.south, longitude)).dy)
            .abs();
    final span = math.max(width, height);
    final zoom = span == 0
        ? maxZoom
        : math.min(
            maxZoom,
            camera.getScaleZoom(
              (camera.nonRotatedSize.shortestSide * 0.55 / span).clamp(2, 16),
            ),
          );
    return camera.withPosition(center: center, zoom: zoom);
  }
}
