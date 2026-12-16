import "dart:async";
import "dart:math";
import "dart:typed_data";

import "package:ente_components/theme/motion.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:flutter/foundation.dart";
import "package:flutter/services.dart" show HapticFeedback;
import 'package:flutter_map/flutter_map.dart';
import "package:latlong2/latlong.dart";
import "package:logging/logging.dart";
import 'package:material_ui/material_ui.dart';
import "package:photos/core/event_bus.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/force_reload_home_gallery_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/events/location_tag_updated_event.dart";
import 'package:photos/models/file/file.dart';
import "package:photos/models/file/file_type.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/metadata/file_magic.dart" show editTimeKey;
import "package:photos/models/selected_files.dart";
import "package:photos/services/filter/db_filters.dart";
import "package:photos/services/search_service.dart";
import "package:photos/src/rust/api/location_api.dart" show LocationCoordinate;
import "package:photos/src/rust/api/map_cluster_api.dart";
import "package:photos/theme/ente_theme.dart";
import "package:photos/ui/map/image_marker.dart";
import "package:photos/ui/map/map_controls.dart";
import "package:photos/ui/map/map_footer_blend.dart";
import "package:photos/ui/map/map_photo_points.dart";
import "package:photos/ui/map/map_places.dart";
import "package:photos/ui/map/map_pull_up_gallery.dart";
import "package:photos/ui/map/map_view.dart";
import "package:photos/ui/map/photo_map_marker.dart";
import "package:photos/ui/notification/toast.dart";
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/ui/viewer/file/gallery_photo_page_route.dart";
import "package:photos/ui/viewer/file/hero_image.dart";
import "package:worker_pool/worker_pool.dart";

class MapScreen extends StatefulWidget {
  final Future<List<EnteFile>> Function() filesFutureFn;
  final LatLng? center;
  final double initialZoom;
  final bool isLocalOnlyContext;
  final bool flyToFiles;

  const MapScreen({
    super.key,
    required this.filesFutureFn,
    this.center,
    this.initialZoom = 4.5,
    this.isLocalOnlyContext = false,
    this.flyToFiles = false,
  });

  @override
  State<StatefulWidget> createState() {
    return _MapScreenState();
  }
}

