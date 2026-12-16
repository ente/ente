import "dart:async";
import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter_map/flutter_map.dart";
import "package:intl/intl.dart" show NumberFormat;
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/models/file/file.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/location_service.dart" show City, CountryFiles;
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
    final scale = math.min(
      size.width / (width * cosine + height * sine),
      size.height / (width * sine + height * cosine),
    );
    final zoom = math.log(0.55 * scale) / math.ln2;
    if (scale < math.pow(2, minZoom) && places.isNotEmpty) {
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

typedef _CityID = (String, String, double, double);

class MapPlaces {
  const MapPlaces._(this.all, this._countriesOf, this._cityOf, this._cities);

  final MapPlace all;
  final Map<EnteFile, List<MapPlace>> _countriesOf;
  final Map<EnteFile, _CityID> _cityOf;
  final Map<_CityID, List<MapPlace>> _cities;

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
    final countriesOf = Map<EnteFile, List<MapPlace>>.identity();
    for (final country in all.places) {
      final only = [country];
      for (final file in country.files) {
        final previous = countriesOf[file];
        countriesOf[file] = previous == null ? only : [...previous, country];
      }
    }
    final cityOf = Map<EnteFile, _CityID>.identity();
    final cityPlaces = <_CityID, List<MapPlace>>{};
    for (final MapEntry(:key, :value) in cities.entries) {
      final id = (key.city, key.country, key.lat, key.lng);
      final byCountry = <MapPlace, List<EnteFile>>{};
      for (final file in value) {
        final memberships = countriesOf[file];
        if (memberships == null) continue;
        cityOf[file] = id;
        for (final country in memberships) {
          (byCountry[country] ??= []).add(file);
        }
      }
      for (final MapEntry(key: country, value: located) in byCountry.entries) {
        final city = MapPlace(key.city, located, country: country, id: id);
        country.places.add(city);
        (cityPlaces[id] ??= []).add(city);
      }
    }
    for (final country in all.places) {
      country.places.sort(byCount);
    }
    return MapPlaces._(all, countriesOf, cityOf, cityPlaces);
  }

  String? cityName(EnteFile file) => _cityOf[file]?.$1;

  Future<List<MapPlace>> search(String query, String locale) async {
    final countries = await locationService.getFilesByCountry(
      [for (final country in all.places) country.files.first],
      locale,
      query: query,
    );
    final cities = await locationService.getFilesInCity([
      for (final places in _cities.values) places.first.files.first,
    ], query);
    return [
      for (final country in all.places)
        if (countries.containsKey(country.id)) country,
      for (final city in cities.keys)
        ...?_cities[(city.city, city.country, city.lat, city.lng)],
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
    List<MapPlace>? countries;
    _CityID? city;
    var first = true;
    for (final file in files) {
      final here = _countriesOf[file];
      if (here != null) {
        if (countries == null) {
          countries = here;
        } else if (!identical(countries, here) &&
            !countries.every(here.contains)) {
          countries = countries.where(here.contains).toList();
          if (countries.isEmpty) return (country: null, city: null);
        }
      }
      final place = _cityOf[file];
      if (first) {
        city = place;
        first = false;
      } else if (place != city) {
        city = null;
      }
    }
    final country = countries?.singleOrNull;
    return (
      country: country,
      city: _cities[city]
          ?.where((place) => place.country == country)
          .firstOrNull,
    );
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
  final VoidCallback onNearest;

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
        final km = nearest.$3 < 1 ? nearest.$3 : nearest.$3.round();
        final distance = "${number.format(km)} ${strings.kiloMeterUnit}";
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
    final width = MediaQuery.sizeOf(context).width - safe.horizontal;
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
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: math.max(0.0, width / 2 - Spacing.lg),
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              if (photos != null)
                                Text(
                                  number.format(photos.length),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyles.bodyBold.copyWith(
                                    color: colors.textBase,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              Text(
                                strings.photos,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyles.mini.copyWith(
                                  color: colors.textLight,
                                ),
                              ),
                            ],
                          ),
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
                  onTap: onNearest,
                  child: Center(
                    widthFactor: 1,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 40),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 10,
                      ),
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
    this.closing = false,
  });

  final MapPlaces places;
  final MapScope scope;

  final ValueChanged<MapPlace?> onPlace;
  final bool closing;

  @override
  State<MapPlacesList> createState() => _MapPlacesListState();
}

