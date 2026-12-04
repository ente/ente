import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/ui/payment/subscription_help_page.dart";

void main() {
  testWidgets("subscription help wraps topics and clears the search", (
    tester,
  ) async {
    final inter = FontLoader("packages/ente_components/Inter")
      ..addFont(
        rootBundle.load("packages/ente_components/fonts/Inter-Medium.ttf"),
      );
    await inter.load();

    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const SubscriptionHelpPage(),
      ),
    );
    await tester.pumpAndSettle();

    final appStoreTopic = find.text("Switch from App Store");
    final title = tester.renderObject<RenderParagraph>(
      find.descendant(of: appStoreTopic, matching: find.byType(RichText)),
    );
    expect(title.didExceedMaxLines, isFalse);

    expect(find.text("Search"), findsOneWidget);
    await tester.enterText(find.byType(TextField), "student");
    await tester.pumpAndSettle();
    expect(find.text("Student discount"), findsOneWidget);
    expect(appStoreTopic, findsNothing);

    final clear = find.byKey(const ValueKey("text-field-clear"));
    expect(clear, findsOneWidget);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(appStoreTopic, findsOneWidget);
    expect(clear, findsNothing);
    expect(tester.takeException(), isNull);
  });
}
