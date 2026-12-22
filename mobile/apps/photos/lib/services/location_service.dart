import "package:connectivity_plus/connectivity_plus.dart";
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:flutter/foundation.dart";
import "package:logging/logging.dart";
import "package:path_provider/path_provider.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/events/location_tag_updated_event.dart";
import "package:photos/gateways/entity/models/type.dart";
import "package:photos/models/base_location.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/location/location.dart";
import 'package:photos/models/location_tag/location_tag.dart';
import "package:photos/service_locator.dart" as locator;
import "package:photos/services/entity_service.dart";
import "package:photos/services/native_country_locales.dart";
import "package:photos/src/rust/api/location_api.dart" as rust;
import "package:photos/src/rust/api/location_tags_api.dart" as rust_tags;
import "package:photos/utils/rust_isolate_util.dart";
import "package:worker_pool/worker_pool.dart";

typedef CountryFiles = ({String name, List<EnteFile> files});

class LocationService {
  final Logger _logger = Logger((LocationService).toString());
  final WorkerPool _workerPool = WorkerPool.shared;

  // Refresh discovery if it ran before the city index loaded.
  bool reloadLocationDiscoverySection = false;

  rust.LocationIndex? _index;
  Future<rust.LocationIndex?>? _loading;
  bool _indexLoadFailed = false;
  bool _retryIndexAfterLoad = false;
  final _countryNames = <String, CountryNames>{};

  // TODO: lau: consider actually using this in location section
  List<BaseLocation> baseLocations = [];

  final EntityService? _entityService;
  EntityService get _entities => _entityService ?? locator.entityService;

  LocationService() : _entityService = null {
    Connectivity().onConnectivityChanged.listen((connections) {
      if (!connections.any((result) => result != ConnectivityResult.none)) {
        return;
      }
      if (_loading != null) {
        _retryIndexAfterLoad = true;
      } else if (_indexLoadFailed) {
        _indexLoadFailed = false;
        _loadIndex();
      }
    });
    Future.delayed(const Duration(seconds: 3), () {
      _loadIndex();
    });
  }

  @visibleForTesting
  LocationService.forTesting(EntityService entityService)
    : _entityService = entityService;

  Future<Iterable<LocalEntity<LocationTag>>> _getStoredLocationTags() async {
    final data = await _entities.getEntities(EntityType.location);
    final tags = <LocalEntity<LocationTag>>[];
    for (final entity in data) {
      try {
        final stored = rust_tags.decodeLocationTag(
          id: entity.id,
          entityOwnerId: entity.ownerID,
          data: entity.data,
          updatedAt: entity.updatedAt,
        );
        tags.add(
          LocalEntity(
            LocationTag(
              name: stored.tag.name,
              radius: stored.tag.radius,
              centerPoint: Location(
                latitude: stored.tag.latitude,
                longitude: stored.tag.longitude,
              ),
            ),
            stored.id,
          ),
        );
      } catch (e, s) {
        _logger.warning("Ignoring invalid location tag ${entity.id}", e, s);
      }
    }
    return tags;
  }

  Future<Map<LocationTag, int>> getLocationTagsToOccurrence(
    List<EnteFile> files,
  ) async {
    final locationTagEntities = await getLocationTags();

    final locationTagToOccurrence = await _workerPool.run(
      _getLocationTagsToOccurrenceForIsolate,
      {"files": files, "locationTagEntities": locationTagEntities},
      name: "locationTagsToOccurrence",
    );

    return locationTagToOccurrence;
  }

  Future<Map<City, List<EnteFile>>> getFilesInCity(
    List<EnteFile> allFiles,
    String query,
  ) async {
    final index = await _loadIndex();
    if (index == null) {
      if (allFiles.isNotEmpty && query.isEmpty) {
        reloadLocationDiscoverySection = true;
      }
      return {};
    }
    final files = allFiles.where((file) => file.hasLocation).toList();
    final groups = await index.groupCities(
      coordinates: _coordinates(files),
      query: query,
    );
    return {
      for (final group in groups)
        _city(group.city): [
          for (final position in group.coordinateIndices) files[position],
        ],
    };
  }

