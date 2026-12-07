import "package:ente_base/models/accounts.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/sync_status_update_event.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/services/permission/service.dart";
import "package:photos/services/sync/local_sync_service.dart";
import "package:photos/ui/home/loading_photos_widget.dart";
import "package:photos/ui/home/referral_source_bubble.dart";
import "package:shared_preferences/shared_preferences.dart";

import "../account/accounts_test_support.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final client = FakeAccountsClient();
  var timesDone = 0;

  setUpAll(() async {
    await initializeAccountsTest(client);
    FlutterSecureStorage.setMockInitialValues({});
    await Configuration.instance.setToken("token");
    final preferences = await SharedPreferences.getInstance();
    try {
      await LocalSyncService.instance.init(preferences);
    } on MissingPluginException catch (_) {}
    await preferences.setString(
      PermissionService.kPermissionStateKey,
      PermissionState.limited.toString(),
    );
  });

  setUp(() {
    client.sources.clear();
    client.sourceFailure = null;
    client.sourceUpdate = SourceUpdate.saved;
    timesDone = 0;
  });

  Future<void> wait(WidgetTester tester, Duration duration) async {
    await tester.pump(duration);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<StringsLocalizations> open(
    WidgetTester tester, {
    required bool asksSource,
  }) async {
    await UserService.instance.setShouldAskReferralSource(asksSource);
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: LoadingPhotosWidget(onDone: () => timesDone++),
      ),
    );
    await tester.pump();
    return tester.element(find.byType(LoadingPhotosWidget)).strings;
  }

  void finishImport() {
    Bus.instance.fire(SyncStatusUpdate(SyncStatus.completedFirstGalleryImport));
  }

  testWidgets("a new account is asked once and its choice is sent on leaving", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await tester.tap(find.text(strings.hearUsWhereSocialMedia));
    await tester.tap(find.text(strings.hearUsWhereFriend));
    finishImport();
    await wait(tester, const Duration(seconds: 6));
    expect(timesDone, 0);
    expect(client.sources, isEmpty);

    await wait(tester, const Duration(seconds: 1));
    expect(timesDone, 1);
    expect(client.sources, ["A friend"]);
    expect(UserService.instance.shouldAskReferralSource, isFalse);
  });

  testWidgets("the screen waits while an answer is being typed", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await tester.tap(find.text(strings.hearUsWhereOther));
    await tester.pump();
    await tester.enterText(find.byType(TextField), " A podcast ");
    finishImport();
    await wait(tester, const Duration(seconds: 8));
    expect(timesDone, 0);

    await tester.testTextInput.receiveAction(TextInputAction.done);
    await wait(tester, Duration.zero);
    expect(timesDone, 1);
    expect(client.sources, ["A podcast"]);
  });

  testWidgets(
    "the tick button sends a typed answer after the keyboard closes",
    (tester) async {
      final strings = await open(tester, asksSource: true);

      await tester.tap(find.text(strings.hearUsWhereOther));
      await tester.pump();
      await tester.enterText(find.byType(TextField), "A podcast");
      FocusManager.instance.primaryFocus?.unfocus();
      finishImport();
      await wait(tester, const Duration(seconds: 8));
      expect(timesDone, 0);

      await tester.tap(find.byKey(const ValueKey("referralSourceOtherSubmit")));
      await wait(tester, Duration.zero);
      expect(timesDone, 1);
      expect(client.sources, ["A podcast"]);
    },
  );

  testWidgets("tapping elsewhere on the screen keeps the keyboard open", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await tester.tap(find.text(strings.hearUsWhereOther));
    await tester.pump();
    await tester.enterText(find.byType(TextField), "A podcast");
    await tester.tap(find.text(strings.gettingYourPhotosReady));
    await tester.pump();
    finishImport();
    await wait(tester, const Duration(seconds: 11));
    expect(timesDone, 0);
  });

  testWidgets("a long answer after the import keeps asking without help", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await tester.tap(find.text(strings.hearUsWhereOther));
    await tester.pump();
    finishImport();
    await wait(tester, const Duration(seconds: 61));

    expect(timesDone, 0);
    expect(find.text(strings.hearUsWhereOtherHint), findsOneWidget);
    expect(find.byTooltip(strings.contactSupport), findsNothing);
  });

  testWidgets("the slow-import help shows only until the import finishes", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await tester.tap(find.text(strings.hearUsWhereOther));
    await tester.pump();
    await wait(tester, const Duration(seconds: 61));
    expect(find.byTooltip(strings.contactSupport), findsOneWidget);

    finishImport();
    await wait(tester, Duration.zero);
    expect(find.byTooltip(strings.contactSupport), findsNothing);
    expect(timesDone, 0);
  });

  testWidgets("a confirmed answer that is then cleared is not sent", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await tester.tap(find.text(strings.hearUsWhereOther));
    await tester.pump();
    await tester.enterText(find.byType(TextField), "A podcast");
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    await tester.tap(find.byType(TextField));
    await tester.pump();
    await tester.enterText(find.byType(TextField), "");
    await tester.testTextInput.receiveAction(TextInputAction.done);
    finishImport();
    await wait(tester, const Duration(seconds: 7));

    expect(timesDone, 1);
    expect(client.sources, isEmpty);
  });

  testWidgets("text that was never confirmed is not sent", (tester) async {
    final strings = await open(tester, asksSource: true);

    await tester.tap(find.text(strings.hearUsWhereOther));
    await tester.pump();
    await tester.enterText(find.byType(TextField), "A podcast");
    FocusManager.instance.primaryFocus?.unfocus();
    finishImport();
    await wait(tester, const Duration(seconds: 11));

    expect(timesDone, 1);
    expect(client.sources, isEmpty);
  });

  testWidgets("an answer that could not be sent is sent again later", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);
    client.sourceUpdate = SourceUpdate.retryLater;

    await tester.tap(find.text(strings.hearUsWhereSearch));
    finishImport();
    await wait(tester, const Duration(seconds: 7));
    expect(client.sources, ["Search"]);

    client.sourceFailure = StateError("no accounts client");
    await UserService.instance.syncPendingReferralSource();
    client.sourceFailure = null;
    client.sourceUpdate = SourceUpdate.saved;
    await UserService.instance.syncPendingReferralSource();
    await UserService.instance.syncPendingReferralSource();
    expect(client.sources, ["Search", "Search", "Search"]);
  });

  testWidgets("a latest-photos sign-up goes home after the minimum", (
    tester,
  ) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(
      PermissionService.kPermissionStateKey,
      PermissionState.authorized.toString(),
    );
    await backupPreferenceService.setOnlyNewSinceNow();
    addTearDown(() async {
      await backupPreferenceService.clearOnlyNewSinceEpoch();
      await preferences.setString(
        PermissionService.kPermissionStateKey,
        PermissionState.limited.toString(),
      );
    });

    await open(tester, asksSource: true);
    await wait(tester, const Duration(seconds: 6));
    expect(timesDone, 0);

    await wait(tester, const Duration(seconds: 1));
    expect(timesDone, 1);
    final screen = tester.element(find.byType(LoadingPhotosWidget));
    expect(ModalRoute.of(screen)!.isCurrent, isTrue);
  });

  testWidgets("other accounts are not asked and leave when photos are ready", (
    tester,
  ) async {
    await open(tester, asksSource: false);
    expect(find.byType(ReferralSourceBubble), findsNothing);

    finishImport();
    await wait(tester, Duration.zero);

    expect(timesDone, 1);
    expect(client.sources, isEmpty);
  });
}
