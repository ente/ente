import "dart:typed_data";
import "dart:ui" show Offset;

import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/location/location.dart";
import "package:photos/src/rust/api/map_cluster_api.dart";
import "package:photos/ui/map/photo_map_marker.dart";

class MapPhotoPoints {
  final all = <MapPoint>[];

  static bool hasValidLocation(EnteFile file) {
    final location = file.location;
    return Location.isValidLocation(location) &&
        Location.isValidRange(
          latitude: location!.latitude!,
          longitude: location.longitude!,
        );
  }

  bool add(EnteFile file, int index) {
    if (!hasValidLocation(file)) return false;
    final location = file.location!;
    all.add(
      MapPoint(
        imageIndex: index,
        latitude: location.latitude!,
        longitude: location.longitude!,
        preferred: file.isLiveOrMotionPhoto,
      ),
    );
    return true;
  }
}

MapViewport photoMapViewport(MapCamera camera) {
  const padding = 256.0;
  final zoom = camera.zoom + ((camera.zoom - 8) / 3).clamp(0.0, 1.0);
  final scale = camera.getZoomScale(zoom, camera.zoom);
  final pixels = camera.pixelBounds.inflate(padding);
  final bounds = camera.visibleBounds;
  final longitudeWidth = bounds.longitudeWidth;
  final west = bounds.longitudeCenter - longitudeWidth / 2;
  final east = bounds.longitudeCenter + longitudeWidth / 2;
  double wrap(double longitude) => camera.crs.replicatesWorldLongitude
      ? (longitude + 180) % 360 - 180
      : longitude.clamp(-180.0, 180.0);
  return MapViewport(
    north: bounds.north,
    south: bounds.south,
    east: longitudeWidth >= 360 ? 180 : wrap(east),
    west: longitudeWidth >= 360 ? -180 : wrap(west),
    zoom: zoom,
    width: camera.nonRotatedSize.width * scale,
    height: camera.nonRotatedSize.height * scale,
    rotation: camera.rotationRad,
    singleWorld: !camera.crs.replicatesWorldLongitude,
    markerMinX: pixels.left * scale,
    markerMaxX: pixels.right * scale,
    markerMinY: pixels.top * scale,
    markerMaxY: pixels.bottom * scale,
  );
}

Uint32List photoMapAnchors(MapCamera camera, List<MapMarkerGroup>? pins) {
  const pin = PhotoMapMarker.compactSize;
  final view = Offset.zero & camera.nonRotatedSize;
  return Uint32List.fromList([
    for (final group in pins ?? const <MapMarkerGroup>[])
      if (view.overlaps(
        camera
                .latLngToScreenOffset(LatLng(group.latitude, group.longitude))
                .translate(-pin.width / 2, -pin.height) &
            pin,
      ))
        group.imageIndex,
  ]);
}