class _MapScreenState extends State<MapScreen>
    with SingleTickerProviderStateMixin {
  late final _clusterFlight = AnimationController(
    vsync: this,
    duration: Motion.slow,
  );
  List<ImageMarker> imageMarkers = [];
  List<EnteFile> allImages = [];
  final visibleImages = ValueNotifier<List<EnteFile>?>(null);
  final mapController = MapController();
  final _sheetController = DraggableScrollableController();
  LocalHistoryEntry? _galleryEntry;
  final _selectedFiles = SelectedFiles();
  late final StreamSubscription<LocalPhotosUpdatedEvent> _fileChanges;
  late final StreamSubscription<ForceReloadHomeGalleryEvent> _dateChanges;
  late final StreamSubscription<LocationTagUpdatedEvent> _placeDataChanges;
  List<EnteFile> _locatedFiles = const [];
  late bool _flyToFiles = widget.flyToFiles;
  bool _openingPhoto = false;
  EnteFile? _returnedPhoto;
  MapCamera? _visibleCamera;
  double _galleryMapHeight = 0;
  int _loadID = 0;
  int _placesLoadID = 0;
  bool isLoading = true;
  bool hasLocationData = true;
  double maxZoom = 18.0;
  double minZoom = 2.8;
  LatLng? center;
  final Logger _logger = Logger("_MapScreenState");
  MapClusterer? _mapClusterer;
  (LatLng, EnteFile, double)? _nearest;
  Locale? _locale;
  MapPlaces? _mapPlaces;
  MapScope _scope = (country: null, city: null);
  MapScope? _target;
  int _scopeID = 0;
  double _collapsedExtent = 0;
  double _openExtent = 0;
  double _placesExtent = 0;
  bool _placesOpen = false;
  double _lastExtent = 0;
  bool _collapsingSheet = false;
  bool _syncSheetScheduled = false;
  List<int>? _previousVisibleIndexes;
  List<MapMarkerGroup>? _previousMarkerGroups;
  bool _departing = false;
  int _flightID = 0;
  int _viewportRequestID = 0;
  final _viewportDebouncer = Debouncer(
    const Duration(milliseconds: 120),
    executionInterval: const Duration(milliseconds: 300),
  );
  static const _minimumMarkerDistancePixels = 100.0;
  static const _placeZoom = 8.0;
  static const _cityZoom = 15.0;

  GalleryType get _galleryType => widget.isLocalOnlyContext
      ? GalleryType.localFolder
      : GalleryType.searchResults;

  @override
  void initState() {
    super.initState();
    _sheetController.addListener(_onSheetExtentChanged);
    center = widget.center;
    _fileChanges = Bus.instance.on<LocalPhotosUpdatedEvent>().listen((event) {
      if (event.type == EventType.deletedFromEverywhere ||
          event.type == EventType.deletedFromRemote ||
          event.type == EventType.deletedFromDevice ||
          event.type == EventType.hide ||
          event.type == EventType.archived) {
        unawaited(initialize());
      }
    });
    _dateChanges = Bus.instance.on<ForceReloadHomeGalleryEvent>().listen((
      event,
    ) {
      if (event.message == "FileMetadataChange-$editTimeKey") {
        SearchService.instance.invalidateFileCaches();
        unawaited(initialize());
      }
    });
    _placeDataChanges = Bus.instance.on<LocationTagUpdatedEvent>().listen((
      event,
    ) {
      if (event.type == LocTagEventType.dataSetLoaded) {
        unawaited(_loadPlaces());
      }
    });
    unawaited(initialize());
  }

  @override
  void dispose() {
    _clusterFlight.dispose();
    _viewportDebouncer.cancelDebounceTimer();
    unawaited(_fileChanges.cancel());
    unawaited(_dateChanges.cancel());
    unawaited(_placeDataChanges.cancel());
    visibleImages.dispose();
    _sheetController.dispose();
    _selectedFiles.dispose();
    mapController.dispose();
    _mapClusterer?.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final locale = Localizations.localeOf(context);
    if (locale == _locale) return;
    _locale = locale;
    unawaited(_loadPlaces());
  }

  Future<void> initialize() async {
    final loadID = ++_loadID;
    try {
      final unfilteredFiles = await widget.filesFutureFn();
      final files = await applyDBFilters(
        unfilteredFiles,
        DBFilterOptions(dedupeUploadID: false, ignoreSavedFiles: true),
      );
      if (!mounted || loadID != _loadID) return;
      await processFiles(files, loadID);
    } catch (e, s) {
      _logger.severe("Error initializing map screen", e, s);
      if (mounted && loadID == _loadID) _finishInitialLoadWithError();
    }
  }

  void _finishInitialLoadWithError() {
    if (!isLoading) return;
    setState(() => isLoading = false);
    visibleImages.value = [];
    showShortToast(context, context.strings.somethingWentWrong);
  }

  Future<void> processFiles(List<EnteFile> files, int loadID) async {
    final previousCenter = center;
    final result = await WorkerPool.shared.run(_findRecentImageAndMapPoints, {
      "files": files,
      "center": previousCenter,
    }, name: "mapPoints");
    if (!mounted || loadID != _loadID) return;

    final int? initialCenterImageIndex = result.$1;
    final MapPhotoPoints mapPoints = result.$2;

    final clusterer = mapPoints.all.isEmpty
        ? null
        : await createMapClusterer(
            points: mapPoints.all,
            minimumMarkerDistance: _minimumMarkerDistancePixels,
          );
    if (!mounted || loadID != _loadID) {
      clusterer?.dispose();
      return;
    }
    _mapClusterer?.dispose();
    _mapClusterer = clusterer;
    allImages = files;
    _locatedFiles = [
      for (final point in mapPoints.all) files[point.imageIndex],
    ];
    _resetVisibleScope();
    unawaited(_loadPlaces());
    if (clusterer == null) {
      showShortToast(context, context.strings.noImagesWithLocation);
      if (_selectedFiles.files.isNotEmpty) _selectedFiles.retainFiles({});
      visibleImages.value = [];
      setState(() {
        hasLocationData = false;
        isLoading = false;
      });
      return;
    }

    center =
        previousCenter ??
        LatLng(
          allImages[initialCenterImageIndex!].location!.latitude!,
          allImages[initialCenterImageIndex].location!.longitude!,
        );

    if (kDebugMode) {
      debugPrint(
        "Info for map: center $center, initialZoom ${widget.initialZoom}",
      );
    }

    setState(() {
      hasLocationData = true;
    });
    final scope = _scopeID;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || scope != _scopeID) return;
      if (!_flyToFiles) {
        _sendViewportRequest(mapController.camera, _invalidateViewport());
        return;
      }
      final camera = mapController.camera;
      final (center, zoom) = MapPlace("", _locatedFiles).fit(
        _galleryCamera(camera),
        exploreMapMinZoom(camera, minZoom),
        _cityZoom,
      );
      await _flyTo(center, zoom);
      if (scope == _scopeID) _flyToFiles = false;
    });
  }

  Future<void> _loadPlaces() async {
    final request = ++_placesLoadID;
    final locale = _locale;
    if (_locatedFiles.isEmpty || locale == null) return;
    final MapPlaces places;
    try {
      places = await MapPlaces.load(_locatedFiles, locale.toLanguageTag());
    } catch (e, s) {
      _logger.warning("Unable to load map places", e, s);
      return;
    }
    if (!mounted || request != _placesLoadID) return;
    setState(() {
      _mapPlaces = places;
      _target = places.restoreSelection(_target);
      _scope = places.around(visibleImages.value ?? const []);
    });
  }

  void _resetVisibleScope() {
    _clusterFlight.stop();
    ++_scopeID;
    ++_viewportRequestID;
    _viewportDebouncer.cancelDebounceTimer();
    _returnedPhoto = null;
    _mapPlaces = null;
    _placesOpen = false;
    _target = null;
    _scope = (country: null, city: null);
    _visibleCamera = null;
    _previousVisibleIndexes = null;
    _previousMarkerGroups = null;
    imageMarkers = [];
    _nearest = null;
    visibleImages.value = null;
  }

  int _invalidateViewport() {
    if (_nearest != null) setState(() => _nearest = null);
    return ++_viewportRequestID;
  }

  void _updateViewport(MapCamera camera) {
    if (_clusterFlight.isAnimating) return;
    final requestID = _invalidateViewport();
    _viewportDebouncer.run(() async {
      _sendViewportRequest(camera, requestID);
    });
  }

  void _sendViewportRequest(MapCamera camera, int requestID) {
    final clusterer = _mapClusterer;
    if (clusterer == null) return;
    unawaited(_clusterViewport(clusterer, camera, requestID));
  }

  Future<void> _clusterViewport(
    MapClusterer clusterer,
    MapCamera camera,
    int requestID,
  ) async {
    try {
      final view = _galleryCamera(camera);
      final result = await clusterer.cluster(
        viewport: photoMapViewport(view),
        anchors: photoMapAnchors(view, _previousMarkerGroups),
      );
      if (!mounted || requestID != _viewportRequestID) return;
      _applyViewportResult(result, camera);
      if (result.visibleImageIndexes.isNotEmpty) return;
      final nearest = await clusterer.nearestGroup(
        from: LocationCoordinate(
          latitude: camera.center.latitude,
          longitude: camera.center.longitude,
        ),
        zoom: _placeZoom,
      );
      if (!mounted || requestID != _viewportRequestID) return;
      final group = nearest?.group;
      setState(
        () => _nearest = group == null
            ? null
            : (
                LatLng(group.latitude, group.longitude),
                allImages[group.imageIndex],
                nearest!.distanceKm,
              ),
      );
    } catch (e, s) {
      _logger.severe("Rust map clustering failed", e, s);
      if (mounted && requestID == _viewportRequestID) {
        _finishInitialLoadWithError();
      }
    }
  }

  MapCamera _galleryCamera(MapCamera camera) => camera.withNonRotatedSize(
    Size(camera.nonRotatedSize.width, _galleryMapHeight),
  );

  void _applyViewportResult(MapViewportResult result, MapCamera camera) {
    _visibleCamera = camera;
    final visibleIndexes = result.visibleImageIndexes;
    if (!listEquals(visibleIndexes, _previousVisibleIndexes)) {
      _previousVisibleIndexes = visibleIndexes;
      final files = visibleIndexes
          .map((index) => allImages[index])
          .toList(growable: false);
      if (_selectedFiles.files.isNotEmpty) {
        _selectedFiles.retainFiles(files.toSet());
      }
      visibleImages.value = files;
      final scope = _mapPlaces?.around(files);
      if (scope != null && scope != _scope) setState(() => _scope = scope);
    }

    final found = visibleIndexes.isNotEmpty && _nearest != null;
    if (listEquals(result.markerGroups, _previousMarkerGroups) &&
        !isLoading &&
        !found &&
        !_departing) {
      return;
    }
    _previousMarkerGroups = result.markerGroups;
    final markers = [
      for (final group in result.markerGroups)
        ImageMarker(
          imageFile: allImages[group.imageIndex],
          latitude: group.latitude,
          longitude: group.longitude,
          group: group,
        ),
    ];
    final arriving = _clusterFlight.isAnimating
        ? _galleryCamera(camera).visibleBounds
        : null;
    if (arriving != null) {
      final covers = {for (final marker in markers) marker.imageFile};
      for (final marker in imageMarkers) {
        if (!covers.contains(marker.imageFile) &&
            !arriving.contains(LatLng(marker.latitude, marker.longitude))) {
          markers.add(marker);
        }
      }
    }
    setState(() {
      if (found) _nearest = null;
      imageMarkers = markers;
      _departing = arriving != null;
      isLoading = false;
    });
  }

  Future<void> _onMarkerTap(BuildContext pinContext, ImageMarker marker) async {
    if (_openingPhoto || _selectedFiles.files.isNotEmpty) return;
    _onMapGesture();
    if (marker.imageCount == 1) {
      await _openPhoto(pinContext, marker.imageFile);
      return;
    }
    final start = mapController.camera;
    final target = marker.clusterCamera(start, maxZoom);
    if (start.zoom >= maxZoom) {
      if (_visibleCamera?.zoom != start.zoom) return;
      mapController.move(target.center, maxZoom);
      if (_galleryEntry == null || _placesOpen) _toggleSheet(MapSheet.photos);
      return;
    }
    await _flyTo(target.center, target.zoom);
  }

  void _goToNearest() {
    final nearest = _nearest;
    if (nearest == null) return;
    HapticFeedback.lightImpact();
    _onMapGesture();
    final camera = mapController.camera;
    final zoom = max(camera.zoom, _placeZoom);
    final point = nearest.$1;
    final target = MapView.worldConstraint.constrain(
      camera.withPosition(center: point, zoom: zoom),
    );
    final view = target == null ? null : _galleryCamera(target);
    if (view != null &&
        view.visibleBounds.contains(point) &&
        (Offset.zero & view.nonRotatedSize).contains(
          view.latLngToScreenOffset(point),
        )) {
      unawaited(_flyTo(point, zoom));
    } else {
      unawaited(_openPhoto(null, nearest.$2));
    }
  }

  void _showPlace(MapPlace? place) {
    final places = _mapPlaces;
    if (places == null) return;
    HapticFeedback.lightImpact();
    _galleryEntry?.remove();
    _onMapGesture();
    final country = place?.country;
    setState(
      () => _target = (
        country: country ?? place,
        city: country == null ? null : place,
      ),
    );
    final camera = mapController.camera;
    final (center, zoom) = (place ?? places.all).fit(
      _galleryCamera(camera),
      exploreMapMinZoom(camera, minZoom),
      _cityZoom,
    );
    unawaited(_flyTo(center, zoom));
  }

  Future<void> _flyTo(LatLng center, double zoom) async {
    final start = mapController.camera;
    final target = MapView.worldConstraint.constrain(
      start.withPosition(center: center, zoom: exploreMapMinZoom(start, zoom)),
    );
    if (target == null) return;
    _viewportDebouncer.cancelDebounceTimer();
    _sendViewportRequest(target, _invalidateViewport());
    const rho = 1.42;
    double cosh(double x) => (exp(x) + exp(-x)) / 2;
    double sinh(double x) => (exp(x) - exp(-x)) / 2;
    final from = start.projectAtZoom(start.center, start.zoom);
    final to = start.projectAtZoom(target.center, start.zoom);
    final w0 = start.nonRotatedSize.longestSide;
    final w1 = w0 / pow(2, target.zoom - start.zoom);
    final u1 = (to - from).distance;
    double r(double w, int sign) {
      final b =
          (w1 * w1 - w0 * w0 + sign * pow(rho, 4) * u1 * u1) /
          (2 * w * rho * rho * u1);
      return -b.sign * log(b.abs() + sqrt(b * b + 1));
    }

    final zoomOnly = u1 < 0.01;
    final r0 = zoomOnly ? 0.0 : r(w0, 1);
    final length = zoomOnly ? log(w1 / w0).abs() / rho : (r(w1, -1) - r0) / rho;
    final flightID = ++_flightID;
    void move() {
      if (flightID != _flightID) return;
      final s = Curves.easeInOutCubic.transform(_clusterFlight.value) * length;
      final e = r0 + rho * s;
      final width = zoomOnly
          ? exp((w1 < w0 ? -rho : rho) * s)
          : cosh(r0) / cosh(e);
      final along = zoomOnly
          ? 0.0
          : w0 * sinh(rho * s) / (cosh(e) * rho * rho * u1);
      mapController.move(
        start.unprojectAtZoom(Offset.lerp(from, to, along)!, start.zoom),
        exploreMapMinZoom(mapController.camera, start.zoom - log(width) / ln2),
      );
    }

    if (!MediaQuery.disableAnimationsOf(context) &&
        length.isFinite &&
        length >= 0.01) {
      _clusterFlight.duration = Duration(
        milliseconds: (length * 420).round().clamp(300, 2000),
      );
      final flight = _clusterFlight.forward(from: 0);
      _clusterFlight.addListener(move);
      setState(() {});
      try {
        await flight.orCancel;
      } on TickerCanceled {
        return;
      } finally {
        _clusterFlight.removeListener(move);
        if (mounted) setState(() {});
      }
    }
    if (!mounted) return;
    mapController.move(center, exploreMapMinZoom(mapController.camera, zoom));
    _viewportDebouncer.cancelDebounceTimer();
    _sendViewportRequest(mapController.camera, _invalidateViewport());
  }

  Future<void> _openPhoto(BuildContext? pinContext, EnteFile file) async {
    final clusterer = _mapClusterer;
    if (_openingPhoto || clusterer == null || _selectedFiles.files.isNotEmpty) {
      return;
    }
    final scope = _scopeID;
    _openingPhoto = true;
    try {
      final camera = mapController.camera;
      final List<EnteFile> files;
      if (identical(camera, _visibleCamera) && visibleImages.value != null) {
        files = visibleImages.value!.toList();
      } else {
        final result = await clusterer.cluster(
          viewport: photoMapViewport(_galleryCamera(camera)),
          anchors: Uint32List(0),
        );
        if (!mounted || scope != _scopeID) return;
        files = result.visibleImageIndexes.map((i) => allImages[i]).toList();
      }
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
      var selectedIndex = files.indexOf(file);
      if (selectedIndex < 0) {
        if (!allImages.contains(file)) return;
        selectedIndex = files.length;
        files.add(file);
      }
      const prefix = PhotoMapMarker.heroTagPrefix;
      final page = DetailPage(
        DetailPageConfiguration(
          files,
          selectedIndex,
          prefix,
          galleryType: _galleryType,
          isLocalOnlyContext: widget.isLocalOnlyContext,
          showGalleryFilmstrip: true,
          onDismissed: (last) {
            if (!mounted ||
                last == file ||
                !MapPhotoPoints.hasValidLocation(last) ||
                !allImages.contains(last)) {
              return;
            }
            final point = LatLng(
              last.location!.latitude!,
              last.location!.longitude!,
            );
            setState(() => _returnedPhoto = last);
            mapController.move(point, mapController.camera.zoom);
          },
        ),
      );
      if (file.fileType == FileType.image ||
          file.fileType == FileType.livePhoto) {
        await Navigator.of(context).push<void>(
          GalleryPhotoPageRoute<void>(
            page: page,
            tag: prefix + file.tag,
            sourceImage: pinContext != null && pinContext.mounted
                ? imageFromHero(pinContext)
                : null,
            disableAnimations: MediaQuery.disableAnimationsOf(context),
          ),
        );
      } else {
        await routeToPage(context, page, forceCustomPageRoute: true);
      }
    } catch (e, s) {
      _logger.warning("Unable to open map photo", e, s);
      if (mounted) showShortToast(context, context.strings.somethingWentWrong);
    } finally {
      _openingPhoto = false;
    }
  }

  void _onMapGesture() {
    if (_clusterFlight.isAnimating) {
      _clusterFlight.stop();
      _updateViewport(mapController.camera);
    }
    if (_returnedPhoto != null || _target != null) {
      setState(() {
        _returnedPhoto = null;
        _target = null;
      });
    }
  }

  static (int?, MapPhotoPoints) _findRecentImageAndMapPoints(
    Map<String, dynamic> args,
  ) {
    final Logger logger = Logger("_MapScreenState");
    final files = args["files"] as List<EnteFile>;
    final center = args["center"] as LatLng?;
    final mapPoints = MapPhotoPoints();
    final recentImageIndexes = <int>[];

    for (var index = 0; index < files.length; index++) {
      final file = files[index];
      if (!mapPoints.add(file, index)) {
        if (file.hasLocation) {
          logger.warning(
            'Skipping file with invalid location ${file.toString()}',
          );
        }
        continue;
      }
      if (center == null) {
        _insertRecentImageIndex(files, recentImageIndexes, index);
      }
    }

    return (
      center == null
          ? _findInitialCenterImageIndex(files, recentImageIndexes)
          : null,
      mapPoints,
    );
  }

  static void _insertRecentImageIndex(
    List<EnteFile> files,
    List<int> recentImageIndexes,
    int imageIndex,
  ) {
    const sampleSize = 10;
    final creationTime = files[imageIndex].creationTime ?? 0;
    final insertAt = recentImageIndexes.indexWhere(
      (index) => (files[index].creationTime ?? 0) < creationTime,
    );
    if (insertAt < 0) {
      if (recentImageIndexes.length < sampleSize) {
        recentImageIndexes.add(imageIndex);
      }
    } else {
      recentImageIndexes.insert(insertAt, imageIndex);
      if (recentImageIndexes.length > sampleSize) {
        recentImageIndexes.removeLast();
      }
    }
  }

  static int? _findInitialCenterImageIndex(
    List<EnteFile> files,
    List<int> recentImageIndexes,
  ) {
    if (recentImageIndexes.isEmpty) return null;

    const clusterRadiusInKm = 50.0;
    var clusterSeed = recentImageIndexes.first;
    var largestClusterSize = 0;

    for (final candidate in recentImageIndexes) {
      var clusterSize = 0;
      for (final other in recentImageIndexes) {
        if (_distanceInKm(files[candidate], files[other]) <=
            clusterRadiusInKm) {
          clusterSize++;
        }
      }
      if (clusterSize > largestClusterSize) {
        clusterSeed = candidate;
        largestClusterSize = clusterSize;
      }
    }

    final cluster = recentImageIndexes
        .where(
          (index) =>
              _distanceInKm(files[clusterSeed], files[index]) <=
              clusterRadiusInKm,
        )
        .toList(growable: false);
    var medoid = cluster.first;
    var shortestTotalDistance = double.infinity;
    for (final candidate in cluster) {
      var totalDistance = 0.0;
      for (final other in cluster) {
        totalDistance += _distanceInKm(files[candidate], files[other]);
      }
      if (totalDistance < shortestTotalDistance) {
        medoid = candidate;
        shortestTotalDistance = totalDistance;
      }
    }
    return medoid;
  }

  static double _distanceInKm(EnteFile first, EnteFile second) {
    const earthRadiusInKm = 6371.0;
    final firstLatitude = first.location!.latitude! * pi / 180;
    final secondLatitude = second.location!.latitude! * pi / 180;
    final latitudeDelta = secondLatitude - firstLatitude;
    final longitudeDelta =
        (second.location!.longitude! - first.location!.longitude!) * pi / 180;
    final haversine =
        sin(latitudeDelta / 2) * sin(latitudeDelta / 2) +
        cos(firstLatitude) *
            cos(secondLatitude) *
            sin(longitudeDelta / 2) *
            sin(longitudeDelta / 2);
    final normalizedHaversine = haversine.clamp(0.0, 1.0);
    return earthRadiusInKm *
        2 *
        atan2(sqrt(normalizedHaversine), sqrt(1 - normalizedHaversine));
  }

  void _onSheetExtentChanged() {
    if (!_sheetController.isAttached) return;
    final size = _sheetController.size;
    final collapsed = size <= _collapsedExtent + 0.0001;
    if (collapsed || size > _lastExtent) _collapsingSheet = false;
    _lastExtent = size;
    final needsSync = collapsed
        ? _galleryEntry != null || _placesOpen
        : _galleryEntry == null && !_collapsingSheet;
    if (_syncSheetScheduled || !needsSync) return;
    _syncSheetScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncSheetScheduled = false;
      if (!mounted || !_sheetController.isAttached) return;
      if (_sheetController.size <= _collapsedExtent + 0.0001) {
        if (_galleryEntry == null && _placesOpen) {
          setState(() => _placesOpen = false);
        }
        _galleryEntry?.remove();
      } else if (!_collapsingSheet) {
        _registerGalleryEntry();
      }
    });
  }

  void _registerGalleryEntry() {
    if (_galleryEntry != null) return;
    final route = ModalRoute.of(context);
    if (route == null) return;
    final history = LocalHistoryEntry(onRemove: _closeGallery);
    route.addLocalHistoryEntry(history);
    setState(() => _galleryEntry = history);
  }

  void _toggleSheet(MapSheet sheet) {
    final places = sheet == MapSheet.places;
    FocusManager.instance.primaryFocus?.unfocus();
    if (_galleryEntry != null && _placesOpen == places) {
      _galleryEntry!.remove();
      return;
    }
    if (places && _selectedFiles.files.isNotEmpty) _selectedFiles.clearAll();
    if (_placesOpen != places) setState(() => _placesOpen = places);
    if (!_sheetController.isAttached) return;
    _collapsingSheet = false;
    _moveSheet(places ? _placesExtent : _openExtent);
  }

  void _closeGallery() {
    if (!mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    _collapsingSheet =
        _sheetController.isAttached &&
        _sheetController.size > _collapsedExtent + 0.0001;
    setState(() {
      _galleryEntry = null;
      if (!_collapsingSheet) _placesOpen = false;
    });
    if (_selectedFiles.files.isNotEmpty) _selectedFiles.clearAll();
    if (_collapsingSheet) _moveSheet(_collapsedExtent);
  }

  void _moveSheet(double extent) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _sheetController.jumpTo(extent);
    } else {
      unawaited(
        _sheetController.animateTo(
          extent,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = getEnteColorScheme(context);
    final bottomUnsafeArea = MediaQuery.viewPaddingOf(context).bottom;
    final keyboard = _placesOpen
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final initialCenter = center;
    final galleryOpen = _galleryEntry != null;
    return Container(
      color: colorScheme.backgroundColour,
      child: Scaffold(
        backgroundColor: colorScheme.backgroundColour,
        resizeToAvoidBottomInset: _placesOpen,
        body: LayoutBuilder(
          builder: (context, bounds) {
            final height = max(1.0, bounds.maxHeight + keyboard);
            final barHeight = MapPlaceRow.heightOf(context);
            final peek = min(
              MapPullUpGallery.grabberHeight + barHeight + bottomUnsafeArea,
              height,
            );
            final collapsed = peek / height;
            _galleryMapHeight = height - peek;
            if ((_collapsedExtent - collapsed).abs() >
                    precisionErrorTolerance &&
                !galleryOpen &&
                _sheetController.isAttached) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted &&
                    _galleryEntry == null &&
                    _sheetController.isAttached &&
                    _collapsedExtent == collapsed) {
                  _sheetController.jumpTo(collapsed);
                }
              });
            }
            _collapsedExtent = collapsed;
            final snap = collapsed + (1 - collapsed) * 0.38;
            _openExtent = height < 500
                ? collapsed + (1 - collapsed) * 0.52
                : max(snap, 0.7);
            _placesExtent = max(_openExtent, 0.82);
            final headerHeight =
                keyboard > 0 &&
                    bounds.maxHeight * _placesExtent - peek <
                        2 * kMinInteractiveDimension
                ? 0.0
                : barHeight;
            final places = _mapPlaces;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Stack(
                    fit: StackFit.expand,
                    clipBehavior: Clip.none,
                    children: [
                      Positioned.fill(
                        bottom: initialCenter == null
                            ? 0
                            : -MapFooterBlend.overlap,
                        child: MediaQuery.removePadding(
                          context: context,
                          removeBottom: true,
                          child: initialCenter == null
                              ? const Align(
                                  alignment: Alignment.topCenter,
                                  child: MapTopControls(),
                                )
                              : MapView(
                                  controller: mapController,
                                  compact:
                                      galleryOpen || _clusterFlight.isAnimating,
                                  height:
                                      _galleryMapHeight +
                                      MapFooterBlend.overlap,
                                  imageMarkers: imageMarkers,
                                  updateViewport: _updateViewport,
                                  center: initialCenter,
                                  initialZoom: widget.initialZoom,
                                  minZoom: minZoom,
                                  maxZoom: maxZoom,
                                  returnedPhoto: _returnedPhoto,
                                  onMapGesture: _onMapGesture,
                                  onMarkerTap: _onMarkerTap,
                                ),
                        ),
                      ),
                      isLoading
                          ? Positioned.fill(
                              child: ColoredBox(
                                color: colorScheme.backgroundColour,
                                child: EnteLoadingWidget(
                                  size: 28,
                                  color: colorScheme.primary700,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ],
                  ),
                ),
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: bounds.maxHeight),
                  child: MapPullUpGallery(
                    visibleImages: visibleImages,
                    bottomUnsafeArea: keyboard == 0 ? bottomUnsafeArea : 0,
                    galleryType: _galleryType,
                    hasLocationData: hasLocationData,
                    controller: _sheetController,
                    selectedFiles: _selectedFiles,
                    headerHeight: headerHeight,
                    header: ValueListenableBuilder(
                      valueListenable: visibleImages,
                      builder: (context, images, _) => MapPlaceRow(
                        places: places,
                        scope: _target ?? _scope,
                        nearest: _clusterFlight.isAnimating ? null : _nearest,
                        photos: images,
                        open: !galleryOpen
                            ? null
                            : _placesOpen
                            ? MapSheet.places
                            : MapSheet.photos,
                        onToggle: _toggleSheet,
                        onNearest: _goToNearest,
                      ),
                    ),
                    content: _placesOpen && places != null
                        ? MapPlacesList(
                            key: ValueKey(places),
                            places: places,
                            scope: _target ?? _scope,
                            onPlace: _showPlace,
                            closing: _collapsingSheet,
                          )
                        : null,
                    minExtent: collapsed,
                    snapExtent: snap,
                    openExtent: _openExtent,
                    maxExtent: _placesExtent,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
