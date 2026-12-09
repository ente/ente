const christmasAppIconId = "IconChristmas";

bool isChristmasAppIconPeriod(DateTime time) {
  final localTime = time.toLocal();
  return !localTime.isBefore(DateTime(2026, 12, 24)) &&
      localTime.isBefore(DateTime(2026, 12, 26));
}

String launcherIconForDate(
  String iconId,
  DateTime time, {
  required String defaultIconId,
  bool christmasOptOut = false,
}) {
  if (iconId != defaultIconId && iconId != christmasAppIconId) {
    return iconId;
  }
  return isChristmasAppIconPeriod(time) && !christmasOptOut
      ? christmasAppIconId
      : defaultIconId;
}
