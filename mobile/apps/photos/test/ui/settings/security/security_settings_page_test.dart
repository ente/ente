import "dart:async";
import "dart:convert";

import "package:ente_account_settings/account_settings.dart";
import "package:ente_base/models/accounts.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/error-reporting/super_logging.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/ui/settings/security/security_settings_page.dart";
import "package:photos/ui/settings/security/two_factor_settings_page.dart";
import "package:shared_preferences/shared_preferences.dart";

import "../../account/accounts_test_support.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final host = _SecurityHost();
  final requests = host.detailsRequests;

  setUpAll(() async {
    FlutterSecureStorage.setMockInitialValues({
      Configuration.tokenKey: "token",
      Configuration.keyKey: "a2V5",
    });
    AccountSettings.instance.init(host: host);
    await initializeAccountsTest(
      FakeAccountsClient(),
      initialPreferences: {
        Configuration.userIDKey: 1,
        Configuration.hasSecureTokenKey: true,
      },
    );
    SuperLogging.appVersion = "test";
    await SuperLogging.main();
  });

  setUp(() async {
    requests.clear();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(UserService.keyHasEnabledTwoFactor, true);
    await preferences.setBool(UserService.kIsEmailMFAEnabled, false);
  });

  void respondWithProfile(Map<String, Object> profile) {
    requests.last.complete(
      jsonEncode({
        "email": "person@example.com",
        "usage": 0,
        "subscription": {
          "productID": "free",
          "storage": 0,
          "originalTransactionID": "",
          "paymentProvider": "",
          "expiryTime": 0,
          "price": "",
          "period": "",
        },
        "profileData": profile,
      }),
    );
  }

  testWidgets("Security navigates to two-factor authentication settings", (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const SecuritySettingsPage(),
      ),
    );
    await tester.pump();

    final context = tester.element(find.byType(SecuritySettingsPage));
    final l10n = context.strings;
    final twoFactorRow = find.widgetWithText(
      SettingsItem,
      l10n.twoFactorAuthTitle,
    );
    final emailRow = find.widgetWithText(
      SettingsItem,
      l10n.emailVerificationToggle,
    );
    final emailToggle = find.descendant(
      of: emailRow,
      matching: find.byType(ToggleSwitchComponent),
    );
    expect(twoFactorRow, findsOneWidget);
    expect(
      find.descendant(
        of: twoFactorRow,
        matching: find.byIcon(Icons.chevron_right_outlined),
      ),
      findsOneWidget,
    );
    final securityTitles = tester
        .widgetList<SettingsItem>(find.byType(SettingsItem))
        .map((item) => item.title)
        .toList();
    expect(securityTitles, [
      l10n.twoFactorAuthTitle,
      l10n.emailVerificationToggle,
      l10n.appLock,
      l10n.crashReporting,
      l10n.activeSessions,
    ]);
    expect(tester.widget<ToggleSwitchComponent>(emailToggle).selected, isFalse);
    expect(requests, hasLength(1));

    await tester.tap(twoFactorRow);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.byType(TwoFactorSettingsPage), findsOneWidget);
    expect(requests, hasLength(1));

    final authenticatorRow = find.widgetWithText(
      SettingsItem,
      l10n.authenticatorApp,
    );
    final passkeysRow = find.widgetWithText(SettingsItem, l10n.passkeys);
    expect(authenticatorRow, findsOneWidget);
    expect(
      tester
          .widget<ToggleSwitchComponent>(
            find.descendant(
              of: authenticatorRow,
              matching: find.byType(ToggleSwitchComponent),
            ),
          )
          .onChanged,
      isNull,
    );
    expect(passkeysRow, findsOneWidget);
    expect(
      find.descendant(
        of: passkeysRow,
        matching: find.byIcon(Icons.chevron_right_outlined),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: passkeysRow,
        matching: find.byType(ToggleSwitchComponent),
      ),
      findsNothing,
    );

    respondWithProfile({"isEmailMFAEnabled": true, "isTwoFactorEnabled": true});
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<ToggleSwitchComponent>(
            find.descendant(
              of: authenticatorRow,
              matching: find.byType(ToggleSwitchComponent),
            ),
          )
          .onChanged,
      isNotNull,
    );
    expect(
      tester
          .widget<ToggleSwitchComponent>(
            find.descendant(
              of: find.widgetWithText(
                SettingsItem,
                l10n.emailVerificationToggle,
              ),
              matching: find.byType(ToggleSwitchComponent),
            ),
          )
          .selected,
      isTrue,
    );
  });

  testWidgets("2FA shows the cached status until a refresh confirms it", (
    tester,
  ) async {
    final userService = UserService.instance;

    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const TwoFactorSettingsPage(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));

    final context = tester.element(find.byType(TwoFactorSettingsPage));
    final row = find.widgetWithText(
      SettingsItem,
      context.strings.authenticatorApp,
    );
    final toggle = find.descendant(
      of: row,
      matching: find.byType(ToggleSwitchComponent),
    );
    final loading = find.descendant(
      of: row,
      matching: find.byType(LoadingComponent),
    );
    final retry = find.byTooltip(context.strings.retry);
    expect(loading, findsNothing);
    expect(tester.widget<ToggleSwitchComponent>(toggle).selected, isTrue);
    expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNull);

    requests.single.completeError(const AccountsError.network(timeout: true));
    await tester.pumpAndSettle();
    expect(retry, findsOneWidget);
    expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNull);

    await tester.tap(retry);
    await tester.pump(const Duration(milliseconds: 1));
    expect(retry, findsNothing);
    expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNull);
    respondWithProfile({});
    await tester.pumpAndSettle();
    expect(retry, findsOneWidget);
    expect(tester.widget<ToggleSwitchComponent>(toggle).selected, isTrue);
    expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNull);
    expect(userService.hasEnabledTwoFactor(), isTrue);

    await tester.tap(retry);
    await tester.pump(const Duration(milliseconds: 1));
    respondWithProfile({"isTwoFactorEnabled": false});
    await tester.pumpAndSettle();
    expect(retry, findsNothing);
    expect(tester.widget<ToggleSwitchComponent>(toggle).selected, isFalse);
    expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNotNull);
    expect(userService.hasEnabledTwoFactor(), isFalse);
    expect(requests, hasLength(3));
  });

  testWidgets("2FA without a cached status refetches after an outside change", (
    tester,
  ) async {
    final userService = UserService.instance;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove(UserService.keyHasEnabledTwoFactor);

    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const TwoFactorSettingsPage(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));

    final context = tester.element(find.byType(TwoFactorSettingsPage));
    final row = find.widgetWithText(
      SettingsItem,
      context.strings.authenticatorApp,
    );
    final toggle = find.descendant(
      of: row,
      matching: find.byType(ToggleSwitchComponent),
    );
    final loading = find.descendant(
      of: row,
      matching: find.byType(LoadingComponent),
    );
    final retry = find.byTooltip(context.strings.retry);
    expect(loading, findsOneWidget);
    expect(toggle, findsNothing);

    requests.single.completeError(const AccountsError.network(timeout: true));
    await tester.pumpAndSettle();
    expect(retry, findsOneWidget);
    expect(loading, findsNothing);
    expect(toggle, findsNothing);

    userService.getUserDetails().ignore();
    await tester.pump(const Duration(milliseconds: 1));
    respondWithProfile({"isTwoFactorEnabled": false});
    await tester.pump(const Duration(milliseconds: 1));
    expect(retry, findsNothing);
    expect(tester.widget<ToggleSwitchComponent>(toggle).selected, isFalse);
    expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNull);

    respondWithProfile({"isTwoFactorEnabled": false});
    await tester.pumpAndSettle();
    expect(tester.widget<ToggleSwitchComponent>(toggle).selected, isFalse);
    expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNotNull);
    expect(requests, hasLength(3));
  });

  testWidgets(
    "Reopening two-factor settings after a failed refresh starts a fresh request",
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: const SecuritySettingsPage(),
        ),
      );
      await tester.pump();

      final securityContext = tester.element(find.byType(SecuritySettingsPage));
      final l10n = securityContext.strings;
      final twoFactorRow = find.widgetWithText(
        SettingsItem,
        l10n.twoFactorAuthTitle,
      );
      await tester.tap(twoFactorRow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(requests, hasLength(1));

      requests.last.completeError(const AccountsError.network(timeout: true));
      await tester.pumpAndSettle();

      final retry = find.byTooltip(l10n.retry);
      expect(retry, findsOneWidget);

      await tester.tap(retry);
      await tester.pump(const Duration(milliseconds: 1));
      expect(requests, hasLength(2));

      respondWithProfile({"isTwoFactorEnabled": false});
      await tester.pumpAndSettle();

      final toggle = find.descendant(
        of: find.widgetWithText(SettingsItem, l10n.authenticatorApp),
        matching: find.byType(ToggleSwitchComponent),
      );
      expect(tester.widget<ToggleSwitchComponent>(toggle).selected, isFalse);
      expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNotNull);

      Navigator.of(tester.element(find.byType(TwoFactorSettingsPage))).pop();
      await tester.pumpAndSettle();

      await tester.tap(twoFactorRow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(requests, hasLength(3));
      expect(retry, findsNothing);

      respondWithProfile({"isTwoFactorEnabled": false});
      await tester.pumpAndSettle();
      expect(tester.widget<ToggleSwitchComponent>(toggle).selected, isFalse);
      expect(tester.widget<ToggleSwitchComponent>(toggle).onChanged, isNotNull);
    },
  );
}

class _SecurityHost extends Fake implements AccountSettingsHost, Session {
  final detailsRequests = <Completer<String>>[];

  @override
  Session session() => this;

  @override
  Future<String> accountDetailsJson() {
    final request = Completer<String>();
    detailsRequests.add(request);
    return request.future;
  }
}
