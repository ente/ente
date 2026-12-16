import "dart:io" show Platform;

import "package:ente_components/ente_components.dart";
import "package:flutter/services.dart" show SystemUiOverlayStyle;
import "package:flutter_map/flutter_map.dart";
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/location/location.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/map_controls.dart";
import "package:photos/ui/map/map_footer_blend.dart";
import "package:photos/ui/map/map_marker.dart";
import "package:photos/ui/map/map_photo_focus.dart";
import "package:photos/ui/map/tile/layers.dart";
import "package:url_launcher/url_launcher.dart";

Future<bool> _launchCoordinates(double latitude, double longitude) async {
  final uri = Platform.isAndroid
      ? Uri(
          scheme: 'geo',
          host: 'ul',
          queryParameters: {'q': '$latitude,$longitude'},
        )
      : Uri.https('maps.apple.com', '/', {
          'll': '$latitude,$longitude',
          'q': '$latitude, $longitude',
        });

  final LaunchMode mode;
  if (await supportsLaunchMode(LaunchMode.externalNonBrowserApplication)) {
    mode = LaunchMode.externalNonBrowserApplication;
  } else if (await supportsLaunchMode(LaunchMode.externalApplication)) {
    mode = LaunchMode.externalApplication;
  } else {
    mode = LaunchMode.platformDefault;
  }

  return launchUrl(uri, mode: mode);
}

class _ExploreMapCrs extends Epsg3857 {
  const _ExploreMapCrs();

  @override
  bool get replicatesWorldLongitude => false;
}

class MapView extends StatefulWidget {
  final List<ImageMarker> imageMarkers;
  final void Function(MapCamera camera) updateViewport;
  final MapController controller;
  final LatLng center;
  final double minZoom;
  final double maxZoom;
  final double initialZoom;
  final bool showControls;
  final bool compact;
  final double? height;
  final int interactiveFlags;
  final VoidCallback? onTap;
  final void Function(BuildContext context, ImageMarker marker)? onMarkerTap;
  final EnteFile? returnedPhoto;
  final VoidCallback? onMapGesture;
  final Size markerSize;
  final MapAttributionOptions mapAttributionOptions;
  static const Epsg3857 exploreCrs = _ExploreMapCrs();
  static final worldConstraint = CameraConstraint.contain(
    bounds: LatLngBounds(const LatLng(-90, -180), const LatLng(90, 180)),
  );
  static const defaultMarkerSize = Size(75, 75);

  const MapView({
    super.key,
    required this.updateViewport,
    required this.imageMarkers,
    required this.controller,
    required this.center,
    required this.minZoom,
    required this.maxZoom,
    required this.initialZoom,
    this.mapAttributionOptions = const MapAttributionOptions(),
    this.markerSize = MapView.defaultMarkerSize,
    this.onTap,
    this.onMarkerTap,
    this.returnedPhoto,
    this.onMapGesture,
    this.interactiveFlags = InteractiveFlag.all,
    this.showControls = true,
    this.compact = false,
    this.height,
  });

  @override
  State<StatefulWidget> createState() => _MapViewState();
}

class _MapViewState extends State<MapView> {
  late List<Marker> _markers;
  late List<ImageMarker> _images;
  late List<Marker> _baseMarkers;
  MapPhotoFocus? _focus;
  final _focused = ValueNotifier<ImageMarker?>(null);
  MapCamera? _camera;

  @override
  void initState() {
    super.initState();
    _refreshMarkers();
  }

