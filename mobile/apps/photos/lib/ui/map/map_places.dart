import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_map/flutter_map.dart";
import "package:intl/intl.dart" show NumberFormat;
import "package:latlong2/latlong.dart";
import "package:photos/models/file/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/location_service.dart" show City, CountryFiles;
import "package:photos/src/rust/api/location_api.dart"
    show LocationCityGroup, LocationCoordinate;
import "package:photos/ui/viewer/file/thumbnail_widget.dart";

class MapPlace {
  MapPlace(this.name, this.files, {this.country, this.id});

  final String name;
  final Object? id;
  final List<EnteFile> files;

  final MapPlace? country;

  final places = <MapPlace>[];

  (LatLng, double) fit(MapCamera camera, double minZoom, double maxZoom) {
    final world = camera.crs.scale(0);
    var top = double.infinity, bottom = double.negativeInfinity;
    var west = double.infinity, east = double.negativeInfinity;
    var farWest = double.infinity, farEast = double.negativeInfinity;
    var eastern = 0;
    for (final file in files) {
      final location = file.location!;
      final point = camera.crs.latLngToOffset(
        LatLng(location.latitude!, location.longitude!),
        0,
      );
      top = math.min(top, point.dy);
      bottom = math.max(bottom, point.dy);
      west = math.min(west, point.dx);
      east = math.max(east, point.dx);
      final far = point.dx < world / 2 ? point.dx + world : point.dx;
      farWest = math.min(farWest, far);
      farEast = math.max(farEast, far);
      if (location.longitude! > 0) eastern++;
    }
    final divided = farEast - farWest < east - west;
    final width = divided ? farEast - farWest : east - west;
    final height = bottom - top;
    final size = camera.nonRotatedSize;
    final cosine = math.cos(camera.rotationRad).abs();
    final sine = math.sin(camera.rotationRad).abs();
    final scale =
        0.55 *
        math.min(
          size.width / (width * cosine + height * sine),
          size.height / (width * sine + height * cosine),
        );
    final zoom = math.log(scale) / math.ln2;
    if (zoom < minZoom && places.isNotEmpty) {
      return (places.first.fit(camera, minZoom, maxZoom).$1, minZoom);
    }
    if (divided && eastern > 0 && eastern < files.length) {
      final larger = eastern * 2 >= files.length;
      return MapPlace(name, [
        for (final file in files)
          if ((file.location!.longitude! > 0) == larger) file,
      ]).fit(camera, minZoom, maxZoom);
    }
    return (
      camera.crs.offsetToLatLng(
        Offset((west + east) / 2, (top + bottom) / 2),
        0,
      ),
      zoom.isFinite ? zoom.clamp(minZoom, maxZoom) : maxZoom,
    );
  }
}

typedef MapScope = ({MapPlace? country, MapPlace? city});

class MapPlaces {
  const MapPlaces(
    this.all,
    this._countryOf,
    this._cityOf, [
    this._cities = const {},
  ]);

  final MapPlace all;
  final Map<EnteFile, MapPlace> _countryOf;
  final Map<EnteFile, MapPlace> _cityOf;
  final Map<(String, String, double, double), List<MapPlace>> _cities;

  static Future<MapPlaces> load(List<EnteFile> files, String locale) async =>
      MapPlaces.group(
        files,
        await locationService.getFilesByCountry(files, locale),
        await locationService.getFilesInCity(files, ""),
      );