  Future<Map<String, List<EnteFile>>> getFilesInCountry(
    List<EnteFile> allFiles,
    String query,
    String locale,
  ) async {
    if (query.isEmpty) return {};
    final countries = await getFilesByCountry(allFiles, locale, query: query);
    return {for (final group in countries.values) group.name: group.files};
  }

  Future<Map<String, CountryFiles>> getFilesByCountry(
    List<EnteFile> allFiles,
    String locale, {
    String query = "",
  }) async {
    final index = await _loadIndex();
    if (index == null) return {};
    final names = _countryNames[locale] ??= await CountryNamesClient.get(
      locale,
      nativeLocales: nativeCountryLocales,
    );
    final matchingCodes = names.matchingCodes(query);
    if (matchingCodes.isEmpty) return {};
    final files = allFiles.where((file) => file.hasLocation).toList();
    final groups = await index.groupCountries(
      coordinates: _coordinates(files),
      region: names.names.containsKey(names.region) ? names.region : null,
    );
    return {
      for (final group in groups)
        if (matchingCodes.contains(group.code))
          group.code: (
            name: names.names[group.code]!,
            files: [
              for (final position in group.coordinateIndices) files[position],
            ],
          ),
    };
  }

  Future<rust.LocationIndex?> getLocationIndex() => _loadIndex();

  Future<List<City>> getCities() async {
    final index = await _loadIndex();
    if (index == null) return [];
    return (await index.cities()).map(_city).toList();
  }

  City _city(rust.LocationCity city) => City(
    city: city.name,
    country: city.country,
    lat: city.latitude,
    lng: city.longitude,
  );

  Future<rust.LocationIndex?> _loadIndex() {
    if (_index != null) return Future.value(_index);
    if (_indexLoadFailed) return Future.value(null);
    return _loading ??= _openIndex();
  }

  Future<rust.LocationIndex?> _openIndex() async {
    final startTime = DateTime.now();
    try {
      final root = (await getApplicationSupportDirectory()).path;
      _index = await rust.openLocationIndex(assetRoot: root);
      _logger.info(
        "Loaded location index in ${DateTime.now().difference(startTime).inMilliseconds}ms, reloadingDiscovery: $reloadLocationDiscoverySection",
      );
      if (reloadLocationDiscoverySection) {
        reloadLocationDiscoverySection = false;
        Bus.instance.fire(
          LocationTagUpdatedEvent(LocTagEventType.dataSetLoaded),
        );
      }
      return _index;
    } catch (e) {
      _logger.warning("Failed to load location index: $e");
      return null;
    } finally {
      final retryAfterLoad = _retryIndexAfterLoad;
      _retryIndexAfterLoad = false;
      _loading = null;
      if (_index == null) {
        if (retryAfterLoad) {
          _loadIndex().ignore();
        } else {
          _indexLoadFailed = true;
        }
      }
    }
  }

  Future<Iterable<LocalEntity<LocationTag>>> getLocationTags() {
    return _getStoredLocationTags();
  }

  Future<void> addLocation(
    String location,
    Location centerPoint,
    double radius,
  ) async {
    try {
      final written = await rust_tags.createLocationTag(
        session: _entities.session(),
        tag: rust_tags.LocationTag(
          name: location,
          radius: radius,
          latitude: centerPoint.latitude!,
          longitude: centerPoint.longitude!,
        ),
        cachedKey: _entities.cachedEntityKey(EntityType.location),
      );
      await _entities.saveLocalEntity(
        LocalEntityData(
          id: written.stored.id,
          type: EntityType.location,
          data: written.data,
          ownerID: written.stored.userId,
          updatedAt: written.stored.updatedAt,
        ),
        wrappedKey: written.wrappedKey,
      );
      _entities.syncEntities().ignore();
      Bus.instance.fire(LocationTagUpdatedEvent(LocTagEventType.add));
    } catch (e, s) {
      _logger.severe("Failed to add location tag", e, s);
      rethrow;
    }
  }

