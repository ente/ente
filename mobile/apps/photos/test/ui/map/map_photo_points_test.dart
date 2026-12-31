import "dart:ui" show Offset, Size;

import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:latlong2/latlong.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/location/location.dart";
import "package:photos/src/rust/api/map_cluster_api.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/map_photo_points.dart";
import "package:photos/ui/map/map_view.dart";

void main() {
  test("a date-line viewport preserves its edges and screen dimensions", () {
    for (final rotation in [0.0, 37.0]) {
      final camera = MapView.worldConstraint.constrain(
        MapCamera(
          crs: MapView.exploreCrs,
          center: const LatLng(12, 179.95),
          zoom: 11,
          rotation: rotation,
          nonRotatedSize: const Size(400, 270),
        ),
      )!;
      final viewport = photoMapViewport(camera);
      expect(viewport.singleWorld, isTrue);
      expect(viewport.west, inExclusiveRange(179.0, 180.0));
      expect(viewport.east, closeTo(180, 0.001));
      expect(viewport.width, 800);
      expect(viewport.height, 540);
      expect(viewport.rotation, camera.rotationRad);
    }
  });

  test("cluster taps across the antimeridian stay on the pin's side", () {
    final camera = MapCamera(
      crs: MapView.exploreCrs,
      center: const LatLng(10, 179.9),
      zoom: 9,
      rotation: 35,
      nonRotatedSize: const Size(390, 610),
    );
    ImageMarker pin(double east, double west, {double? cover}) => ImageMarker(
      imageFile: EnteFile(),
      latitude: 10,
      longitude: cover ?? west,
      group: MapMarkerGroup(
        imageIndex: 2,
        latitude: 10,
        longitude: cover ?? west,
        imageCount: 5,
        north: 10,
        south: 10,
        east: east,
        west: west,
      ),
    );
    final marker = pin(-179.98, 179.98);
    final next = marker.clusterCamera(camera, 18);
    expect(next.center.longitude, 179.98);
    expect(next.zoom, inInclusiveRange(camera.zoom + 1, camera.zoom + 4));
    expect(marker.clusterCamera(next, 18).zoom, greaterThan(next.zoom));
    final identical = pin(-180, -180, cover: 180).clusterCamera(camera, 18);
    expect(identical.zoom, 18);
    expect(identical.center, const LatLng(10, 180));
    expect(marker.clusterCamera(camera.withPosition(zoom: 17.9), 18).zoom, 18);
  });
  test("a pin keeps its place only while part of it is on screen", () {
    final camera = MapCamera(
      crs: const Epsg3857(),
      center: const LatLng(0, 0),
      zoom: 5,
      rotation: 0,
      nonRotatedSize: const Size(400, 800),
    );
    MapMarkerGroup pin(int index, double x, double y) {
      final point = camera.screenOffsetToLatLng(Offset(x, y));
      return MapMarkerGroup(
        imageIndex: index,
        latitude: point.latitude,
        longitude: point.longitude,
        imageCount: 1,
        north: point.latitude,
        south: point.latitude,
        east: point.longitude,
        west: point.longitude,
      );
    }

    final pins = [
      pin(1, 200, 400),
      pin(2, -20, 400),
      pin(3, -30, 400),
      pin(4, 200, -1),
      pin(5, 200, 850),
      pin(6, 200, 860),
      pin(7, 200, -5),
    ];
    expect(photoMapAnchors(camera, pins), [1, 2, 4, 5]);
    expect(photoMapAnchors(camera, null), isEmpty);
  });
  test("points keep map file indexes and skip invalid locations", () {
    final points = MapPhotoPoints();
    EnteFile file() => EnteFile()
      ..fileType = FileType.image
      ..location = const Location(latitude: 37, longitude: -122);

    points.add(file(), 4);
    points.add(file()..location = null, 10);
    points.add(
      file()..location = const Location(latitude: 91, longitude: 0),
      12,
    );
    points.add(file()..fileType = FileType.livePhoto, 7);
    final malformed = file()
      ..pubMmdEncodedJson = '{"w":100'
      ..title = "photo.jpg";
    points.add(malformed, 8);
    expect(malformed.mapDisplayName, "photo.jpg");
    expect(
      points.add(
        file()..location = const Location(latitude: 0, longitude: 0),
        9,
      ),
      isFalse,
    );
    for (final sign in [-1.0, 1.0]) {
      expect(
        MapPhotoPoints.hasValidLocation(
          file()
            ..location = Location(latitude: sign * 90, longitude: sign * 180),
        ),
        isTrue,
      );
    }

    expect(points.all.map((point) => point.imageIndex), [4, 7, 8]);
    expect(points.all.map((point) => point.preferred), [false, true, false]);
  });
}