  @override
  void didUpdateWidget(MapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.imageMarkers, widget.imageMarkers) ||
        oldWidget.markerSize != widget.markerSize ||
        oldWidget.showControls != widget.showControls ||
        oldWidget.returnedPhoto != widget.returnedPhoto ||
        (oldWidget.onMarkerTap == null) != (widget.onMarkerTap == null)) {
      _refreshMarkers();
    } else if (oldWidget.compact != widget.compact) {
      _highlight(_focused.value?.imageFile);
    }
  }

  void _onMapReady() => _updateFocus(widget.controller.camera);

  void _onTap(TapPosition _, LatLng _) => widget.onTap?.call();

  @override
  void dispose() {
    _focused.dispose();
    super.dispose();
  }

  void _updateFocus(MapCamera camera) {
    _camera = camera;
    if (!widget.showControls) return;
    final next =
        widget.returnedPhoto ??
        _focus?.nearest(camera, _focused.value?.imageFile);
    if (next != _focused.value?.imageFile) _highlight(next);
  }

  void _onMove(MapCamera camera, bool hasGesture) {
    if (hasGesture) widget.onMapGesture?.call();
    _updateFocus(camera);
    widget.updateViewport(camera);
  }

  void _onMapEvent(MapEvent event) {
    if (event is MapEventNonRotatedSizeChange) {
      final camera = event.camera;
      final zoom = exploreMapMinZoom(camera, camera.zoom);
      if (widget.controller.move(camera.center, zoom)) return;
    }
    if (event is MapEventNonRotatedSizeChange || event is MapEventRotate) {
      _onMove(
        widget.controller.camera,
        event is MapEventRotate && event.source != MapEventSource.mapController,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.showControls && EnteTheme.isDark(context);
    final safe = MediaQuery.paddingOf(context);
    final map = FlutterMap(
      mapController: widget.controller,
      options: MapOptions(
        crs: widget.showControls ? MapView.exploreCrs : const Epsg3857(),
        onTap: widget.onTap == null ? null : _onTap,
        initialCenter: widget.center,
        backgroundColor: dark
            ? context.componentColors.backgroundBase
            : const Color.fromARGB(255, 246, 246, 246),
        minZoom: widget.minZoom,
        maxZoom: widget.maxZoom,
        interactionOptions: InteractionOptions(
          flags: widget.interactiveFlags,
          enableMultiFingerGestureRace: true,
        ),
        initialZoom: widget.initialZoom,
        cameraConstraint: MapView.worldConstraint,
        onMapReady: _onMapReady,
        onPositionChanged: _onMove,
        onMapEvent: widget.showControls ? _onMapEvent : null,
      ),
      children: [
        OSMTileLayer(dark: dark),
        ValueListenableBuilder<ImageMarker?>(
          valueListenable: _focused,
          builder: (_, _, _) => MarkerLayer(markers: _markers),
        ),
        if (!widget.showControls)
          OSMTileAttributes(options: widget.mapAttributionOptions),
      ],
    );
    final view = Stack(
      children: [
        widget.height == null
            ? map
            : OverflowBox(
                minHeight: widget.height,
                maxHeight: widget.height,
                child: map,
              ),
        if (widget.showControls) ...[
          const Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: MapFooterBlend.height,
            child: MapFooterBlend(),
          ),
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: MapTopControls(
              onOpenExternal: () {
                final center = widget.controller.camera.center;
                _launchCoordinates(center.latitude, center.longitude);
              },
            ),
          ),
          Positioned.fill(
            bottom: MapFooterBlend.overlap,
            child: OSMTileAttributes(
              options: widget.mapAttributionOptions,
              dark: dark,
            ),
          ),
          Positioned(
            right: safe.right + Spacing.xs,
            top: safe.top + Spacing.xs + kMinInteractiveDimension + Spacing.sm,
            bottom: safe.bottom + MapFooterBlend.overlap,
            child: Align(
              alignment: Alignment.centerRight,
              child: MapExploreZoom(
                controller: widget.controller,
                minZoom: widget.minZoom,
                maxZoom: widget.maxZoom,
                focus: () {
                  final pin = _focused.value;
                  return pin == null
                      ? null
                      : LatLng(pin.latitude, pin.longitude);
                },
                onMapGesture: widget.onMapGesture,
              ),
            ),
          ),
        ],
      ],
    );
    return widget.showControls
        ? AnnotatedRegion<SystemUiOverlayStyle>(
            value: SystemUiOverlayStyle(
              statusBarBrightness: dark ? Brightness.dark : Brightness.light,
              statusBarIconBrightness: dark
                  ? Brightness.light
                  : Brightness.dark,
            ),
            child: view,
          )
        : view;
  }

  void _refreshMarkers() {
    _images = widget.imageMarkers;
    final returned = widget.returnedPhoto;
    if (returned != null &&
        Location.isValidLocation(returned.location) &&
        !_images.any((m) => m.imageFile == returned)) {
      final latitude = returned.location!.latitude!;
      final longitude = returned.location!.longitude!;
      final coLocated = _images
          .where((m) => m.latitude == latitude && m.longitude == longitude)
          .firstOrNull;
      _images = [
        for (final marker in _images)
          if (marker != coLocated) marker,
        ImageMarker(
          imageFile: returned,
          latitude: latitude,
          longitude: longitude,
          group: coLocated?.group,
        ),
      ];
    }
    _focus = widget.showControls ? MapPhotoFocus(_images) : null;
    _baseMarkers = _images.map((m) => _marker(m)).toList(growable: false);
    final camera = _camera;
    _highlight(
      widget.showControls
          ? returned ??
                (camera == null
                    ? null
                    : _focus!.nearest(camera, _focused.value?.imageFile))
          : null,
    );
  }

  void _highlight(EnteFile? file) {
    final index = file == null
        ? -1
        : _images.indexWhere((m) => m.imageFile == file);
    _markers = index < 0 || widget.compact
        ? _baseMarkers
        : [
            ..._baseMarkers.take(index),
            ..._baseMarkers.skip(index + 1),
            _marker(_images[index], focused: true),
          ];
    _focused.value = index < 0 ? null : _images[index];
  }

  Marker _marker(ImageMarker marker, {bool focused = false}) {
    return mapMarker(
      marker,
      ValueKey(marker.imageFile.tag),
      markerSize: widget.markerSize,
      useRoundedMarker: widget.showControls,
      focused: focused,
      onTap: widget.showControls && widget.onMarkerTap != null
          ? (context) => widget.onMarkerTap!(context, marker)
          : null,
    );
  }
}
