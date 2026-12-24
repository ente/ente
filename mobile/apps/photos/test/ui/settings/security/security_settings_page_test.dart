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

  testWidgets("2FA shows the cached status until a refresh confirms it", (
    tester,
  ) async {
    final userService = UserService.instance;

    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: const SecuritySettingsPage(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));

    final context = tester.element(find.byType(SecuritySettingsPage));
    final row = find.widgetWithText(SettingsItem, context.strings.twofactor);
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
        home: const SecuritySettingsPage(),
      ),
    );
    await tester.pump(const Duration(milliseconds: 1));

    final context = tester.element(find.byType(SecuritySettingsPage));
    final row = find.widgetWithText(SettingsItem, context.strings.twofactor);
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
