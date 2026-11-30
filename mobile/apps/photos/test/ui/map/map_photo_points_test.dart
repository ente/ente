import "package:flutter/material.dart" show Offset, Size;
import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:latlong2/latlong.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/location/location.dart";
import "package:photos/src/rust/api/map_cluster_api.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/map_photo_points.dart";

void main() {
  test("a viewport across the date line keeps west east of east", () {
    for (final rotation in [0.0, 37.0]) {
      final camera = MapCamera(
        crs: const Epsg3857(),
        center: const LatLng(12, 179.95),
        zoom: 5,
        rotation: rotation,
        nonRotatedSize: const Size(400, 270),
      );
      final viewport = photoMapViewport(camera);
      expect(viewport.west, greaterThan(viewport.east));
    }
  });

  test("a viewport containing a whole world includes both date line edges", () {
    final camera = MapCamera(
      crs: const Epsg3857(),
      center: const LatLng(0, 170),
      zoom: 1,
      rotation: 0,
      nonRotatedSize: const Size(600, 400),
    );
    final viewport = photoMapViewport(camera);
    expect((viewport.west, viewport.east), (-180, 180));
  });

  test("cluster taps across the antimeridian stay on the pin's side", () {
    final camera = MapCamera(
      crs: const Epsg3857(),
      center: const LatLng(10, 179.9),
      zoom: 9,
      rotation: 35,
      nonRotatedSize: const Size(390, 610),
    );
    ImageMarker pin(double east, double west) => ImageMarker(
      imageFile: EnteFile(),
      latitude: 10,
      longitude: west,
      group: MapMarkerGroup(
        imageIndex: 2,
        latitude: 10,
        longitude: west,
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
    final identical = pin(120, 120).clusterCamera(camera, 18);
    expect(identical.zoom, 18);
    expect(identical.center, const LatLng(10, 120));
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
    ];
    expect(photoMapAnchors(camera, pins), [1, 2, 5]);
    expect(photoMapAnchors(camera, null), isEmpty);
  });
  test("pins sample at finer detail the closer the map is", () {
    for (final (zoom, extra) in [
      (7.0, 0.0),
      (9.5, 0.5),
      (11.0, 1.0),
      (18.0, 1.0),
    ]) {
      final camera = MapCamera(
        crs: const Epsg3857(),
        center: const LatLng(36.61, 179.99),
        zoom: zoom,
        rotation: 30,
        nonRotatedSize: const Size(402, 874),
      );
      final viewport = photoMapViewport(camera);
      expect(viewport.zoom, zoom + extra);
      final scale = camera.getZoomScale(viewport.zoom, zoom);
      final pixels = camera.pixelBounds.inflate(256);
      expect(viewport.markerMinX, pixels.left * scale);
      expect(viewport.markerMaxY, pixels.bottom * scale);
    }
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

    expect(points.all.map((point) => point.imageIndex), [4, 7]);
    expect(points.all.map((point) => point.preferred), [false, true]);
  });
}
