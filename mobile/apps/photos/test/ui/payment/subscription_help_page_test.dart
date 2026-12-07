import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/ui/common/web_page.dart";
import "package:photos/ui/payment/subscription_help_page.dart";

void main() {
  testWidgets("subscription help lists all topics and opens Apple billing help", (
    tester,
  ) async {
    final observer = _HelpRouteObserver();
    await _showHelp(tester, const Locale("en"), observer: observer);

    expect(
      tester
          .widgetList<MenuComponent>(find.byType(MenuComponent))
          .map((item) => item.title),
      [
        "Change or cancel plan",
        "Switch from App Store",
        "Payments and refunds",
        "Plan expiry",
        "Student discount",
      ],
    );
    final appStoreTopic = find.text("Switch from App Store");
    await tester.ensureVisible(appStoreTopic);
    await tester.pumpAndSettle();
    final title = tester.renderObject<RenderParagraph>(
      find.descendant(of: appStoreTopic, matching: find.byType(RichText)),
    );
    expect(title.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);

    await tester.tap(appStoreTopic);
    final page = tester.element(find.byType(SubscriptionHelpPage));
    final destination = observer.lastRoute.builder(page) as WebPage;
    expect(
      destination.url,
      "https://ente.com/help/photos/faq/storage-and-plans#apple-direct-billing",
    );
    await tester.pumpWidget(const SizedBox.shrink());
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
}

class _HelpRouteObserver extends NavigatorObserver {
  late MaterialPageRoute<void> lastRoute;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is MaterialPageRoute<void>) lastRoute = route;
  }
}

Future<void> _showHelp(
  WidgetTester tester,
  Locale locale, {
  NavigatorObserver? observer,
}) async {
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
      navigatorObservers: [?observer],
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: const SubscriptionHelpPage(),
    ),
  );
  await tester.pumpAndSettle();
}
