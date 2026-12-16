import 'dart:ui' as ui;

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_lock_screen/boot_clock.dart';
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:ente_lock_screen/ui/app_lock.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/rust.dart';

void main() {
  group('lifecycle content visibility', () {
    setUpAll(initializeTestRust);
    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      await LockScreenSettings.instance.init(_OfflineHost());
      await LockScreenSettings.instance.shouldShowLockScreen();
    });

    testWidgets('enabling a saved lock takes effect in the running app', (
      tester,
    ) async {
      await tester.pumpWidget(
        _buildAppLock(ThemeMode.light, lockScreen: const Text('Locked')),
      );
      await LockScreenSettings.instance.useDeviceLock();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Locked'), findsOneWidget);
    });

    testWidgets('removing the lock cancels a pending background lock', (
      tester,
    ) async {
      await LockScreenSettings.instance.useDeviceLock();
      await _pumpUnlockedApp(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await LockScreenSettings.instance.removeLock();
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(find.text('Unlock'), findsNothing);
      expect(await _paintedColor(tester), _sensitiveColor);
    });

    testWidgets('iOS covers interruptions without locking the session', (
      tester,
    ) async {
      await _pumpUnlockedApp(tester);
      expect(await _paintedColor(tester), _sensitiveColor);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(await _paintedColor(tester), Colors.white);
      expect(find.text('Unlock'), findsNothing);

      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(await _paintedColor(tester), _sensitiveColor);
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

    for (final elapsed in [
      const Duration(seconds: 1),
      const Duration(seconds: 6),
    ]) {
      testWidgets('iOS preserves the background lock delay after $elapsed', (
        tester,
      ) async {
        await _pumpUnlockedApp(tester);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
        await tester.pump(elapsed);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pumpAndSettle();

        if (elapsed.inSeconds < 5) {
          expect(await _paintedColor(tester), _sensitiveColor);
        } else {
          expect(find.text('Unlock'), findsOneWidget);
          expect(await _paintedColor(tester), isNot(_sensitiveColor));
          await tester.tap(find.text('Unlock'));
          await tester.pumpAndSettle();
          expect(await _paintedColor(tester), _sensitiveColor);
        }
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
    }

    for (final (name, pauses, succeeded, locks) in const [
      ('a failed one locks after a long pause', [6000], false, true),
      ('a successful one forgives a long pause', [6000], true, false),
      ('short pauses do not add up', [3000, 3000], false, false),
    ]) {
      testWidgets('in-app authentication: $name', (tester) async {
        var now = 0;
        LockScreenSettings.instance.clock = () => now;
        addTearDown(() => LockScreenSettings.instance.clock = bootClockMillis);
        await _pumpUnlockedApp(tester);
        final appLock = AppLock.of(
          tester.element(
            find.byWidgetPredicate(
              (widget) =>
                  widget is ColoredBox && widget.color == _sensitiveColor,
            ),
          ),
        )!;

        expect(appLock.suspendForAuthentication(), isTrue);
        expect(appLock.suspendForAuthentication(), isFalse);
        for (final pause in pauses) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.paused,
          );
          await tester.pump();
          now += pause;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await tester.pump();
          now += 10000;
        }
        expect(find.text('Unlock'), findsNothing);
        appLock.resumeAfterAuthentication(succeeded: succeeded);
        await tester.pumpAndSettle();

        expect(find.text('Unlock'), locks ? findsOneWidget : findsNothing);
      });
    }

    testWidgets('in-app authentication: a success while paused still locks', (
      tester,
    ) async {
      await _pumpUnlockedApp(tester);
      final appLock = AppLock.of(
        tester.element(
          find.byWidgetPredicate(
            (widget) => widget is ColoredBox && widget.color == _sensitiveColor,
          ),
        ),
      )!;

      appLock.suspendForAuthentication();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      appLock.resumeAfterAuthentication(succeeded: true);
      await tester.pump(const Duration(seconds: 6));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();

      expect(find.text('Unlock'), findsOneWidget);
    });
  }, skip: rustTestSkipReason);

  testWidgets('updates theme mode after startup', (tester) async {
    await tester.pumpWidget(
      _buildAppLock(
        ThemeMode.dark,
        child: Builder(
          builder: (context) => Column(
            children: [
              Text(Theme.of(context).brightness.name),
              GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => AppLock.of(context)!.setThemeMode(ThemeMode.light),
                child: const Text('Use light'),
              ),
            ],
          ),
        ),
      ),
    );

    expect(find.text('dark'), findsOneWidget);

    await tester.tap(find.text('Use light'));
    await tester.pumpAndSettle();

    expect(find.text('light'), findsOneWidget);
  });

  testWidgets('syncs theme mode when savedThemeMode changes', (tester) async {
    await tester.pumpWidget(_buildAppLock(ThemeMode.dark));

    expect(find.text('dark'), findsOneWidget);

    await tester.pumpWidget(_buildAppLock(ThemeMode.light));
    await tester.pumpAndSettle();

    expect(find.text('light'), findsOneWidget);
  });

  testWidgets('covers unlocked content until unlock', (tester) async {
    await tester.pumpWidget(
      _buildAppLock(
        ThemeMode.light,
        child: Builder(
          builder: (context) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => AppLock.of(context)!.showLockScreen(),
            child: const Text('secret content'),
          ),
        ),
        lockScreen: Builder(
          builder: (context) => TextButton(
            onPressed: () => AppLock.of(context)!.didUnlock(),
            child: const Text('Unlock'),
          ),
        ),
      ),
    );

    final obscurer = find.byKey(appLockContentObscurerKey, skipOffstage: false);

    expect(obscurer, findsNothing);

    await tester.tap(find.text('secret content'));
    await tester.pumpAndSettle();

    expect(obscurer, findsOneWidget);

    await tester.pump(const Duration(seconds: 1));

    expect(obscurer, findsOneWidget);

    await tester.tap(find.text('Unlock'));
    await tester.pumpAndSettle();

    expect(obscurer, findsNothing);
  });
}