  factory MapPlaces.group(
    List<EnteFile> files,
    Map<String, CountryFiles> countries,
    Map<City, List<EnteFile>> cities,
  ) {
    int byCount(MapPlace a, MapPlace b) {
      final count = b.files.length.compareTo(a.files.length);
      return count != 0 ? count : a.name.compareTo(b.name);
    }

    final all = MapPlace("", files);
    for (final MapEntry(:key, :value) in countries.entries) {
      all.places.add(MapPlace(value.name, value.files, id: key));
    }
    all.places.sort(byCount);
    final countryOf = Map<EnteFile, MapPlace>.identity();
    for (final country in all.places) {
      for (final file in country.files) {
        countryOf[file] = country;
      }
    }
    final cityOf = Map<EnteFile, MapPlace>.identity();
    final cityPlaces = <(String, String, double, double), List<MapPlace>>{};
    for (final MapEntry(:key, :value) in cities.entries) {
      final byCountry = <MapPlace, List<EnteFile>>{};
      for (final file in value) {
        final country = countryOf[file];
        if (country != null) (byCountry[country] ??= []).add(file);
      }
      for (final MapEntry(key: country, value: located) in byCountry.entries) {
        final id = (key.city, key.country, key.lat, key.lng);
        final city = MapPlace(key.city, located, country: country, id: id);
        country.places.add(city);
        (cityPlaces[id] ??= []).add(city);
        for (final file in located) {
          cityOf[file] = city;
        }
      }
    }
    for (final country in all.places) {
      country.places.sort(byCount);
    }
    return MapPlaces(all, countryOf, cityOf, cityPlaces);
  }

  String? cityName(EnteFile file) => _cityOf[file]?.name;

  Future<List<MapPlace>> search(String query, String locale) async {
    final countries = await locationService.getFilesByCountry(
      [for (final country in all.places) country.files.first],
      locale,
      query: query,
    );
    final cities = await (await locationService.getLocationIndex())
        ?.groupCities(
          coordinates: [
            for (final (_, _, latitude, longitude) in _cities.keys)
              LocationCoordinate(latitude: latitude, longitude: longitude),
          ],
          query: query,
        );
    return [
      for (final country in all.places)
        if (countries.containsKey(country.id)) country,
      for (final LocationCityGroup(:city) in cities ?? const [])
        ...?_cities[(city.name, city.country, city.latitude, city.longitude)],
    ]..sort((a, b) => b.files.length.compareTo(a.files.length));
  }

  MapScope? restoreSelection(MapScope? scope) {
    final previous = scope?.country;
    if (previous == null) return scope;
    final country = all.places.where((p) => p.id == previous.id).firstOrNull;
    if (country == null) return null;
    final city = _cities[scope?.city?.id]
        ?.where((place) => place.country == country)
        .firstOrNull;
    return (country: country, city: city);
  }

  MapScope around(Iterable<EnteFile> files) {
    MapPlace? country, city;
    var first = true;
    for (final file in files) {
      final here = _countryOf[file];
      if (here != null && here != (country ??= here)) {
        return (country: null, city: null);
      }
      final place = _cityOf[file];
      if (first) {
        city = place;
        first = false;
      } else if (place != city) {
        city = null;
      }
    }
    return (country: country, city: city?.country == country ? city : null);
  }
}

enum MapSheet { photos, places }

class _Cover extends StatelessWidget {
  const _Cover(this.file, {required this.size});

  final EnteFile file;
  final double size;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(Radii.sm),
    child: SizedBox.square(
      dimension: size,
      child: ThumbnailWidget(
        file,
        rawThumbnail: true,
        shouldShowSyncStatus: false,
      ),
    ),
  );
}

class MapPlaceRow extends StatelessWidget {
  const MapPlaceRow({
    super.key,
    required this.places,
    required this.scope,
    required this.nearest,
    required this.photos,
    required this.open,
    required this.onToggle,
    required this.onNearest,
  });

  final MapPlaces? places;
  final MapScope scope;

  final (LatLng, EnteFile, double)? nearest;

  final List<EnteFile>? photos;
  final MapSheet? open;
  final ValueChanged<MapSheet> onToggle;
  final ValueChanged<LatLng> onNearest;

  static double _rowHeight(BuildContext context) {
    final scaler = MediaQuery.textScalerOf(context);
    return math.max(
      56,
      scaler.scale(TextStyles.h2.fontSize!) * TextStyles.h2.height! +
          scaler.scale(TextStyles.mini.fontSize!) * TextStyles.mini.height! +
          Spacing.sm,
    );
  }

