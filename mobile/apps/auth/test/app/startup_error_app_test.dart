import 'dart:async';

import 'package:ente_auth/app/startup.dart';
import 'package:ente_auth/app/view/startup_error_app.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_components/hugeicons.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/theme/theme_config.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  final l10n = lookupStringsLocalizations(const Locale('en'));

  setUpAll(() {
    AppThemeConfig.initialize(EnteApp.auth);
    ComponentTheme.configure(app: ComponentApp.auth);
  });

  group('StartupInitializer', () {
    test('runs all steps once in order when all succeed', () async {
      final calls = <String>[];
      final initializer = StartupInitializer([
        () async => calls.add('first'),
        () async => calls.add('second'),
        () async => calls.add('third'),
      ]);

      await initializer.run();
      await initializer.run();

      expect(calls, ['first', 'second', 'third']);
    });

    test(
      'resumes from the failed step without re-running completed steps',
      () async {
        final calls = <String>[];
        var shouldFailSecond = true;
        final initializer = StartupInitializer([
          () async => calls.add('first'),
          () async {
            calls.add('second');
            if (shouldFailSecond) {
              throw StateError('boom');
            }
          },
          () async => calls.add('third'),
        ]);

        await expectLater(initializer.run(), throwsA(isA<StateError>()));
        expect(calls, ['first', 'second']);

        shouldFailSecond = false;
        await initializer.run();
        expect(calls, ['first', 'second', 'second', 'third']);
      },
    );
  });

  group('isKeyringStartupError', () {
    test('matches only Libsecret error PlatformExceptions', () {
      expect(
        isKeyringStartupError(
          PlatformException(
            code: 'Libsecret error',
            message: 'Failed to unlock the keyring',
          ),
        ),
        isTrue,
      );
      expect(
        isKeyringStartupError(
          PlatformException(code: 'IOError', message: 'Disk full'),
        ),
        isFalse,
      );
      expect(isKeyringStartupError(StateError('Libsecret error')), isFalse);
    });
  });

  group('formatStartupError', () {
    test('omits null fields and preserves details on PlatformException', () {
      expect(
        formatStartupError(
          PlatformException(
            code: 'Libsecret error',
            message: 'Failed to unlock the keyring',
          ),
        ),
        'PlatformException(Libsecret error: Failed to unlock the keyring)',
      );
      expect(
        formatStartupError(
          PlatformException(
            code: 'Libsecret error',
            message: 'Failed to unlock the keyring',
            details: 'DBus.Error.NoReply',
          ),
        ),
        'PlatformException(Libsecret error: Failed to unlock the keyring: '
        'DBus.Error.NoReply)',
      );
    });

    test('includes version, log path, and stack trace in details', () {
      final stackTrace = StackTrace.fromString('#0 main (main.dart:1:1)');
      final details = formatStartupErrorDetails(
        PlatformException(
          code: 'Libsecret error',
          message: 'Failed to unlock the keyring',
        ),
        stackTrace: stackTrace,
        appVersion: '4.4.28+1007',
        logFilePath: '/tmp/ente/logs/today.txt',
      );

      expect(
        details,
        'Ente Auth 4.4.28+1007\n'
        'PlatformException(Libsecret error: Failed to unlock the keyring)\n'
        'Log file: /tmp/ente/logs/today.txt\n\n'
        '#0 main (main.dart:1:1)',
      );
    });
  });

  group('runAuthStartup', () {
    testWidgets(
      'shows error app on init failure, surfaces failed retries, and launches '
      'the main app once recovery succeeds',
      (tester) async {
        final calls = <String>[];
        final loggedErrors = <Object>[];
        var shouldFail = true;
        String? savedLocale = 'fr';

        final root = ValueNotifier<Widget>(const SizedBox.shrink());
        addTearDown(root.dispose);
        await tester.pumpWidget(
          ValueListenableBuilder<Widget>(
            valueListenable: root,
            builder: (_, child, _) => child,
          ),
        );

        final initializer = StartupInitializer([
          () async => calls.add('first'),
          () async {
            calls.add('second');
            if (shouldFail) {
              throw PlatformException(
                code: 'Libsecret error',
                message: 'Failed to unlock the keyring',
              );
            }
            // Simulate auto-logout clearing the saved locale during init.
            savedLocale = null;
          },
        ]);

        await runAuthStartup(
          initializer: initializer,
          runAppFn: (widget) => root.value = widget,
          buildApp: () async =>
              MaterialApp(home: Text('Main app loaded: $savedLocale')),
          buildErrorApp: (error, stackTrace, retryFailures, onRetry) async =>
              StartupErrorApp(
                error: error,
                stackTrace: stackTrace,
                retryFailures: retryFailures,
                onRetry: onRetry,
              ),
          onError: (e, _) => loggedErrors.add(e),
        );
        await tester.pumpAndSettle();

        expect(calls, ['first', 'second']);
        expect(loggedErrors, hasLength(1));
        expect(find.text(l10n.authStartupErrorTitle), findsOneWidget);
        expect(find.text(l10n.authStartupKeyringErrorMessage), findsOneWidget);
        expect(find.text(l10n.authStartupRetryFailed), findsNothing);

        await tester.tap(find.text(l10n.retry));
        await tester.pumpAndSettle();

        expect(calls, ['first', 'second', 'second']);
        expect(loggedErrors, hasLength(2));
        expect(find.text(l10n.authStartupRetryFailed), findsOneWidget);

        shouldFail = false;
        await tester.tap(find.text(l10n.retry));
        await tester.pumpAndSettle();

        expect(calls, ['first', 'second', 'second', 'second']);
        expect(find.text('Main app loaded: null'), findsOneWidget);
      },
    );
  });

  group('StartupErrorApp', () {
    testWidgets('ignores duplicate taps while retry is pending', (
      tester,
    ) async {
      final completer = Completer<void>();
      var retryCount = 0;

      await tester.pumpWidget(
        StartupErrorApp(
          error: StateError('transient error'),
          onRetry: () {
            retryCount++;
            return completer.future;
          },
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.retry));
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byKey(const ValueKey('loading')), findsOneWidget);

      await tester.tap(find.byType(ButtonComponent), warnIfMissed: false);
      await tester.pump();
      expect(retryCount, 1);

      completer.complete();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('copies formatted details with stack trace via icon button', (
      tester,
    ) async {
      String? copiedText;
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText =
              (call.arguments as Map<dynamic, dynamic>)['text'] as String?;
        }
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      });

      final error = PlatformException(
        code: 'Libsecret error',
        message: 'Failed to unlock the keyring',
      );
      final stackTrace = StackTrace.fromString('#0 init (main.dart:210:3)');

      await tester.pumpWidget(
        StartupErrorApp(
          error: error,
          stackTrace: stackTrace,
          appVersion: '4.4.28+1007',
          logFilePath: '/tmp/ente/logs/today.txt',
          onRetry: () async {},
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text(
          'PlatformException(Libsecret error: Failed to unlock the keyring)',
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip(l10n.copyErrorDetails));
      await tester.pump();

      expect(
        copiedText,
        'Ente Auth 4.4.28+1007\n'
        'PlatformException(Libsecret error: Failed to unlock the keyring)\n'
        'Log file: /tmp/ente/logs/today.txt\n\n'
        '#0 init (main.dart:210:3)',
      );
      final tickIcon = tester.widget<HugeIcon>(find.byType(HugeIcon).last);
      expect(tickIcon.icon, HugeIcons.strokeRoundedTick02);
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('shows open logs folder action only when provided', (
      tester,
    ) async {
      await tester.pumpWidget(
        StartupErrorApp(error: StateError('boom'), onRetry: () async {}),
      );
      await tester.pumpAndSettle();
      expect(find.text(l10n.openLogsFolder), findsNothing);

      var opened = false;
      await tester.pumpWidget(
        StartupErrorApp(
          error: StateError('boom'),
          onOpenLogsFolder: () async => opened = true,
          onRetry: () async {},
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text(l10n.openLogsFolder));
      await tester.pumpAndSettle();
      expect(opened, isTrue);
    });

    testWidgets(
      'keeps Retry visible for long errors on narrow popover windows',
      (tester) async {
        tester.view.physicalSize = const Size(760, 1200);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final longError = List.filled(
          40,
          'Detailed initialization failure line with context',
        ).join('\n');

        await tester.pumpWidget(
          StartupErrorApp(
            error: StateError(longError),
            retryFailures: 1,
            onOpenLogsFolder: () async {},
            onRetry: () async {},
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text(l10n.authStartupErrorMessage), findsOneWidget);
        expect(find.text(l10n.authStartupRetryFailed), findsOneWidget);
        expect(find.text(l10n.retry).hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
