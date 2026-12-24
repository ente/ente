import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_lock_screen/boot_clock.dart';
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:ente_lock_screen/ui/lock_screen.dart';
import 'package:ente_lock_screen/ui/lock_screen_confirm_pin.dart';
import 'package:ente_lock_screen/ui/lock_screen_options.dart';
import 'package:ente_lock_screen/ui/lock_screen_password.dart';
import 'package:ente_lock_screen/ui/lock_screen_pin.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/lock.dart';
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

  Future<void> load({
    required int attempts,
    int? deadline,
    LockMethod method = LockMethod.pin,
  }) async {
    FlutterSecureStorage.setMockInitialValues({
      LockScreenSettings.configKey: jsonEncode({
        'v': 1,
        'method': method.name,
        ...testLockVerifier,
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
    bool? locked,
    bool Function()? forceLockOnLaunch,
    Widget? lockScreen,
    ThemeData? theme,
    required Widget Function(Object?) content,
  }) => AppLock(
    builder: content,
    enabled: locked,
    lockScreen: lockScreen ?? LockScreen(account),
    lightTheme: theme,
    forceLockOnLaunch: forceLockOnLaunch,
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

  for (final method in [LockMethod.pin, LockMethod.password]) {
    testWidgets(
      'a failed ${method.name} storage write keeps the input usable',
      (tester) async {
        await tester.runAsync(() => load(attempts: 0, method: method));
        FlutterSecureStorage.setMockInitialValues(
          Map<String, String>.unmodifiable({}),
        );
        await tester.pumpWidget(
          app(locked: true, content: (_) => const SizedBox()),
        );
        await tester.pumpAndSettle();
        final input = find.byType(EditableText);
        await tester.enterText(
          input,
          method == LockMethod.pin ? '1234' : 'password',
        );
        if (method == LockMethod.password) {
          await tester.testTextInput.receiveAction(TextInputAction.done);
        }
        await tester.pumpAndSettle();
        expect(find.text('Something went wrong'), findsOneWidget);
        expect(tester.widget<EditableText>(input).controller.text, isEmpty);
        expect(
          find.byType(
            method == LockMethod.pin ? LockScreenPin : LockScreenPassword,
          ),
          findsOneWidget,
        );
        expect(settings.getInvalidAttemptCount(), 0);
      },
    );
  }

  for (final newPin in [false, true]) {
    testWidgets('asks for the ${newPin ? 6 : 4} digits of the stored PIN', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await load(attempts: 0);
        if (newPin) await settings.setPin('123456');
      });
      await tester.pumpWidget(
        app(locked: true, content: (_) => const SizedBox()),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<PinInputComponent>(find.byType(PinInputComponent)).length,
        newPin ? 6 : 4,
      );
    });
  }

  testWidgets('replaces a four-digit PIN and unlocks after restart', (
    tester,
  ) async {
    const pin = '012345';
    final input = find.byType(EditableText);
    await tester.runAsync(() => load(attempts: 0));
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: LockScreenOptions(),
      ),
    );
    await tester.pumpAndSettle();
    final options = tester.element(find.byType(LockScreenOptions));
    await tester.tap(find.text(options.strings.pinLock));
    await tester.pumpAndSettle();
    await tester.enterText(input, pin.substring(0, 4));
    await tester.pumpAndSettle();
    expect(find.byType(LockScreenPin), findsOneWidget);
    await tester.enterText(input, pin);
    await tester.pumpAndSettle();
    expect(find.byType(LockScreenConfirmPin), findsOneWidget);

    Future<void> submitPinAndExpect(Finder destination) async {
      await tester.enterText(input, pin);
      // The Rust verifier runs outside the widget test clock.
      final timer = Stopwatch()..start();
      while (destination.evaluate().isEmpty &&
          timer.elapsed < const Duration(seconds: 10)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
      expect(destination, findsOneWidget);
    }

    await submitPinAndExpect(find.byType(LockScreenOptions));
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() => settings.init(account));
    await tester.pumpWidget(app(content: (_) => const Text('Unlocked')));
    await tester.pumpAndSettle();
    expect(find.byType(LockScreenPin), findsOneWidget);
    await submitPinAndExpect(find.text('Unlocked'));
  });

  for (final cancelWhileInactive in [true, false]) {
    testWidgets(
      'device lock cancel stays dismissed, cancel before resume = $cancelWhileInactive',
      (tester) async {
        const channel = MethodChannel('plugins.flutter.io/local_auth');
        final messenger = tester.binding.defaultBinaryMessenger;
        var prompts = 0;
        final cancelled = Completer<bool>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method != 'authenticate') return true;
          prompts++;
          return prompts == 1 ? cancelled.future : false;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        FlutterSecureStorage.setMockInitialValues({});
        SharedPreferences.setMockInitialValues({
          'should_show_lock_screen': true,
        });
        await tester.runAsync(() async {
          await settings.init(account);
          await settings.shouldShowLockScreen();
        });
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpWidget(
          app(locked: true, content: (_) => const SizedBox()),
        );
        await tester.pumpAndSettle();
        expect(prompts, 1);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        if (!cancelWhileInactive) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        cancelled.complete(false);
        await tester.pump();
        if (cancelWhileInactive) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        await tester.pumpAndSettle();
        expect(prompts, 1);
        await tester.tap(find.text('Tap to unlock'));
        await tester.pumpAndSettle();
        expect(prompts, 2);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(prompts, 3);
      },
    );
  }

  testWidgets(
    'a marker-only offline lock requires successful device authentication',
    (tester) async {
      account.offline = true;
      account.loggedIn = false;
      const channel = MethodChannel('plugins.flutter.io/local_auth');
      final messenger = tester.binding.defaultBinaryMessenger;
      var authenticated = false;
      messenger.setMockMethodCallHandler(
        channel,
        (call) async => call.method == 'authenticate' ? authenticated : true,
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      SharedPreferences.setMockInitialValues({'ls_is_app_lock_set': true});
      FlutterSecureStorage.setMockInitialValues({});
      await tester.runAsync(() => settings.init(account));
      await tester.pumpWidget(app(content: (_) => const Text('Offline codes')));
      await tester.pumpAndSettle();
      expect(settings.lockMethod, LockMethod.device);
      expect(find.text('Offline codes'), findsNothing);
      expect(find.text('Tap to unlock'), findsOneWidget);

      authenticated = true;
      await tester.tap(find.text('Tap to unlock'));
      await tester.pumpAndSettle();
      expect(find.text('Offline codes'), findsOneWidget);
    },
  );

  testWidgets('a cooldown started during a prompt still resumes', (
    tester,
  ) async {
    await tester.runAsync(() => load(attempts: 4));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(
      app(locked: true, content: (_) => const SizedBox()),
    );
    await tester.pumpAndSettle();
    expect(await tester.runAsync(() => settings.verifySecret('0000')), isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    Navigator.of(tester.element(find.byType(LockScreenPin))).pop(false);
    await tester.pumpAndSettle();
    now = 28000;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.text('2s'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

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

  for (final disposeWhileLoading in [false, true]) {
    testWidgets(
      'the initial gate releases a deferred frame, disposed = $disposeWhileLoading',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        try {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
          FlutterSecureStorage.setMockInitialValues({});
          await tester.runAsync(() => settings.init(account));
          tester.binding.resetFirstFrameSent();
          await tester.pumpWidget(
            app(content: (_) => const SizedBox(key: Key('ready'))),
          );
          expect(tester.binding.sendFramesToEngine, isFalse);
          if (disposeWhileLoading) await tester.pumpWidget(const SizedBox());
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pumpAndSettle();
          expect(tester.binding.sendFramesToEngine, isTrue);
          expect(
            find.byKey(const Key('ready')),
            disposeWhileLoading ? findsNothing : findsOneWidget,
          );
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      },
    );
  }

  testWidgets(
    'a background logout clears the lock before the launch load resumes',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        final records = {
          LockScreenSettings.configKey:
              '{"v":1,"method":"device","autoLockMs":5000}',
        };
        FlutterSecureStorage.setMockInitialValues(records);
        await tester.runAsync(() => settings.init(account));
        await tester.pumpWidget(app(content: (_) => const Text('Signed out')));

        var loggedOut = false;
        unawaited(account.logout().then((_) => loggedOut = true));
        await tester.pump();
        expect(loggedOut, isTrue);
        expect(records, isEmpty);
        expect(find.text('Signed out'), findsNothing);

        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();
        expect(find.text('Signed out'), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  for (final (description, records, canLogOut) in [
    (
      'unsupported lock version',
      {LockScreenSettings.configKey: '{"v":2,"autoLockMs":5000}'},
      true,
    ),
    (
      'malformed attempt state',
      {
        LockScreenSettings.configKey: '{"v":1,"autoLockMs":5000}',
        LockScreenSettings.stateKey: '{"v":1,"failedAttempts":"unknown"}',
      },
      true,
    ),
    ('unavailable storage', _UnavailableStorage(), false),
  ]) {
    testWidgets('recovery actions for $description', (tester) async {
      SharedPreferences.setMockInitialValues({'ls_is_app_lock_set': true});
      FlutterSecureStorage.setMockInitialValues(records);
      await tester.runAsync(() => settings.init(account));
      await tester.pumpWidget(
        app(content: (_) => const Text('Account content')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Account content'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Logout'), canLogOut ? findsOneWidget : findsNothing);
    });
  }

  testWidgets('recovery logout can be retried after a connection failure', (
    tester,
  ) async {
    final request = Completer<void>();
    account.logoutThisDevice = (context) async {
      if (request.isCompleted) return account.logout();
      await request.future;
      Timer(const Duration(milliseconds: 150), () {
        if (context.mounted) {
          ScaffoldMessenger.of(
            context,
          ).showSnackBar(const SnackBar(content: Text('Connection failed')));
        }
      });
      throw StateError('Connection failed');
    };
    FlutterSecureStorage.setMockInitialValues({'ls_password': 'hash'});
    await tester.runAsync(() => settings.init(account));
    await tester.pumpWidget(app(content: (_) => const Text('Signed out')));
    await tester.pumpAndSettle();

    Future<void> confirmLogout() async {
      await tester.tap(find.widgetWithText(TextButton, 'Logout'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('Logout'),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    await tester.tap(find.text('Logout'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(account.loggedIn, isTrue);

    await confirmLogout();
    for (final label in ['Retry', 'Logout']) {
      final button = tester.widget<TextButton>(
        find.widgetWithText(TextButton, label),
      );
      expect(button.onPressed, isNull);
    }
    request.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpAndSettle();
    expect(find.text('Connection failed'), findsOneWidget);
    expect(find.text('Signed out'), findsNothing);
    expect(account.loggedIn, isTrue);

    await confirmLogout();
    await tester.pumpAndSettle();
    expect(account.loggedIn, isFalse);
    expect(find.text('Signed out'), findsOneWidget);
  });

  testWidgets(
    'guest view locks on launch without keeping background lock enabled',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      await tester.runAsync(() => settings.init(account));
      await tester.pumpWidget(
        app(
          forceLockOnLaunch: () => true,
          content: (_) => const Text('Guest content'),
          lockScreen: Builder(
            builder: (context) => TextButton(
              onPressed: () => AppLock.of(context)!.didUnlock(),
              child: const Text('Unlock'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsOneWidget);
      expect(find.text('Guest content'), findsNothing);

      await tester.tap(find.text('Unlock'));
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsNothing);
      expect(find.text('Guest content'), findsOneWidget);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now += 6000;
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsNothing);
      expect(find.text('Guest content'), findsOneWidget);
      expect(
        find.byKey(appLockContentObscurerKey, skipOffstage: false),
        findsNothing,
      );
    },
  );

  testWidgets('startup keeps content hidden until a retry reads the lock', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    account.offline = true;
    FlutterSecureStorage.setMockInitialValues({'ls_pin': testPinHash});
    await tester.runAsync(() => settings.init(account));
    await tester.pumpWidget(
      app(
        theme: ThemeData.light().copyWith(
          scaffoldBackgroundColor: Colors.amber,
        ),
        content: (_) => const Text('Account content'),
        lockScreen: const Text('Locked'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Account content'), findsNothing);
    expect(
      Theme.of(tester.element(find.text('Retry'))).scaffoldBackgroundColor,
      Colors.amber,
    );
    expect(find.text('Logout'), findsNothing);
    expect(tester.binding.sendFramesToEngine, isTrue);
    FlutterSecureStorage.setMockInitialValues({
      'ls_pin': testPinHash,
      'ls_salt': testLockSalt,
    });
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Locked'), findsOneWidget);
  });
}

class _Account implements LockScreenHost {
  bool loggedIn = true;
  bool offline = false;
  late Future<void> Function(BuildContext) logoutThisDevice = (_) => logout();
  @override
  LockPolicy get lockPolicy => Configuration.instance.lockPolicy;
  @override
  LockScreenData? get lockScreenData {
    if (offline) return const LockScreenData();
    return loggedIn ? LockScreenData(logoutThisDevice: logoutThisDevice) : null;
  }

  @override
  bool isLoggedIn() => loggedIn;
  @override
  Future<void> logout() async {
    loggedIn = false;
    await LockScreenSettings.instance.clearAfterLogout();
  }
}

class _UnavailableStorage extends MapView<String, String> {
  _UnavailableStorage() : super({});

  @override
  String? operator [](Object? key) {
    if (key == 'ls_pin') throw PlatformException(code: 'unavailable');
    return super[key];
  }
}