class _MapPlacesListState extends State<MapPlacesList> {
  late final _expanded = <MapPlace>{?widget.scope.country};
  final _searchKey = GlobalKey();
  Timer? _typing;
  List<MapPlace>? _results;
  int _query = 0;
  String? _pendingQuery;

  @override
  void didUpdateWidget(MapPlacesList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.closing == oldWidget.closing) return;
    final pending = _pendingQuery;
    if (pending != null) _search(pending);
  }

  @override
  void dispose() {
    _typing?.cancel();
    super.dispose();
  }

  void _search(String text) {
    _typing?.cancel();
    final query = text.trim();
    final id = ++_query;
    _pendingQuery = query.isEmpty ? null : query;
    if (widget.closing) return;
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
      if (!mounted || id != _query) return;
      _pendingQuery = null;
      setState(() => _results = results);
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
    final rows =
        results ??
        [
          widget.places.all,
          for (final country in widget.places.all.places) ...[
            country,
            if (_expanded.contains(country)) ...country.places,
          ],
        ];
    final here = widget.scope.city ?? widget.scope.country;
    Widget count(MapPlace place) => Text(
      number.format(place.files.length),
      style: TextStyles.mini.copyWith(
        color: colors.textLight,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
    Widget row(MapPlace place) {
      if (place == widget.places.all) {
        return MenuComponent(
          title: strings.yourMap,
          titleBold: true,
          leading: const HugeIcon(
            icon: HugeIcons.strokeRoundedGlobe02,
            size: IconSizes.small,
          ),
          trailing: count(place),
          onTap: () => widget.onPlace(null),
        );
      }
      final nested = results == null && place.country != null;
      final open = _expanded.contains(place);
      final item = MenuComponent(
        title: place.name,
        subtitle: results == null ? null : place.country?.name,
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
                label: place.name,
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

    final search = Padding(
      key: _searchKey,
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
    );
    final scrollingSearch = SliverToBoxAdapter(child: search);
    final pinnedSearch = PinnedHeaderSliver(
      child: ColoredBox(color: colors.backgroundBase, child: search),
    );
    final list = CustomScrollView(
      slivers: [
        SliverLayoutBuilder(
          builder: (_, constraints) =>
              constraints.viewportMainAxisExtent < 2 * kMinInteractiveDimension
              ? scrollingSearch
              : pinnedSearch,
        ),
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            safe.left + Spacing.lg,
            0,
            safe.right + Spacing.lg,
            safe.bottom + Spacing.lg,
          ),
          sliver: SliverList.separated(
            itemCount: rows.isEmpty ? 1 : rows.length,
            separatorBuilder: (_, _) => ColoredBox(
              color: colors.fillLight,
              child: const DividerComponent(),
            ),
            itemBuilder: (context, index) {
              if (rows.isEmpty) {
                return Padding(
                  padding: const EdgeInsets.all(Spacing.xl),
                  child: Text(
                    strings.noResultsFound,
                    textAlign: TextAlign.center,
                    style: TextStyles.body.copyWith(color: colors.textLight),
                  ),
                );
              }
              return MenuGroupComponent(
                borderRadius: MenuGroupComponent.itemBorderRadius(
                  index: index,
                  itemCount: rows.length,
                ),
                items: [row(rows[index])],
              );
            },
          ),
        ),
      ],
    );
    return IgnorePointer(ignoring: widget.closing, child: list);
  }
}
