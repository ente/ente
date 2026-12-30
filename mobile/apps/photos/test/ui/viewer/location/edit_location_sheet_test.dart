import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/constants.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/location/location.dart";
import "package:photos/models/location_tag/location_tag.dart";
import "package:photos/states/location_state.dart";
import "package:photos/ui/viewer/location/edit_location_sheet.dart";

void main() {
  for (final fromKeyboard in [false, true]) {
    final action = fromKeyboard ? "Keyboard Done" : "Toolbar Done";
    testWidgets("$action keeps the draft and Cancel restores the name", (
      tester,
    ) async {
      await _pumpSheet(tester);
      final field = find.byType(TextField);
      await tester.enterText(field, "New home");
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);

      if (fromKeyboard) {
        await tester.testTextInput.receiveAction(TextInputAction.done);
      } else {
        await tester.tap(find.text("Done"));
      }
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.text("Done"), findsNothing);
      expect(find.text("New home"), findsOneWidget);
      expect(find.text("Save"), findsOneWidget);

      await tester.tap(field);
      await tester.pump();
      await tester.tap(find.text("Cancel"));
      await tester.pump();
      expect(tester.testTextInput.isVisible, isFalse);
      expect(find.text("Home"), findsOneWidget);
    });
  }
}

Future<void> _pumpSheet(WidgetTester tester) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    const MethodChannel("dev.fluttercommunity.plus/connectivity_status"),
    (_) async => null,
  );
  return tester.pumpWidget(
    MaterialApp(
      theme: lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: const Scaffold(
        body: LocationTagStateProvider(
          EditLocationSheet(),
          locationTagEntity: LocalEntity(
            LocationTag(
              name: "Home",
              radius: defaultRadiusValue,
              aSquare: 1,
              bSquare: 1,
              centerPoint: Location(latitude: 12, longitude: 77),
            ),
            "home",
          ),
        ),
      ),
    ),
  );
}
