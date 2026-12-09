import "package:photos/service_locator.dart";

const _christmasEffectsEnabled = false;

bool isChristmasDateRange() {
  if (!_christmasEffectsEnabled) {
    return false;
  }
  final now = DateTime.now();
  return now.month == 12 && now.day >= 24 && now.day <= 26;
}

bool isChristmasPeriod() {
  if (!localSettings.isChristmasBannerEnabled) {
    return false;
  }
  return isChristmasDateRange();
}
