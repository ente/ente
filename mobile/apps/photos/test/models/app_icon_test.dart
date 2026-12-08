import "package:flutter_test/flutter_test.dart";
import "package:photos/models/app_icon.dart";

void main() {
  final defaultIcon = AppIcon.iconGreen.id;
  final christmasIcon = AppIcon.iconChristmas.id;

  test("lists Christmas first and separately from Default", () {
    expect(AppIcon.values.first, AppIcon.iconChristmas);
    expect(AppIcon.iconChristmas.name, "Christmas");
    expect(AppIcon.iconGreen.name, "Default");
    expect(AppIcon.iconChristmas.path, isNot(AppIcon.iconGreen.path));
  });

  test("starts on Christmas Day 2026 in local time", () {
    expect(
      launcherIconForDate(defaultIcon, DateTime(2026, 12, 24, 23, 59, 59)),
      defaultIcon,
    );
    expect(
      launcherIconForDate(defaultIcon, DateTime(2026, 12, 25)),
      christmasIcon,
    );
  });

  test("includes January 1 and reverts on January 2", () {
    expect(
      launcherIconForDate(defaultIcon, DateTime(2027, 1, 1, 23, 59, 59)),
      christmasIcon,
    );
    expect(
      launcherIconForDate(christmasIcon, DateTime(2027, 1, 2)),
      defaultIcon,
    );
  });

  test("honors a return to Default for the rest of the holiday period", () {
    final holiday = DateTime(2026, 12, 26);
    expect(
      launcherIconForDate(christmasIcon, holiday, christmasOptOut: true),
      defaultIcon,
    );
    expect(
      launcherIconForDate(
        defaultIcon,
        DateTime(2027, 1, 1),
        christmasOptOut: true,
      ),
      defaultIcon,
    );
    expect(launcherIconForDate(defaultIcon, holiday), christmasIcon);
  });

  test("leaves custom icons and other years alone", () {
    for (final icon in AppIcon.values.where(
      (icon) => icon != AppIcon.iconGreen && icon != AppIcon.iconChristmas,
    )) {
      expect(launcherIconForDate(icon.id, DateTime(2026, 12, 25)), icon.id);
      expect(launcherIconForDate(icon.id, DateTime(2027, 1, 2)), icon.id);
    }
    expect(
      launcherIconForDate(defaultIcon, DateTime(2027, 12, 25)),
      defaultIcon,
    );
  });
}
