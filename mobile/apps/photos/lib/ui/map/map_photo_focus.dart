import "dart:math" as math;

import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/map/image_marker.dart";

class MapPhotoFocus {
  static const _crs = Epsg3857();
  final List<(EnteFile, double, double)> _points;

  MapPhotoFocus(List<ImageMarker> markers)
    : _points = markers
          .map((marker) {
            final point = _crs.latLngToOffset(
              LatLng(marker.latitude, marker.longitude),
              0,
            );
            return (marker.imageFile, point.dx, point.dy);
          })
          .toList(growable: false);

  EnteFile? nearest(MapCamera camera, EnteFile? current) {
    const handoffMargin = 16.0;
    final radius = math.min(144.0, camera.nonRotatedSize.shortestSide * 0.4);
    if (radius <= 0 || _points.isEmpty) return null;
    final center = camera.projectAtZoom(camera.center, 0);
    final scale = camera.getZoomScale(camera.zoom, 0);
    final radiusSquared = radius * radius;
    var nearestSquared = radiusSquared;
    var currentSquared = double.infinity;
    EnteFile? currentFile;
    EnteFile? nearest;
    for (final (file, x, y) in _points) {
      final pixelX = (x - center.dx) * scale;
      final pixelY = (y - center.dy) * scale;
      final squared = pixelX * pixelX + pixelY * pixelY;
      if (file == current) {
        currentSquared = squared;
        currentFile = file;
      }
      if (squared < nearestSquared) {
        nearestSquared = squared;
        nearest = file;
      }
    }
    final releaseRadius = radius + handoffMargin;
    if (currentSquared < releaseRadius * releaseRadius &&
        math.sqrt(currentSquared) <=
            math.sqrt(nearestSquared) + handoffMargin) {
      return currentFile;
    }
    return nearest;
  }
}