  static double heightOf(BuildContext context) =>
      _rowHeight(context) + Spacing.sm;

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final colors = context.componentColors;
    final safe = MediaQuery.paddingOf(context);
    final motion = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Motion.standard;
    final number = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toLanguageTag(),
    );
    final photos = this.photos;
    final nearest = this.nearest;
    final empty = photos != null && photos.isEmpty;
    final known = places?.all.places.isNotEmpty ?? false;
    final country = scope.country;
    final city = scope.city;
    String? title;
    String? subtitle;
    if (empty) {
      title = strings.noPhotosFoundHere;
      if (nearest != null) {
        final distance =
            "${number.format(math.max(1, nearest.$3.round()))} ${strings.kiloMeterUnit}";
        final place = places?.cityName(nearest.$2);
        subtitle = place == null
            ? strings.nearestPhotosAway(distance: distance)
            : strings.nearestMapPlace(place: place, distance: distance);
      }
    } else if (!known) {
      title = null;
    } else if (city != null) {
      title = city.name;
      subtitle = country?.name;
    } else if (country != null) {
      title = country.name;
      if (country.places.isNotEmpty) {
        subtitle = strings.placesCount(count: country.places.length);
      }
    } else {
      title = strings.yourMap;
      subtitle = strings.countriesCount(count: places!.all.places.length);
    }
    final stack = photos?.take(3).toList() ?? const <EnteFile>[];
    final fill = open == MapSheet.photos ? colors.fillDark : colors.fillLight;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        safe.left + Spacing.lg,
        0,
        safe.right + Spacing.lg,
        Spacing.sm,
      ),
      child: SizedBox(
        height: _rowHeight(context),
        child: Row(
          spacing: Spacing.sm,
          children: [
            Expanded(
              child: title == null
                  ? const SizedBox.shrink()
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Semantics(
                        button: known,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: known ? () => onToggle(MapSheet.places) : null,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: Spacing.xs,
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: Spacing.xs,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyles.h2.copyWith(
                                          color: colors.textBase,
                                        ),
                                      ),
                                    ),
                                    if (known)
                                      AnimatedRotation(
                                        turns: open == MapSheet.places
                                            ? 0.5
                                            : 0,
                                        duration: motion,
                                        curve: Curves.easeOutCubic,
                                        child: HugeIcon(
                                          icon: HugeIcons
                                              .strokeRoundedArrowDown01,
                                          size: IconSizes.small,
                                          color: colors.textBase,
                                        ),
                                      ),
                                  ],
                                ),
                                if (subtitle != null)
                                  Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyles.mini.copyWith(
                                      color: colors.textLight,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
            if (!empty)
              Material(
                color: fill,
                borderRadius: BorderRadius.circular(Radii.lg),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onToggle(MapSheet.photos),
                  child: Padding(
                    padding: const EdgeInsetsDirectional.only(
                      start: 10,
                      end: Spacing.lg,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 10,
                      children: [
                        if (stack.isNotEmpty)
                          SizedBox(
                            width: 36 + 14.0 * (stack.length - 1),
                            height: 36,
                            child: Stack(
                              children: [
                                for (var i = stack.length - 1; i >= 0; i--)
                                  PositionedDirectional(
                                    start: 14.0 * i,
                                    child: Container(
                                      padding: const EdgeInsets.all(2),
                                      decoration: BoxDecoration(
                                        color: fill,
                                        borderRadius: BorderRadius.circular(10),
                                      ),
                                      child: _Cover(stack[i], size: 32),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (photos != null)
                              Text(
                                number.format(photos.length),
                                style: TextStyles.bodyBold.copyWith(
                                  color: colors.textBase,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            Text(
                              strings.photos,
                              style: TextStyles.mini.copyWith(
                                color: colors.textLight,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              )
            else if (nearest != null)
              Semantics(
                button: true,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => onNearest(nearest.$1),
                  child: Center(
                    widthFactor: 1,
                    child: Container(
                      height: 40,
                      alignment: Alignment.center,
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      decoration: BoxDecoration(
                        color: colors.textBase,
                        borderRadius: BorderRadius.circular(Radii.md),
                      ),
                      child: Text(
                        strings.go,
                        style: TextStyles.bodyBold.copyWith(
                          color: colors.textReverse,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class MapPlacesList extends StatefulWidget {
  const MapPlacesList({
    super.key,
    required this.places,
    required this.scope,
    required this.onPlace,
  });

  final MapPlaces places;
  final MapScope scope;

  final ValueChanged<MapPlace?> onPlace;

  @override
  State<MapPlacesList> createState() => _MapPlacesListState();
}

class _MapPlacesListState extends State<MapPlacesList> {
  late final _expanded = <MapPlace>{?widget.scope.country};
  Timer? _typing;
  List<MapPlace>? _results;
  int _query = 0;

  @override
  void dispose() {
    _typing?.cancel();
    super.dispose();
  }

  void _search(String text) {
    _typing?.cancel();
    final query = text.trim();
    final id = ++_query;
    if (query.isEmpty) {
      setState(() => _results = null);
      return;
    }
    final locale = Localizations.localeOf(context).toLanguageTag();
    _typing = Timer(const Duration(milliseconds: 200), () async {
      var results = const <MapPlace>[];
      try {
        results = await widget.places.search(query, locale);
      } catch (_) {}
      if (mounted && id == _query) setState(() => _results = results);
    });
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final colors = context.componentColors;
    final safe = MediaQuery.paddingOf(context);
    final number = NumberFormat.decimalPattern(
      Localizations.localeOf(context).toLanguageTag(),
    );
    final results = _results;
    final here = widget.scope.city ?? widget.scope.country;
    Widget count(MapPlace place) => Text(
      number.format(place.files.length),
      style: TextStyles.mini.copyWith(
        color: colors.textLight,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    Widget row(MapPlace place, {bool nested = false, String? subtitle}) {
      final open = _expanded.contains(place);
      final item = MenuComponent(
        title: place.name,
        subtitle: subtitle,
        titleBold: !nested,
        titleMaxLines: 1,
        leading: _Cover(place.files.first, size: 36),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          spacing: Spacing.xs,
          children: [
            count(place),
            if (place == here)
              HugeIcon(
                icon: HugeIcons.strokeRoundedTick02,
                size: IconSizes.small,
                color: colors.green,
              ),
            if (results == null && place.places.isNotEmpty)
              Semantics(
                button: true,
                expanded: open,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(
                    () => open ? _expanded.remove(place) : _expanded.add(place),
                  ),
                  child: SizedBox.square(
                    dimension: 36,
                    child: Center(
                      child: HugeIcon(
                        icon: open
                            ? HugeIcons.strokeRoundedArrowUp01
                            : HugeIcons.strokeRoundedArrowDown01,
                        size: IconSizes.small,
                        color: colors.textLight,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        onTap: () => widget.onPlace(place),
      );
      return nested
          ? Padding(
              padding: const EdgeInsetsDirectional.only(start: Spacing.lg),
              child: item,
            )
          : item;
    }

    return Column(
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            safe.left + Spacing.lg,
            Spacing.xs,
            safe.right + Spacing.lg,
            Spacing.md,
          ),
          child: TextInputComponent(
            hintText: strings.search,
            prefix: const HugeIcon(
              icon: HugeIcons.strokeRoundedSearch01,
              size: IconSizes.small,
            ),
            isClearable: true,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.search,
            onChanged: _search,
          ),
        ),
        Expanded(
          child: _AboveKeyboard(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                safe.left + Spacing.lg,
                0,
                safe.right + Spacing.lg,
                safe.bottom + Spacing.lg,
              ),
              children: [
                if (results != null && results.isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(Spacing.xl),
                    child: Text(
                      strings.noResultsFound,
                      textAlign: TextAlign.center,
                      style: TextStyles.body.copyWith(color: colors.textLight),
                    ),
                  )
                else
                  MenuGroupComponent(
                    showDividers: true,
                    items: results != null
                        ? [
                            for (final place in results)
                              row(place, subtitle: place.country?.name),
                          ]
                        : [
                            MenuComponent(
                              title: strings.yourMap,
                              titleBold: true,
                              leading: const HugeIcon(
                                icon: HugeIcons.strokeRoundedGlobe02,
                                size: IconSizes.small,
                              ),
                              trailing: count(widget.places.all),
                              onTap: () => widget.onPlace(null),
                            ),
                            for (final country in widget.places.all.places) ...[
                              row(country),
                              if (_expanded.contains(country))
                                for (final city in country.places)
                                  row(city, nested: true),
                            ],
                          ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AboveKeyboard extends StatelessWidget {
  const _AboveKeyboard({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
    child: child,
  );
}