const _sensitiveColor = Color(0xFFFF0000);
const _paintBoundary = ValueKey('app lock painted output');

Future<void> _pumpUnlockedApp(WidgetTester tester) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    RepaintBoundary(
      key: _paintBoundary,
      child: _buildAppLock(
        ThemeMode.light,
        enabled: true,
        child: const ColoredBox(color: _sensitiveColor),
        lockScreen: Builder(
          builder: (context) => TextButton(
            onPressed: () => AppLock.of(context)!.didUnlock(),
            child: const Text('Unlock'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Unlock'));
  await tester.pumpAndSettle();
}

Future<Color?> _paintedColor(WidgetTester tester) => tester.runAsync(() async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_paintBoundary),
  );
  final image = await boundary.toImage();
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final offset = ((image.height ~/ 2) * image.width + image.width ~/ 2) * 4;
  final color = Color.fromARGB(
    data.getUint8(offset + 3),
    data.getUint8(offset),
    data.getUint8(offset + 1),
    data.getUint8(offset + 2),
  );
  image.dispose();
  return color;
});

class _OfflineHost extends Fake implements LockScreenHost {
  @override
  LockScreenData get lockScreenData => const LockScreenData();

  @override
  LockPolicy get lockPolicy => Configuration.instance.lockPolicy;

  @override
  bool isLoggedIn() => false;

  @override
  Future<void> logout() async {}
}

Widget _buildAppLock(
  ThemeMode savedThemeMode, {
  Widget? child,
  Widget lockScreen = const SizedBox.shrink(),
  bool debugShowCheckedModeBanner = true,
  bool enabled = false,
}) {
  return AppLock(
    builder: (_) =>
        child ??
        Builder(builder: (context) => Text(Theme.of(context).brightness.name)),
    lockScreen: lockScreen,
    enabled: enabled,
    savedThemeMode: savedThemeMode,
    lightTheme: ThemeData(
      brightness: Brightness.light,
      scaffoldBackgroundColor: Colors.white,
    ),
    darkTheme: ThemeData(brightness: Brightness.dark),
    debugShowCheckedModeBanner: debugShowCheckedModeBanner,
    supportedLocales: const [Locale('en')],
    localizationsDelegates: const <LocalizationsDelegate<dynamic>>[],
    localeListResolutionCallback: (_, supportedLocales) =>
        supportedLocales.first,
  );
}
