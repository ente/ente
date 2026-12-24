import "package:ente_strings/ente_strings.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_svg/flutter_svg.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/update_service.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/home/backup_status_indicator.dart";
import "package:photos/ui/home/status_bar_widget.dart";
import "package:photos/ui/home/whats_new_header.dart";
import "package:photos/ui/notification/update/change_log_page.dart";

import "../account/accounts_test_support.dart";

void main() {
  const key = UpdateService.changeLogVersionKey;
  const current = UpdateService.currentChangeLogVersion;
  final title = find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == "What's new",
  );
  final status = find.byType(BackupStatusIndicator);
  final logo = find.byWidgetPredicate(
    (widget) => switch (widget) {
      SvgPicture(
        bytesLoader: SvgAssetLoader(assetName: "assets/ente-branding.svg"),
      ) =>
        true,
      _ => false,
    },
  );
  final confetti = find.byWidgetPredicate(
    (widget) =>
        widget is CustomPaint && "${widget.painter}".contains("Confetti"),
  );

  setUpAll(() async {
    await initializeAccountsTest(FakeAccountsClient());
    FlutterSecureStorage.setMockInitialValues({});
    await Configuration.instance.setToken("token");
    await flagService.tryRefreshFlags();
    EntePhotosRust.dispose();
  });

  Future<void> show(
    WidgetTester tester, {
    int? seen = current - 1,
    bool onScreen = true,
  }) async {
    seen == null
        ? await ServiceLocator.instance.prefs.remove(key)
        : await ServiceLocator.instance.prefs.setInt(key, seen);
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Scaffold(
          drawer: const Drawer(),
          body: TickerMode(
            enabled: onScreen,
            child: ListView(
              children: const [StatusBarWidget(), SizedBox(height: 2000)],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> pass(WidgetTester tester, int milliseconds) async {
    for (var i = 0; i < milliseconds; i += 100) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  double opacityOf(WidgetTester tester, Finder finder) => tester
      .widgetList<Opacity>(
        find.ancestor(of: finder, matching: find.byType(Opacity)),
      )
      .fold(1, (value, opacity) => value * opacity.opacity);

  testWidgets("shows once after an update, then the logo returns", (
    tester,
  ) async {
    await show(tester);
    await pass(tester, 1100);
    expect(title, findsNothing);
    await pass(tester, 600);
    expect(title, findsOneWidget);
    expect(confetti, findsOneWidget);

    await pass(tester, 6300);
    expect(title, findsOneWidget);
    expect(confetti, findsNothing);
    expect(opacityOf(tester, logo), 0);
    await pass(tester, 1800);
    expect(title, findsNothing);
    expect(logo, findsOneWidget);
    expect(opacityOf(tester, logo), 1);
    expect(ServiceLocator.instance.prefs.getInt(key), current);

    await pass(tester, 8000);
    expect(title, findsNothing);
  });

  testWidgets("the confetti layer is removed after leaving Home too", (
    tester,
  ) async {
    await show(tester);
    await pass(tester, 1700);
    expect(confetti, findsOneWidget);

    await show(tester, onScreen: false);
    await pass(tester, 2000);
    final layer = find.descendant(
      of: find.byType(WhatsNewHeader),
      matching: find.byType(OverlayPortal),
    );
    expect(
      tester.widget<OverlayPortal>(layer.first).controller.isShowing,
      isFalse,
    );
  });

  testWidgets("a new install or a seen changelog keeps the logo", (
    tester,
  ) async {
    for (final seen in [null, current]) {
      await show(tester, seen: seen);
      await pass(tester, 3000);
      expect(title, findsNothing);
      expect(logo, findsOneWidget);
      expect(opacityOf(tester, logo), 1);
      expect(ServiceLocator.instance.prefs.getInt(key), current);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets(
    "a tap opens the changelog once and closing it ends the message",
    (tester) async {
      await show(tester);
      await pass(tester, 2200);
      await tester.tap(title);
      await tester.tap(title, warnIfMissed: false);
      await pass(tester, 8000);
      expect(find.byType(ChangeLogPage), findsOneWidget);
      expect(ServiceLocator.instance.prefs.getInt(key), current);

      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await pass(tester, 400);
      expect(find.byType(ChangeLogPage), findsNothing);
      expect(title, findsOneWidget);
      await pass(tester, 1200);
      expect(title, findsNothing);
    },
  );

  testWidgets("a message cut short by a rebuilt header plays again", (
    tester,
  ) async {
    await show(tester);
    await pass(tester, 3000);
    expect(title, findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    await show(tester, seen: ServiceLocator.instance.prefs.getInt(key));
    await pass(tester, 1700);
    expect(title, findsOneWidget);
  });

  testWidgets("waits while Home is not in front", (tester) async {
    Future<void> expectWaiting() async {
      await pass(tester, 3000);
      expect(title, findsNothing);
      expect(ServiceLocator.instance.prefs.getInt(key), current - 1);
    }

    await show(tester, onScreen: false);
    await expectWaiting();
    await show(tester);
    await pass(tester, 1500);
    expect(title, findsOneWidget);
    expect(confetti, findsOneWidget);
    await tester.pumpWidget(const SizedBox());

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await show(tester);
    await expectWaiting();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pass(tester, 1500);
    expect(title, findsOneWidget);
    expect(confetti, findsOneWidget);
  });

  for (final (reason, hide, reveal) in [
    (
      "the drawer is open",
      (WidgetTester tester) =>
          tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer(),
      (WidgetTester tester) =>
          tester.state<ScaffoldState>(find.byType(Scaffold)).closeDrawer(),
    ),
    (
      "Home is scrolled down",
      (WidgetTester tester) => tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position
          .jumpTo(20),
      (WidgetTester tester) => tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position
          .jumpTo(0),
    ),
  ]) {
    testWidgets("waits while $reason, then plays", (tester) async {
      await show(tester);
      hide(tester);
      await pass(tester, 4000);
      expect(title, findsNothing);
      expect(ServiceLocator.instance.prefs.getInt(key), current - 1);

      reveal(tester);
      await pass(tester, 1800);
      expect(title, findsOneWidget);
      expect(confetti, findsOneWidget);
    });
  }

  testWidgets("a status that arrives meanwhile takes over afterwards", (
    tester,
  ) async {
    await show(tester);
    await pass(tester, 1500);
    Bus.instance.fire(SyncStatusUpdate(SyncStatus.applyingRemoteDiff));
    await pass(tester, 500);
    Bus.instance.fire(
      SyncStatusUpdate(SyncStatus.paused, reason: "Waiting for WiFi..."),
    );
    await pass(tester, 500);
    expect(title, findsOneWidget);
    expect(opacityOf(tester, status), 0);

    await pass(tester, 7300);
    expect(title, findsNothing);
    expect(find.text("Waiting for WiFi..."), findsOneWidget);
    expect(opacityOf(tester, status), 1);
  });

  testWidgets("a status takes taps whenever the message is not visible", (
    tester,
  ) async {
    final tappable = find.text("Waiting for WiFi...").hitTestable();
    await show(tester);
    Bus.instance.fire(SyncStatusUpdate(SyncStatus.applyingRemoteDiff));
    await pass(tester, 500);
    Bus.instance.fire(
      SyncStatusUpdate(SyncStatus.paused, reason: "Waiting for WiFi..."),
    );
    await pass(tester, 800);
    expect(tappable, findsOneWidget);
    await pass(tester, 700);
    expect(title, findsOneWidget);
    expect(tappable, findsNothing);
    await pass(tester, 6800);
    expect(tappable, findsOneWidget);
  });

  for (final (platform, features) in [
    ("Android", const FakeAccessibilityFeatures(disableAnimations: true)),
    ("iOS", const FakeAccessibilityFeatures(reduceMotion: true)),
  ]) {
    testWidgets("reduced motion on $platform keeps the message still", (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue = features;
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await show(tester);
      await pass(tester, 1700);
      expect(title, findsOneWidget);
      expect(confetti, findsNothing);
      for (final transform in tester.widgetList<Transform>(
        find.descendant(of: title, matching: find.byType(Transform)),
      )) {
        expect(transform.transform, Matrix4.identity());
      }
      await pass(tester, 500);
      expect(find.byType(ShaderMask), findsNothing);
      await pass(tester, 5300);
      expect(title, findsOneWidget);
      await pass(tester, 2000);
      expect(title, findsNothing);
    });
  }

  testWidgets("the message does not move the rest of the header", (
    tester,
  ) async {
    await show(tester);
    final header = find.byType(StatusBarWidget);
    final before = tester.getSize(header);
    await pass(tester, 2500);
    expect(title, findsOneWidget);
    expect(tester.getSize(header), before);
  });
}
