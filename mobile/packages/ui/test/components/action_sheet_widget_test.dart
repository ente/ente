import 'package:ente_strings/ente_strings.dart';
import 'package:ente_ui/components/action_sheet_widget.dart';
import 'package:ente_ui/theme/material_compatibility.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets(
    'action sheets keep the app theme and locale on the root navigator',
    (tester) async {
      const iconColor = Color(0xff123456);
      final theme = ThemeData.dark().copyWith(
        iconTheme: const IconThemeData(color: iconColor),
      );
      Widget app(String language, ThemeData theme, Widget home) => MaterialApp(
        builder: buildWithLegacyMaterial,
        theme: theme,
        locale: Locale(language),
        supportedLocales: StringsLocalizations.supportedLocales,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: home,
      );

      await tester.pumpWidget(
        app(
          'en',
          ThemeData.light(),
          app('fr', theme, const Scaffold(body: Text('Open'))),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.text('Open'));
      expect(IconTheme.of(context).color, iconColor);
      final sheet = showActionSheet(
        context: context,
        buttons: const [],
        bodyWidget: Slider(value: 0.5, onChanged: (_) {}),
      );
      await tester.pumpAndSettle();

      final slider = tester.element(find.byType(Slider));
      expect(Theme.of(slider).brightness, Brightness.dark);
      expect(IconTheme.of(slider).color, iconColor);
      expect(MaterialLocalizations.of(slider).cancelButtonLabel, 'Annuler');
      Navigator.pop(slider);
      await tester.pumpAndSettle();
      await sheet;
    },
  );
}
