import "dart:async";
import "dart:convert";
import "dart:io";

import "package:dio/dio.dart";
import "package:ente_base/models/accounts.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/error-reporting/super_logging.dart";
import "package:photos/core/errors.dart";
import "package:photos/core/exceptions.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/account/user_service.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/settings/security/security_settings_page.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const email = "person@example.com";
  final requests = <Completer<String>>[];

  setUpAll(() async {
    EntePhotosRust.initMock(api: _PhotosRustApi(_AccountsClient(requests)));
    addTearDown(EntePhotosRust.dispose);
    const paths = MethodChannel("plugins.flutter.io/path_provider");
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final directory = await Directory.systemTemp.createTemp(
      "security-settings",
    );
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({
      Configuration.emailKey: email,
      Configuration.userIDKey: 1,
      Configuration.hasSecureTokenKey: true,
    });
    FlutterSecureStorage.setMockInitialValues({
      Configuration.tokenKey: "token",
      Configuration.keyKey: "a2V5",
    });
    final preferences = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(
      preferences,
      Dio(BaseOptions(headers: {HttpHeaders.userAgentHeader: "Photos"})),
      Dio(),
      Dio(),
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1.0.0",
        buildNumber: "1",
      ),
    );
    SuperLogging.appVersion = "test";
    await SuperLogging.main();
    await Configuration.instance.init(preferences);
    await UserService.instance.init();
  });

  setUp(() async {
    requests.clear();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(UserService.keyHasEnabledTwoFactor, true);
  });

  void respondWithProfile(Map<String, Object> profile) {
    requests.last.complete(
      jsonEncode({
        "email": email,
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

  test(
    "a failed details fetch keeps the cache and skips crash reports",
    () async {
      final userService = UserService.instance;
      final fetched = userService.getUserDetailsV2();
      respondWithProfile({});
      await fetched;
      final cached = userService.getCachedUserDetails()!.toJson();

      for (final failure in const [
        AccountsError.network(timeout: false),
        AccountsError.other(message: "expected value at line 1 column 1"),
      ]) {
        final assertion = expectLater(
          userService.getUserDetailsV2(),
          throwsA(
            allOf(
              isA<LocallyHandledError>(),
              isA<UserDetailsFetchError>().having(
                (error) => error.cause,
                "cause",
                failure,
              ),
            ),
          ),
        );
        requests.last.completeError(failure);
        await assertion;
      }
      expect(userService.getCachedUserDetails()!.toJson(), cached);
    },
  );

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

    requests.single.completeError(const AccountsError.network(timeout: false));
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

    requests.single.completeError(const AccountsError.network(timeout: false));
    await tester.pumpAndSettle();
    expect(retry, findsOneWidget);
    expect(loading, findsNothing);
    expect(toggle, findsNothing);

    userService.getUserDetailsV2().ignore();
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

class _AccountsClient extends Fake implements AccountsClient {
  final List<Completer<String>> requests;

  _AccountsClient(this.requests);

  @override
  Future<String> accountDetailsJson({
    required String token,
    required bool memoryCount,
  }) {
    final request = Completer<String>();
    requests.add(request);
    return request.future;
  }
}

class _PhotosRustApi extends Fake implements EntePhotosRustApi {
  final AccountsClient client;

  _PhotosRustApi(this.client);

  @override
  AccountsClient enteFrbLibAccountsCreateAccountsClient({
    required AccountsClientConfig config,
  }) => client;
}
