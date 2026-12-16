import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/map_gallery_tile_badge.dart";
import "package:photos/ui/map/map_view.dart";
import "package:photos/ui/map/marker_image.dart";
import "package:photos/ui/map/photo_map_marker.dart";

Marker mapMarker(
  ImageMarker imageMarker,
  Key key, {
  Size markerSize = MapView.defaultMarkerSize,
  bool useRoundedMarker = false,
  bool focused = false,
  ValueChanged<BuildContext>? onTap,
}) {
  final markerChild = useRoundedMarker
      ? PhotoMapMarker(
          file: imageMarker.imageFile,
          count: imageMarker.imageCount,
          focused: focused,
          onTap: onTap,
        )
      : Stack(
          children: [
            MarkerImage(
              file: imageMarker.imageFile,
              separator:
                  (MapView.defaultMarkerSize.height + 10) -
                  (MapView.defaultMarkerSize.height - markerSize.height),
            ),
            if (imageMarker.imageCount > 1)
              MapGalleryTileBadge(size: imageMarker.imageCount),
          ],
        );
  const pin = PhotoMapMarker.markerSize;
  final diameter = 2 * Offset(pin.width / 2, pin.height).distance;
  return Marker(
    alignment: useRoundedMarker ? Alignment.center : Alignment.topCenter,
    key: key,
    width: useRoundedMarker ? diameter : markerSize.width,
    height: useRoundedMarker ? diameter : markerSize.height,
    rotate: useRoundedMarker,
    point: LatLng(imageMarker.latitude, imageMarker.longitude),
    child: useRoundedMarker
        ? Column(
            children: [
              Expanded(child: markerChild),
              const Spacer(),
            ],
          )
        : markerChild,
  );
}
