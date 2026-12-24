import "dart:async";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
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
    timesDone = 0;
  });

  Future<void> wait(WidgetTester tester, Duration duration) async {
    await tester.pump(duration);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<StringsLocalizations> open(
    WidgetTester tester, {
    required bool asksSource,
    bool isOnboardingFlow = true,
  }) async {
    await UserService.instance.setShouldAskReferralSource(asksSource);
    final screen = LoadingPhotosWidget(
      isOnboardingFlow: isOnboardingFlow,
      onDone: () => timesDone++,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: isOnboardingFlow ? screen : const Scaffold(),
      ),
    );
    if (!isOnboardingFlow) {
      unawaited(routeToPage(tester.element(find.byType(Scaffold)), screen));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump();
    return tester.element(find.byType(LoadingPhotosWidget)).strings;
  }

  void finishImport() {
    Bus.instance.fire(SyncStatusUpdate(SyncStatus.completedFirstGalleryImport));
  }

  Finder continueButton() => find.byKey(const ValueKey("firstImportContinue"));

  bool fieldHasFocus(WidgetTester tester) =>
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus;

  testWidgets(
    "Continue waits for the photos and the minimum, then sends the answer",
    (tester) async {
      final strings = await open(tester, asksSource: true);

      await tester.enterText(find.byType(TextField), " A podcast ");
      FocusManager.instance.primaryFocus?.unfocus();
      finishImport();
      await wait(tester, const Duration(seconds: 2));
      await tester.tap(continueButton());
      await wait(tester, Duration.zero);
      expect(timesDone, 0);
      expect(find.text(strings.gettingYourPhotosReady), findsOneWidget);

      await wait(tester, const Duration(seconds: 1));
      await wait(tester, const Duration(seconds: 1));
      expect(find.text(strings.yourPhotosAreReady), findsOneWidget);
      await tester.tap(continueButton());
      await wait(tester, Duration.zero);

      expect(timesDone, 1);
      expect(client.sources, ["A podcast"]);
      expect(UserService.instance.shouldAskReferralSource, isFalse);
    },
  );

  testWidgets("Continue with an empty field sends nothing", (tester) async {
    await open(tester, asksSource: true);

    finishImport();
    await wait(tester, const Duration(seconds: 3));
    await tester.tap(continueButton());
    await wait(tester, Duration.zero);

    expect(timesDone, 1);
    expect(client.sources, isEmpty);
  });

  testWidgets("the screen stays until Continue is tapped", (tester) async {
    await open(tester, asksSource: true);

    await tester.enterText(find.byType(TextField), "A podcast");
    await tester.testTextInput.receiveAction(TextInputAction.done);
    finishImport();
    await wait(tester, const Duration(seconds: 30));

    expect(timesDone, 0);
    expect(client.sources, isEmpty);
    expect(fieldHasFocus(tester), isFalse);

    await tester.tap(continueButton());
    await wait(tester, Duration.zero);

    expect(timesDone, 1);
    expect(client.sources, ["A podcast"]);
  });

  testWidgets("tapping elsewhere on the screen keeps the keyboard open", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await tester.enterText(find.byType(TextField), "A podcast");
    await tester.tap(find.text(strings.gettingYourPhotosReady));
    await tester.pump();

    expect(fieldHasFocus(tester), isTrue);
  });

  testWidgets("the slow-import help shows only until the import finishes", (
    tester,
  ) async {
    final strings = await open(tester, asksSource: true);

    await wait(tester, const Duration(seconds: 61));
    expect(find.byTooltip(strings.contactSupport), findsOneWidget);

    finishImport();
    await wait(tester, Duration.zero);
    expect(find.byTooltip(strings.contactSupport), findsNothing);
    expect(timesDone, 0);
  });

  testWidgets("the later album-selection screen asks only once", (
    tester,
  ) async {
    await open(tester, asksSource: true, isOnboardingFlow: false);

    expect(find.byType(ReferralSourceBubble), findsOneWidget);
    expect(UserService.instance.shouldAskReferralSource, isFalse);

    await tester.pumpWidget(const SizedBox());
    expect(client.sources, isEmpty);
  });

  testWidgets("the album-selection screen can be left with Back", (
    tester,
  ) async {
    await open(tester, asksSource: true, isOnboardingFlow: false);
    final back = MaterialLocalizations.of(
      tester.element(find.byType(LoadingPhotosWidget)),
    ).backButtonTooltip;
    await tester.tap(find.byTooltip(back));
    await tester.pump();
    await wait(tester, const Duration(seconds: 1));

    expect(find.byType(LoadingPhotosWidget), findsNothing);
  });

  testWidgets("an answer that could not be sent is not sent again", (
    tester,
  ) async {
    await open(tester, asksSource: true);
    client.sourceFailure = StateError("offline");

    await tester.enterText(find.byType(TextField), "A podcast");
    finishImport();
    await wait(tester, const Duration(seconds: 3));
    await tester.tap(continueButton());
    await wait(tester, Duration.zero);

    expect(timesDone, 1);
    expect(client.sources, ["A podcast"]);
    expect(UserService.instance.shouldAskReferralSource, isFalse);
  });

  testWidgets("closing the screen before Continue keeps the question", (
    tester,
  ) async {
    await open(tester, asksSource: true);

    await tester.enterText(find.byType(TextField), "A podcast");
    finishImport();
    await wait(tester, const Duration(seconds: 3));
    await tester.pumpWidget(const SizedBox());

    expect(client.sources, isEmpty);
    expect(UserService.instance.shouldAskReferralSource, isTrue);
  });

  testWidgets("a latest-photos sign-up goes home on Continue", (tester) async {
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
    await wait(tester, const Duration(seconds: 3));
    expect(timesDone, 0);

    await tester.tap(continueButton());
    await wait(tester, Duration.zero);
    expect(timesDone, 1);
    final screen = tester.element(find.byType(LoadingPhotosWidget));
    expect(ModalRoute.of(screen)!.isCurrent, isTrue);
  });

  testWidgets("other accounts are not asked and leave when photos are ready", (
    tester,
  ) async {
    await open(tester, asksSource: false);
    expect(find.byType(ReferralSourceBubble), findsNothing);
    expect(continueButton(), findsNothing);

    finishImport();
    await wait(tester, Duration.zero);

    expect(timesDone, 1);
    expect(client.sources, isEmpty);
  });
}