  Future<List<LocalEntity<LocationTag>>> enclosingLocationTags(
    Location fileCoordinates,
  ) async {
    try {
      final result = List<LocalEntity<LocationTag>>.of([]);
      final locationTagEntities = await getLocationTags();
      for (LocalEntity<LocationTag> locationTagEntity in locationTagEntities) {
        final locationTag = locationTagEntity.item;
        if (isFileInsideLocationTag(
          locationTag.centerPoint,
          fileCoordinates,
          locationTag.radius,
        )) {
          result.add(locationTagEntity);
        }
      }
      return result;
    } catch (e, s) {
      _logger.severe("Failed to get enclosing location tags", e, s);
      rethrow;
    }
  }

  List<String>? convertLocationToDMS(Location centerPoint) {
    if (centerPoint.latitude == null || centerPoint.longitude == null) {
      return null;
    }
    final lat = centerPoint.latitude!;
    final long = centerPoint.longitude!;
    final latRef = lat >= 0 ? "N" : "S";
    final longRef = long >= 0 ? "E" : "W";
    final latDMS = _convertCoordinateToDMS(lat.abs());
    final longDMS = _convertCoordinateToDMS(long.abs());

    return [
      "${latDMS[0]}°${latDMS[1]}'${latDMS[2]}\" $latRef",
      "${longDMS[0]}°${longDMS[1]}'${longDMS[2]}\" $longRef",
    ];
  }

  List<int> _convertCoordinateToDMS(double coordinate) {
    final degrees = coordinate.floor();
    final minutes = ((coordinate - degrees) * 60).floor();
    final seconds = ((coordinate - degrees - minutes / 60) * 3600).floor();
    return [degrees, minutes, seconds];
  }

  Future<void> updateLocationTag({
    required LocalEntity<LocationTag> locationTagEntity,
    double? newRadius,
    Location? newCenterPoint,
    String? newName,
  }) async {
    try {
      final radius = newRadius ?? locationTagEntity.item.radius;
      final centerPoint = newCenterPoint ?? locationTagEntity.item.centerPoint;
      final name = newName ?? locationTagEntity.item.name;

      final locationTag = locationTagEntity.item;
      if (radius == locationTag.radius &&
          centerPoint == locationTag.centerPoint &&
          name == locationTag.name) {
        return;
      }
      final written = await rust_tags.updateLocationTag(
        session: _entities.session(),
        id: locationTagEntity.id,
        tag: rust_tags.LocationTag(
          name: name,
          radius: radius,
          latitude: centerPoint.latitude!,
          longitude: centerPoint.longitude!,
        ),
        cachedKey: _entities.cachedEntityKey(EntityType.location),
      );
      await _entities.saveLocalEntity(
        LocalEntityData(
          id: written.stored.id,
          type: EntityType.location,
          data: written.data,
          ownerID: written.stored.userId,
          updatedAt: written.stored.updatedAt,
        ),
        wrappedKey: written.wrappedKey,
      );
      _entities.syncEntities().ignore();
      final updatedLocationTag = locationTagEntity.item.copyWith(
        centerPoint: centerPoint,
        radius: radius,
        name: name,
      );
      Bus.instance.fire(
        LocationTagUpdatedEvent(
          LocTagEventType.update,
          updatedLocTagEntities: [
            LocalEntity(updatedLocationTag, locationTagEntity.id),
          ],
        ),
      );
    } catch (e, s) {
      _logger.severe("Failed to update location tag", e, s);
      rethrow;
    }
  }

  Future<void> deleteLocationTag(String locTagEntityId) async {
    try {
      await _entities.deleteEntry(locTagEntityId);
      Bus.instance.fire(LocationTagUpdatedEvent(LocTagEventType.delete));
    } catch (e, s) {
      _logger.severe("Failed to delete location tag", e, s);
      rethrow;
    }
  }
}

