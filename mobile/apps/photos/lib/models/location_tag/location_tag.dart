import 'package:flutter/foundation.dart';
import 'package:photos/models/location/location.dart';

@immutable
class LocationTag {
  const LocationTag({
    required this.name,
    required this.radius,
    required this.centerPoint,
  });

  final String name;
  final double radius;
  final Location centerPoint;

  LocationTag copyWith({String? name, double? radius, Location? centerPoint}) =>
      LocationTag(
        name: name ?? this.name,
        radius: radius ?? this.radius,
        centerPoint: centerPoint ?? this.centerPoint,
      );

  int radiusIndex(List<double> radiusValues) {
    return radiusValues.indexOf(radius);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LocationTag &&
          other.name == name &&
          other.radius == radius &&
          other.centerPoint == centerPoint);

  @override
  int get hashCode => Object.hash(name, radius, centerPoint);

  @override
  String toString() =>
      'LocationTag(name: $name, radius: $radius, centerPoint: $centerPoint)';
}
