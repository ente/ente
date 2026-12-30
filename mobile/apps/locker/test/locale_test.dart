import 'package:ente_strings/ente_strings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/core/locale.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => autoDetectedLocale = null);

  test('normalizes Portuguese variants', () {
    expect(_resolve(const Locale('pt')), const Locale('pt', 'BR'));
    expect(_resolve(const Locale('pt', 'BR')), const Locale('pt', 'BR'));
    expect(_resolve(const Locale('pt', 'PT')), const Locale('pt', 'PT'));
  });

  test('resolves Chinese device variants to the enabled translation', () {
    for (final locale in [
      const Locale('zh'),
      const Locale('zh', 'TW'),
      const Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'),
    ]) {
      expect(_resolve(locale), const Locale('zh', 'CN'));
    }
  });

  test('restores the generic Portuguese selector as pt-BR', () async {
    SharedPreferences.setMockInitialValues({'locale': 'pt'});

    expect(await getLocale(), const Locale('pt', 'BR'));
  });

  testWidgets('loads common strings for the Portuguese locale', (tester) async {
    const selectedLocale = Locale('pt');
    const resolvedPortuguese = Locale('pt', 'BR');
    late Locale resolvedLocale;
    late String value;

    await tester.pumpWidget(
      MaterialApp(
        locale: selectedLocale,
        supportedLocales: appSupportedLocales,
        localeListResolutionCallback: localResolutionCallBack,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: Builder(
          builder: (context) {
            resolvedLocale = Localizations.localeOf(context);
            value = context.strings.ok;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    expect(resolvedLocale, resolvedPortuguese);
    expect(value, lookupStringsLocalizations(resolvedPortuguese).ok);
  });
}

Locale _resolve(Locale locale) =>
    localResolutionCallBack([locale], appSupportedLocales);
