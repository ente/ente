import "package:flutter_test/flutter_test.dart";
import "package:photos/models/app_icon.dart";
import "package:photos/ui/settings/app_icon_selection_screen.dart" show AppIcon;

void main() {
  final defaultIcon = AppIcon.iconGreen.id;
  final christmasIcon = AppIcon.iconChristmas.id;
  String iconForDate(
    String icon,
    DateTime time, {
    bool christmasOptOut = false,
  }) => launcherIconForDate(
    icon,
    time,
    defaultIconId: defaultIcon,
    christmasOptOut: christmasOptOut,
  );

  test("lists Christmas first and separately from Default", () {
    expect(AppIcon.values.first, AppIcon.iconChristmas);
    expect(AppIcon.iconChristmas.name, "Christmas");
    expect(AppIcon.iconGreen.name, "Default");
    expect(AppIcon.iconChristmas.path, isNot(AppIcon.iconGreen.path));
  });

  test("starts on Christmas Eve 2026 in local time", () {
    expect(
      iconForDate(defaultIcon, DateTime(2026, 12, 23, 23, 59, 59)),
      defaultIcon,
    );
    expect(iconForDate(defaultIcon, DateTime(2026, 12, 24)), christmasIcon);
  });

  test("includes Christmas Day and reverts on December 26", () {
    expect(
      iconForDate(defaultIcon, DateTime(2026, 12, 25, 23, 59, 59)),
      christmasIcon,
    );
    expect(iconForDate(christmasIcon, DateTime(2026, 12, 26)), defaultIcon);
  });

  test("honors a return to Default for the rest of the holiday period", () {
    final christmasEve = DateTime(2026, 12, 24);
    expect(
      iconForDate(christmasIcon, christmasEve, christmasOptOut: true),
      defaultIcon,
    );
    expect(
      iconForDate(defaultIcon, DateTime(2026, 12, 25), christmasOptOut: true),
      defaultIcon,
    );
    expect(iconForDate(defaultIcon, christmasEve), christmasIcon);
  });

  test("leaves custom icons and other years alone", () {
    for (final icon in AppIcon.values.where(
      (icon) => icon != AppIcon.iconGreen && icon != AppIcon.iconChristmas,
    )) {
      expect(iconForDate(icon.id, DateTime(2026, 12, 25)), icon.id);
      expect(iconForDate(icon.id, DateTime(2026, 12, 26)), icon.id);
    }
    expect(iconForDate(defaultIcon, DateTime(2027, 12, 25)), defaultIcon);
  });
}
