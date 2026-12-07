import "dart:math" as math;

import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/metadata/file_magic.dart";
import "package:photos/src/rust/api/map_cluster_api.dart";

extension MapPhotoMetadata on EnteFile {
  PubMagicMetadata? get _mapMetadata {
    try {
      return pubMagicMetadata;
    } catch (_) {
      return null;
    }
  }

  bool get hasMapPreview => isLivePhoto || (_mapMetadata?.mvi ?? 0) > 0;
  String get mapDisplayName => _mapMetadata?.editedName ?? title ?? "";
}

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
    final midpoint = bounds.west + longitudeSpan / 2;
    final center = LatLng(
      (bounds.north + bounds.south) / 2,
      bounds.west > bounds.east || (midpoint - longitude).abs() > 180
          ? longitude
          : midpoint,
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
