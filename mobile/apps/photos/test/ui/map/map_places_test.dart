import "dart:ui" show Size;

import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:latlong2/latlong.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/location/location.dart";
import "package:photos/services/location_service.dart" show City;
import "package:photos/ui/map/map_places.dart";

void main() {
  test("a place fits on one side of the date line, also when turned", () {
    EnteFile at(double latitude, double longitude) =>
        EnteFile()
          ..location = Location(latitude: latitude, longitude: longitude);
    final camera = MapCamera(
      crs: const Epsg3857(),
      center: const LatLng(0, 0),
      zoom: 3,
      rotation: 0,
      nonRotatedSize: const Size(400, 800),
    );

    final (center, zoom) = MapPlace("Fiji", [
      at(-17, 178),
      at(-17, 179),
      at(-17, -179),
    ]).fit(camera, 2.8, 15);
    expect(center.latitude, closeTo(-17, 0.001));
    expect(center.longitude, closeTo(178.5, 0.001));
    expect(zoom, closeTo(8.27, 0.01));
    expect(
      MapPlace("Fiji", [
        at(-17, 178),
        at(-17, 179),
      ]).fit(camera.withRotation(90), 2.8, 15).$2,
      closeTo(zoom + 1, 0.001),
    );

    final (spot, closest) = MapPlace("Home", [at(10, 20)]).fit(camera, 2.8, 15);
    expect(spot.latitude, closeTo(10, 0.001));
    expect(spot.longitude, closeTo(20, 0.001));
    expect(closest, 15);

    final world = MapPlace("", [at(10, 20), at(10, 21), at(40, -120)])
      ..places.add(MapPlace("India", [at(10, 20), at(10, 21)]));
    final (largest, widest) = world.fit(camera, 2.8, 15);
    expect(largest.longitude, closeTo(20.5, 0.001));
    expect(widest, 2.8);
  });

  test("a city on a border is listed under each country it has photos in", () {
    final files = [for (var i = 0; i < 4; i++) EnteFile()..generatedID = i];
    final cities = {
      const City(city: "Geneva", country: "Switzerland", lat: 46, lng: 6):
          files,
    };
    final places = MapPlaces.group(files, {
      "FR": (name: "France", files: files.sublist(0, 2)),
      "CH": (name: "Switzerland", files: [files[1], files[2]]),
    }, cities);
    final [france, switzerland] = places.all.places;
    expect(france.places.single.files, files.sublist(0, 2));
    expect(switzerland.places.single.files, [files[1], files[2]]);
    expect(places.around([files[1]]), (country: null, city: null));
    expect(places.around(files.take(2)).city, france.places.single);
    expect(places.around([files[2]]).city, switzerland.places.single);
    expect(places.around([files[3]]), (country: null, city: null));
    expect(places.around([files[2], files[3]]), (
      country: switzerland,
      city: null,
    ));

    final refreshed = MapPlaces.group(files, {
      "FR": (name: "Frankreich", files: [files[1]]),
      "CH": (name: "Schweiz", files: [files[0], files[2]]),
    }, cities);
    final french = refreshed.all.places.last;
    expect(french.name, "Frankreich");
    expect(refreshed.restoreSelection((country: france, city: null)), (
      country: french,
      city: null,
    ));
    expect(
      refreshed.restoreSelection((country: france, city: france.places.single)),
      (country: french, city: french.places.single),
    );
  });

  test("places name the country and city that hold every photo", () {
    final files = [for (var i = 0; i < 4; i++) EnteFile()..generatedID = i];
    final places = MapPlaces.group(
      files,
      {
        "IN": (name: "India", files: files.sublist(0, 3)),
        "JP": (name: "Japan", files: [files[3]]),
      },
      {
        const City(city: "Kochi", country: "India", lat: 10, lng: 76): files
            .sublist(0, 2),
      },
    );
    final india = places.all.places.first;
    final kochi = india.places.single;
    expect(places.around(files.take(2)), (country: india, city: kochi));
    expect(places.around(files.take(3)), (country: india, city: null));
    expect(places.around(files), (country: null, city: null));
    expect(places.around(const []), (country: null, city: null));
  });
}