Future<Map<LocationTag, int>> _getLocationTagsToOccurrenceForIsolate(
  Map args,
) async {
  await ensureRustInitialized();
  final List<EnteFile> files = args["files"];
  final locationTagEntities =
      args["locationTagEntities"] as Iterable<LocalEntity<LocationTag>>;
  final uploadedFilesWithLocation = files
      .where(
        (file) =>
            file.uploadedFileID != null &&
            file.uploadedFileID != -1 &&
            file.hasLocation,
      )
      .toList();

  final locationTagToOccurrence = <LocationTag, int>{};
  for (LocalEntity<LocationTag> locationTagEntity in locationTagEntities) {
    final locationTag = locationTagEntity.item;
    final occurrence = filesInsideLocationTag(
      uploadedFilesWithLocation,
      locationTag.centerPoint,
      locationTag.radius,
    ).length;
    if (occurrence > 0) {
      locationTagToOccurrence.update(
        locationTag,
        (value) => value + occurrence,
        ifAbsent: () => occurrence,
      );
    }
  }

  return locationTagToOccurrence;
}

bool isFileInsideLocationTag(
  Location centerPoint,
  Location fileCoordinates,
  double radius,
) {
  return rust.isWithinRadiusKm(
    point: _coordinate(fileCoordinates),
    center: _coordinate(centerPoint),
    radiusKm: radius,
  );
}

List<EnteFile> filesInsideLocationTag(
  List<EnteFile> files,
  Location centerPoint,
  double radius,
) {
  final indices = rust.indicesWithinRadiusKm(
    points: _coordinates(files),
    center: _coordinate(centerPoint),
    radiusKm: radius,
  );
  return [for (final index in indices) files[index]];
}

List<rust.LocationCoordinate> _coordinates(List<EnteFile> files) => [
  for (final file in files) _coordinate(file.location!),
];

rust.LocationCoordinate _coordinate(Location location) =>
    rust.LocationCoordinate(
      latitude: location.latitude!,
      longitude: location.longitude!,
    );

class City {
  final String city;
  final String country;
  final double lat;
  final double lng;

  const City({
    required this.city,
    required this.country,
    required this.lat,
    required this.lng,
  });
}

class GPSData {
  final String? latRef;
  final List<double>? lat;
  final String? longRef;
  final List<double>? long;

  GPSData(this.latRef, this.lat, this.longRef, this.long);

  Location? toLocationObj() {
    final lat = this.lat;
    final long = this.long;
    if (lat == null || long == null || lat.length < 3 || long.length < 3) {
      return null;
    }

    final latRef = this.latRef?.toLowerCase();
    final longRef = this.longRef?.toLowerCase();
    int? latSign;
    int? longSign;
    if (latRef == null && longRef == null) {
      latSign = lat.any((element) => element < 0) ? -1 : 1;
      longSign = long.any((element) => element < 0) ? -1 : 1;
    } else if (latRef == null || longRef == null) {
      return null;
    } else {
      if (latRef.startsWith('n')) {
        latSign = 1;
      } else if (latRef.startsWith('s')) {
        latSign = -1;
      }
      if (longRef.startsWith('e')) {
        longSign = 1;
      } else if (longRef.startsWith('w')) {
        longSign = -1;
      }
    }

    if (latSign == null || longSign == null) {
      return null;
    }

    final latParts = latRef == null
        ? lat.map((part) => part.abs()).toList()
        : lat;
    final longParts = longRef == null
        ? long.map((part) => part.abs()).toList()
        : long;
    final result = Location(
      latitude: latSign * (latParts[0] + latParts[1] / 60 + latParts[2] / 3600),
      longitude:
          longSign * (longParts[0] + longParts[1] / 60 + longParts[2] / 3600),
    );
    if (Location.isValidLocation(result)) {
      return result;
    } else {
      return null;
    }
  }
}
