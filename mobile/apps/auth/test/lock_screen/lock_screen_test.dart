import 'dart:async';
import 'dart:convert';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_lock_screen/boot_clock.dart';
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:ente_lock_screen/ui/app_lock_gate.dart';
import 'package:ente_lock_screen/ui/lock_screen.dart';
import 'package:ente_lock_screen/ui/lock_screen_pin.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/rust.dart';

void main() {
  group('app lock presentation', _tests, skip: rustTestSkipReason);
}

void _tests() {
  setUpAll(initializeTestRust);
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = LockScreenSettings.instance;
  late _Account account;
  var now = 0;

  setUp(() {
    account = _Account();
    now = 0;
    settings.clock = () => now;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() => settings.clock = bootClockMillis);

  Future<void> load({required int attempts, int? deadline}) async {
    FlutterSecureStorage.setMockInitialValues({
      LockScreenSettings.configKey: jsonEncode({
        'v': 1,
        'method': 'pin',
        'hash': 'AA==',
        'salt': 'AAAAAAAAAAAAAAAAAAAAAA==',
        'memLimit': 67108864,
        'opsLimit': 4,
        'autoLockMs': 5000,
      }),
      LockScreenSettings.stateKey: jsonEncode({
        'v': 1,
        'failedAttempts': attempts,
        'cooldownUntil': ?deadline,
      }),
    });
    await settings.init(account);
    await settings.shouldShowLockScreen();
  }

  AppLock app({
    required bool locked,
    required Widget Function(Object?) content,
  }) => AppLock(
    builder: content,
    enabled: locked,
    lockScreen: LockScreen(account),
    savedThemeMode: ThemeMode.light,
    supportedLocales: const [Locale('en')],
    localizationsDelegates: StringsLocalizations.localizationsDelegates,
    localeListResolutionCallback: null,
  );

  testWidgets(
    'prompts and allows another tap before the first lifecycle event',
    (tester) async {
      await tester.runAsync(() => load(attempts: 0));
      tester.binding.resetInternalState();
      expect(tester.binding.lifecycleState, isNull);
      await tester.pumpWidget(
        app(locked: true, content: (_) => const SizedBox()),
      );
      await tester.pumpAndSettle();
      expect(find.byType(LockScreenPin), findsOneWidget);
      Navigator.of(tester.element(find.byType(LockScreenPin))).pop(false);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tap to unlock'));
      await tester.pumpAndSettle();
      expect(find.byType(LockScreenPin), findsOneWidget);
    },
  );

  for (final coldLaunch in [true, false]) {
    testWidgets(
      'automatic logout from ${coldLaunch ? "launch" : "a pushed lock"} opens a usable signed-out app',
      (tester) async {
        await tester.runAsync(() => load(attempts: 10));
        final innerNavigator = GlobalKey<NavigatorState>();
        var tapped = false;
        await tester.pumpWidget(
          app(
            locked: coldLaunch,
            content: (_) => Navigator(
              key: innerNavigator,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: TextButton(
                    onPressed: () => tapped = true,
                    child: Text(account.loggedIn ? 'Account' : 'Sign in'),
                  ),
                ),
              ),
            ),
          ),
        );
        if (!coldLaunch) {
          final lock = AppLock.of(tester.element(find.text('Account')))!;
          unawaited(lock.showLockScreen());
        }
        for (var frame = 0; frame < 12; frame++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(account.loggedIn, isFalse);
        expect(find.byType(LockScreen), findsNothing);
        await tester.tap(find.text('Sign in'));
        expect(tapped, isTrue);
      },
    );
  }

  testWidgets('recomputes the cooldown as soon as the app resumes', (
    tester,
  ) async {
    await tester.runAsync(() => load(attempts: 5, deadline: 30000));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      app(locked: true, content: (_) => const SizedBox()),
    );
    await tester.pump();
    expect(find.text('30s'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    now = 28000;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('2s'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('startup keeps content hidden until a retry reads the lock', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    FlutterSecureStorage.setMockInitialValues({'ls_pin': 'hash'});
    await tester.runAsync(() => settings.init(account));
    await tester.pumpWidget(
      AppLockGate(
        builder: (enabled) =>
            Text('App lock: $enabled', textDirection: TextDirection.ltr),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('App lock:'), findsNothing);
    FlutterSecureStorage.setMockInitialValues({
      'ls_pin': 'hash',
      'ls_salt': 'salt',
    });
    await tester.tap(find.byType(TextButton));
    await tester.pumpAndSettle();
    expect(find.text('App lock: true'), findsOneWidget);
  });
}

class _Account implements LockScreenHost {
  bool loggedIn = true;
  @override
  LockPolicy get lockPolicy => Configuration.instance.lockPolicy;
  @override
  bool isLoggedIn() => loggedIn;
  @override
  Future<void> logout() async {
    loggedIn = false;
  }
}
