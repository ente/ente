import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/photo_map_marker.dart";

Marker mapMarker(
  ImageMarker imageMarker,
  Key key, {
  required bool preview,
  bool focused = false,
  ValueChanged<BuildContext>? onTap,
}) {
  const pin = PhotoMapMarker.markerSize;
  final diameter = 2 * Offset(pin.width / 2, pin.height).distance;
  return Marker(
    key: key,
    width: diameter,
    height: diameter,
    rotate: true,
    point: LatLng(imageMarker.latitude, imageMarker.longitude),
    child: PhotoMapMarker(
      file: imageMarker.imageFile,
      count: imageMarker.imageCount,
      preview: preview,
      focused: focused,
      onTap: onTap,
    ),
  );
}
