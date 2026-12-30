import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// Enable languages once at least 90% of this app's strings are translated.
const List<Locale> appSupportedLocales = <Locale>[
  Locale('ca'),
  Locale('cs'),
  Locale('de'),
  Locale('en'),
  Locale('es'),
  Locale('fr'),
  Locale('id'),
  Locale('it'),
  Locale('ja'),
  Locale('ko'),
  Locale('nl'),
  Locale('pl'),
  Locale('pt', 'BR'),
  Locale('pt', 'PT'),
  Locale('ro'),
  Locale('ru'),
  Locale('sv'),
  Locale('tr'),
  Locale('uk'),
  Locale('vi'),
  Locale('zh', 'CN'),
];

Locale? autoDetectedLocale;
Locale localResolutionCallBack(
  List<Locale>? onDeviceLocales,
  Iterable<Locale> supportedLocales,
) {
  final Set<String> languageSupport = {};
  for (Locale supportedLocale in appSupportedLocales) {
    languageSupport.add(supportedLocale.languageCode);
  }
  for (final deviceLocale in onDeviceLocales ?? const []) {
    final locale = _normalizedLocale(deviceLocale);
    if (appSupportedLocales.contains(locale)) {
      autoDetectedLocale = locale;
      return locale;
    }
    if (languageSupport.contains(locale.languageCode)) {
      autoDetectedLocale = locale;
      return locale;
    }
  }
  return autoDetectedLocale ?? const Locale('en');
}

Future<Locale?> getLocale({bool noFallback = false}) async {
  final String? savedValue = (await SharedPreferences.getInstance()).getString(
    'locale',
  );
  if (savedValue != null) {
    final parts = savedValue.split('_');
    final savedLocale = _normalizedLocale(
      parts.length == 1 ? Locale(parts[0]) : Locale(parts[0], parts[1]),
    );
    if (appSupportedLocales.contains(savedLocale)) {
      return savedLocale;
    }
  }
  if (autoDetectedLocale != null) {
    return autoDetectedLocale!;
  }
  if (noFallback) {
    return null;
  }
  return const Locale('en');
}

Future<void> setLocale(Locale locale) async {
  if (!appSupportedLocales.contains(locale)) {
    throw Exception('Locale $locale is not supported by the app');
  }
  final StringBuffer out = StringBuffer(locale.languageCode);
  if (locale.countryCode != null && locale.countryCode!.isNotEmpty) {
    out.write('_');
    out.write(locale.countryCode);
  }
  await (await SharedPreferences.getInstance()).setString(
    'locale',
    out.toString(),
  );
}

Locale _normalizedLocale(Locale locale) => switch (locale.languageCode) {
  'pt' when locale.countryCode == 'PT' => const Locale('pt', 'PT'),
  'pt' => const Locale('pt', 'BR'),
  'zh' => const Locale('zh', 'CN'),
  _ => locale,
};
