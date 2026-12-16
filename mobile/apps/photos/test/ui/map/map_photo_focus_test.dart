import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/models/file/file.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/map_photo_focus.dart";

void main() {
  MapCamera camera(double longitude) => MapCamera(
    crs: const Epsg3857(),
    center: LatLng(0, longitude),
    zoom: 8,
    rotation: 0,
    nonRotatedSize: const Size(360, 720),
  );

  ImageMarker pin(int id, double longitude) => ImageMarker(
    imageFile: EnteFile()..generatedID = id,
    latitude: 0,
    longitude: longitude,
  );

  test("panning hands off focus only after leaving the midpoint margin", () {
    final west = pin(1, 0);
    final east = pin(2, 1);
    final focus = MapPhotoFocus([west, east]);
    expect(focus.nearest(camera(0), null), west.imageFile);
    expect(focus.nearest(camera(0.52), west.imageFile), west.imageFile);
    expect(focus.nearest(camera(0.60), west.imageFile), east.imageFile);
    expect(focus.nearest(camera(20), east.imageFile), isNull);
    expect(focus.nearest(camera(-0.82), west.imageFile), west.imageFile);
    expect(focus.nearest(camera(-0.82), null), isNull);
  });
}
