import "package:ente_strings/ente_strings.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/errors.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/ui/home/header_error_widget.dart";

void main() {
  Future<void> show(WidgetTester tester, Error? error) => tester.pumpWidget(
    MaterialApp(
      theme: darkThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      locale: const Locale("en"),
      home: Scaffold(body: HeaderErrorWidget(error: error)),
    ),
  );

  testWidgets("shows full photo access copy for NoMediaLocationAccessError", (
    tester,
  ) async {
    await show(tester, NoMediaLocationAccessError());

    expect(find.text("Allow full photo access"), findsOneWidget);
    expect(
      find.text(
        "Backup is paused. Allow full access to photos and videos so Ente can preserve location data.",
      ),
      findsOneWidget,
    );
    expect(find.text("Backup failed"), findsNothing);
  });

  testWidgets("falls back to generic backup failed banner when error is null", (
    tester,
  ) async {
    await show(tester, null);

    expect(find.text("Backup failed"), findsOneWidget);
  });
}
