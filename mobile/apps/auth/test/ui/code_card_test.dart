import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/ente_theme_data.dart';
import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/models/code_display.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/store/code_display_store.dart';
import 'package:ente_auth/ui/code_error_widget.dart';
import 'package:ente_auth/ui/code_timer_progress.dart';
import 'package:ente_auth/ui/code_widget.dart';
import 'package:ente_auth/ui/code_widget_layout_utils.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
const _secureStorageChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    ComponentTheme.configure(app: ComponentApp.auth);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final root = await Directory.systemTemp.createTemp('auth_code_card_');
    addTearDown(() async {
      messenger.setMockMethodCallHandler(_pathProviderChannel, null);
      messenger.setMockMethodCallHandler(_secureStorageChannel, null);
      await root.delete(recursive: true);
    });
    messenger.setMockMethodCallHandler(
      _pathProviderChannel,
      (_) async => root.path,
    );
    messenger.setMockMethodCallHandler(_secureStorageChannel, (_) async {
      return null;
    });
    SharedPreferences.setMockInitialValues({});
    await Configuration.instance.init([]);
    await PreferenceService.instance.init();
  });

  test('avatar size follows platform, density, icon preference and width', () {
    for (final (desktop, compact, large, width, size) in [
      (false, false, false, 360.0, 32),
      (false, false, true, 360.0, 48),
      (true, false, false, 360.0, 48),
      (true, false, true, 360.0, 56),
      (false, true, false, 360.0, 28),
      (true, false, true, 200.0, 32),
    ]) {
      final metrics = resolveCodeCardMetrics(
        availableWidth: width,
        isDesktop: desktop,
        isCompactMode: compact,
        showLargeIcons: large,
      );
      expect(metrics.avatarSize, size);
    }
  });

  group('CodeWidget states', () {
    testWidgets('shows pin badge unless sortKey is manual', (tester) async {
      final pinnedCode = _makeCode(pinned: true);

      await tester.pumpWidget(
        _wrap(CodeWidget(pinnedCode, isCompactMode: false)),
      );
      expect(find.byKey(const ValueKey('code_card_pin_badge')), findsOneWidget);

      await tester.pumpWidget(
        _wrap(
          CodeWidget(
            pinnedCode,
            isCompactMode: false,
            sortKey: CodeSortKey.manual,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 220));
      expect(find.byKey(const ValueKey('code_card_pin_badge')), findsNothing);
    });

    testWidgets(
      'selection mode shows green check badge and hides timer progress',
      (tester) async {
        final code = _makeCode(pinned: true);
        addTearDown(CodeDisplayStore.instance.clearSelection);

        await tester.pumpWidget(_wrap(CodeWidget(code, isCompactMode: false)));
        expect(find.byType(CodeTimerProgress), findsOneWidget);
        expect(
          find.byKey(const ValueKey('code_card_selected_badge')),
          findsNothing,
        );

        CodeDisplayStore.instance.toggleSelection(code.selectionKey);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        expect(
          find.byKey(const ValueKey('code_card_selected_badge')),
          findsOneWidget,
        );
        expect(find.byType(CodeTimerProgress), findsNothing);
      },
    );

    testWidgets('shows note indicator only when note exists and opens sheet', (
      tester,
    ) async {
      final withoutNote = _makeCode(note: '   ');
      await tester.pumpWidget(
        _wrap(CodeWidget(withoutNote, isCompactMode: false)),
      );
      expect(find.byKey(const ValueKey('code_card_note_button')), findsNothing);

      final withNote = _makeCode(note: 'Backup recovery code note');
      await tester.pumpWidget(
        _wrap(CodeWidget(withNote, isCompactMode: false)),
      );
      await tester.pump(const Duration(milliseconds: 220));
      final noteButton = find.byKey(const ValueKey('code_card_note_button'));
      expect(noteButton, findsOneWidget);

      await tester.tap(noteButton);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.byWidgetPredicate(
          (w) => w is SelectableText && w.data == 'Backup recovery code note',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'masks codes when hide codes is enabled and reveals on double tap',
      (tester) async {
        await PreferenceService.instance.setHideCodes(true);
        addTearDown(() async {
          await PreferenceService.instance.setHideCodes(false);
        });

        final code = _makeCode();
        await tester.pumpWidget(_wrap(CodeWidget(code, isCompactMode: false)));

        expect(find.text('••• •••'), findsNWidgets(2));

        await tester.tap(find.byType(CodeWidget));
        await tester.pump(const Duration(milliseconds: 50));
        await tester.tap(find.byType(CodeWidget));
        await tester.pump();

        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text('••• •••'), findsNothing);
        expect(
          find.byWidgetPredicate(
            (w) => w is Text && RegExp(r'^\d{3} \d{3}$').hasMatch(w.data ?? ''),
          ),
          findsNWidgets(2),
        );
      },
    );

    testWidgets(
      'renders CodeWidget and CodeErrorWidget in dark theme cleanly',
      (tester) async {
        final code = _makeCode(pinned: true);
        final errors = [
          Code.withError(const FormatException('bad 1'), 'otpauth://bad1'),
          Code.withError(const FormatException('bad 2'), 'otpauth://bad2'),
        ];

        await tester.pumpWidget(
          _wrap(
            Column(
              children: [
                CodeErrorWidget(errors: errors),
                CodeWidget(code, isCompactMode: false),
              ],
            ),
            theme: darkThemeData,
          ),
        );

        expect(find.byType(CodeErrorWidget), findsOneWidget);
        expect(find.byType(CodeWidget), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('CodeErrorWidget', () {
    testWidgets('renders cleanly at 200px width and 2x text scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1600);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.reset);

      final errors = [
        Code.withError(const FormatException('bad 1'), 'otpauth://bad1'),
        Code.withError(const FormatException('bad 2'), 'otpauth://bad2'),
      ];

      await tester.pumpWidget(
        _wrap(
          Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: 200, child: CodeErrorWidget(errors: errors)),
          ),
          textScale: 2.0,
        ),
      );

      final l10n = StringsLocalizations.of(
        tester.element(find.byType(CodeErrorWidget)),
      );
      expect(find.text(l10n.error), findsOneWidget);
      expect(
        find.text(l10n.somethingWentWrongParsingCode(x: 2)),
        findsOneWidget,
      );
      expect(find.text(l10n.viewRawCodes), findsOneWidget);
      expect(find.text(l10n.contactSupport), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

Code _makeCode({bool pinned = false, String note = ''}) {
  return Code.fromAccountAndSecret(
    Type.totp,
    'dev1@example.org',
    'GitHub',
    'JBSWY3DPEHPK3PXP',
    CodeDisplay(pinned: pinned, note: note),
    6,
  );
}

Widget _wrap(Widget child, {ThemeData? theme, double textScale = 1.0}) {
  return MaterialApp(
    theme: theme ?? lightThemeData,
    localizationsDelegates: StringsLocalizations.localizationsDelegates,
    supportedLocales: StringsLocalizations.supportedLocales,
    builder: (context, widget) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: TextScaler.linear(textScale)),
      child: widget!,
    ),
    home: Scaffold(body: child),
  );
}
