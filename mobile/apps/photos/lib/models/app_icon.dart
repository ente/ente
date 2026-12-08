enum AppIcon {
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

const christmasAppIconId = "IconChristmas";
const christmasAppIconPath = "assets/launcher_icon/icon-christmas.png";

bool isChristmasAppIconPeriod(DateTime time) {
  final localTime = time.toLocal();
  return !localTime.isBefore(DateTime(2026, 12, 25)) &&
      localTime.isBefore(DateTime(2027, 1, 2));
}

String launcherIconForDate(String iconId, DateTime time) {
  final defaultIconId = AppIcon.iconGreen.id;
  if (iconId != defaultIconId && iconId != christmasAppIconId) {
    return iconId;
  }
  return isChristmasAppIconPeriod(time) ? christmasAppIconId : defaultIconId;
}
