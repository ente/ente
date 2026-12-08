import "package:flutter_test/flutter_test.dart";
import "package:photos/models/app_icon.dart";

void main() {
  final defaultIcon = AppIcon.iconGreen.id;

  test("starts on Christmas Day 2026 in local time", () {
    expect(
      launcherIconForDate(defaultIcon, DateTime(2026, 12, 24, 23, 59, 59)),
      defaultIcon,
    );
    expect(
      launcherIconForDate(defaultIcon, DateTime(2026, 12, 25)),
      christmasAppIconId,
    );
  });

  test("includes January 1 and reverts on January 2", () {
    expect(
      launcherIconForDate(defaultIcon, DateTime(2027, 1, 1, 23, 59, 59)),
      christmasAppIconId,
    );
    expect(
      launcherIconForDate(christmasAppIconId, DateTime(2027, 1, 2)),
      defaultIcon,
    );
  });

  test("leaves custom icons and other years alone", () {
    for (final icon in AppIcon.values.where((icon) => icon.id != defaultIcon)) {
      expect(launcherIconForDate(icon.id, DateTime(2026, 12, 25)), icon.id);
      expect(launcherIconForDate(icon.id, DateTime(2027, 1, 2)), icon.id);
    }
    expect(
      launcherIconForDate(defaultIcon, DateTime(2027, 12, 25)),
      defaultIcon,
    );
  });
}
