enum AppIcon {
  iconChristmas(
    "Christmas",
    "IconChristmas",
    "assets/launcher_icon/icon-christmas.png",
  ),
  iconGreen("Default", "IconGreen", "assets/launcher_icon/icon-green.png"),
  iconLight("Light", "IconLight", "assets/launcher_icon/icon-light.png"),
  iconDark("Dark", "IconDark", "assets/launcher_icon/icon-dark.png"),
  iconOG("OG", "IconOG", "assets/launcher_icon/icon-og.png"),
  iconDuckyHuggingE(
    "Ducky",
    "IconDuckyHuggingE",
    "assets/launcher_icon/icon-ducky-hugging-e.png",
  );

  final String name;
  final String id;
  final String path;
  const AppIcon(this.name, this.id, this.path);
}

bool isChristmasAppIconPeriod(DateTime time) {
  final localTime = time.toLocal();
  return !localTime.isBefore(DateTime(2026, 12, 24)) &&
      localTime.isBefore(DateTime(2026, 12, 26));
}

String launcherIconForDate(
  String iconId,
  DateTime time, {
  bool christmasOptOut = false,
}) {
  final defaultIconId = AppIcon.iconGreen.id;
  final christmasIconId = AppIcon.iconChristmas.id;
  if (iconId != defaultIconId && iconId != christmasIconId) {
    return iconId;
  }
  return isChristmasAppIconPeriod(time) && !christmasOptOut
      ? christmasIconId
      : defaultIconId;
}
