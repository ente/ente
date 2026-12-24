import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/ente_theme_data.dart';
import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/ui/code_widget.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
const _secureStorageChannel = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);
final _codeText = find.byWidgetPredicate(
  (widget) =>
      widget is Text && RegExp(r'^\d+( \d+)*$').hasMatch(widget.data ?? ''),
);

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    ComponentTheme.configure(app: ComponentApp.auth);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final root = await Directory.systemTemp.createTemp('auth_text_scale_');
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

  for (final isCompactMode in [false, true]) {
    testWidgets(
      'fits every digit at 2x text${isCompactMode ? ' in compact mode' : ''}',
      (tester) async {
        tester.view.physicalSize = const Size(960, 1600);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(_app(_code(), isCompactMode: isCompactMode));

        final codes = _codeText.evaluate().toList();
        expect(codes, hasLength(2));
        for (final code in codes) {
          final paragraph = code.renderObject! as RenderParagraph;
          expect(paragraph.didExceedMaxLines, isFalse);
        }

        final nextCode = tester.getRect(
          find.byElementPredicate((element) => element == codes.last),
        );
        final card = tester.getRect(find.byType(CodeWidget));
        expect(nextCode.width, lessThanOrEqualTo(card.width / 2));
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'fits 8-digit current and next codes at 200px width and 2x text${isCompactMode ? ' in compact mode' : ''}',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1600);
        tester.view.devicePixelRatio = 2;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _app(_code(), isCompactMode: isCompactMode, width: 200),
        );

        final codes = _codeText.evaluate().toList();
        expect(codes, hasLength(2));
        for (final code in codes) {
          final paragraph = code.renderObject! as RenderParagraph;
          expect(paragraph.didExceedMaxLines, isFalse);
        }

        final nextCode = tester.getRect(
          find.byElementPredicate((element) => element == codes.last),
        );
        final card = tester.getRect(find.byType(CodeWidget));
        expect(nextCode.width, lessThanOrEqualTo(card.width / 2));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('keeps the HOTP action at full size with large translated text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(640, 1600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(_hotpCode(), isCompactMode: false, locale: const Locale('de')),
    );

    final action = find.byKey(const ValueKey('code_card_hotp_next_button'));
    expect(action, findsOneWidget);
    final tooltip = tester.widget<Tooltip>(
      find.ancestor(of: action, matching: find.byType(Tooltip)),
    );
    expect(tooltip.message, 'Nächster Code');
    expect(tester.getRect(action).size, const Size.square(36));
    expect(tester.takeException(), isNull);
  });
}

Code _code() {
  return Code.fromAccountAndSecret(
    Type.totp,
    'person@example.com',
    'Ente',
    'JBSWY3DPEHPK3PXP',
    null,
    8,
  );
}

Code _hotpCode() {
  return Code.fromAccountAndSecret(
    Type.hotp,
    'person@example.com',
    'Ente',
    'JBSWY3DPEHPK3PXP',
    null,
    6,
  );
}

Widget _app(
  Code code, {
  required bool isCompactMode,
  Locale? locale,
  double? width,
}) {
  Widget child = CodeWidget(code, isCompactMode: isCompactMode);
  if (width != null) {
    child = Align(
      alignment: Alignment.topLeft,
      child: SizedBox(width: width, child: child),
    );
  }
  return MaterialApp(
    theme: lightThemeData,
    locale: locale,
    localizationsDelegates: StringsLocalizations.localizationsDelegates,
    supportedLocales: StringsLocalizations.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(
        context,
      ).copyWith(textScaler: const TextScaler.linear(2)),
      child: child!,
    ),
    home: Scaffold(body: child),
  );
}
