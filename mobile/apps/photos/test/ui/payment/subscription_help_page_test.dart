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
    await _showHelp(tester, const Locale("en"));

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

  testWidgets("subscription help shows the full localized support action", (
    tester,
  ) async {
    await _showHelp(tester, const Locale("pl"));

    final page = tester.element(find.byType(SubscriptionHelpPage));
    final label = find.text(page.strings.contactSupport);
    await tester.ensureVisible(label);
    await tester.pumpAndSettle();

    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: label, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(label.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets("subscription help shows the full localized empty-state action", (
    tester,
  ) async {
    await _showHelp(tester, const Locale("tr"));
    await tester.enterText(find.byType(TextField), "zzzzzz");
    await tester.pumpAndSettle();

    final page = tester.element(find.byType(SubscriptionHelpPage));
    final label = find.text(page.strings.viewAllHelpTopics);
    await tester.ensureVisible(label);
    await tester.pumpAndSettle();

    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: label, matching: find.byType(RichText)),
    );
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(label.hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _showHelp(WidgetTester tester, Locale locale) async {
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
      locale: locale,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: const SubscriptionHelpPage(),
    ),
  );
  await tester.pumpAndSettle();
}
