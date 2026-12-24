import "package:ente_strings/ente_strings.dart";
import "package:photos/models/location/location.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/memories/smart_memory.dart";

class TripMemory extends SmartMemory {
  static final _baseNamePattern = RegExp(
    r"(^Base \(|\(Base, )(current|old)\)$",
  );

  final Location location;
  final String? tripKey;
  final String? secondLocationName;

  String? locationName;
  int? tripYear;

  TripMemory(
    List<Memory> memories,
    int firstDateToShow,
    int lastDateToShow,
    this.location, {
    super.id,
    this.locationName,
    this.secondLocationName,
    this.tripYear,
    this.tripKey,
    super.capMemories,
  }) : super(memories, MemoryType.trips, '', firstDateToShow, lastDateToShow);

  static String baseName(String? place, {required bool isCurrent}) {
    final status = isCurrent ? "current" : "old";
    return place == null ? "Base ($status)" : "$place (Base, $status)";
  }

  bool get isBase =>
      locationName != null && _baseNamePattern.hasMatch(locationName!);

  @override
  String createTitle(StringsLocalizations locals, String languageCode) {
    assert(locationName != null || tripYear != null);
    if (locationName != null) {
      if (isBase) return locationName!;
      final location = secondLocationName == null
          ? locationName!
          : locals.tripLocationPair(
              firstLocation: locationName!,
              secondLocation: secondLocationName!,
            );
      return locals.tripToLocation(location: location);
    }
    if (tripYear != null) {
      if (tripYear == DateTime.now().year - 1) {
        return locals.lastYearsTrip;
      } else {
        return locals.tripInYear(year: tripYear!);
      }
    }
    throw ArgumentError("TripMemory must have a location name or trip year");
  }
}
