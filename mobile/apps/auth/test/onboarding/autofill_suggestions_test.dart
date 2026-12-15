import 'package:ente_auth/onboarding/view/common/autofill_suggestions.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/rust.dart';

void main() {
  group('AutoFill suggestions', () {
    setUpAll(initializeTestRust);

    testWidgets('edits website drafts and applies only on Done', (
      tester,
    ) async {
      var websites = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: ComponentTheme.lightTheme(app: ComponentApp.auth),
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => AutoFillSuggestions(
                websites: websites,
                onChanged: (value) => setState(() => websites = value),
              ),
            ),
          ),
        ),
      );
      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
      }

      await tap(find.text('Add website'));
      final input = find.byType(TextField);
      await tester.enterText(input, 'not a website');
      await tap(find.text('Done'));
      expect(find.text('Enter a valid website'), findsOneWidget);
      await tester.enterText(input, 'https://GitHub.com/session?next=/');
      await tap(find.byTooltip('Add'));
      expect(find.text('Enter a valid website'), findsNothing);
      await tester.enterText(input, 'github.com.');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(find.text('github.com'), findsOneWidget);
      expect(websites, isEmpty);
      await tester.enterText(input, 'login.example.org');
      await tap(find.text('Done'));
      expect(websites, ['github.com', 'login.example.org']);

      await tap(find.text('github.com +1'));
      await tap(find.byTooltip('Remove github.com'));
      await tap(find.byTooltip('Close'));
      expect(websites, ['github.com', 'login.example.org']);

      await tap(find.text('github.com +1'));
      await tap(find.byTooltip('Remove github.com'));
      await tap(find.byTooltip('Remove login.example.org'));
      await tap(find.text('Done'));
      expect(websites, isEmpty);
      expect(find.text('Add website'), findsOneWidget);
    });
  }, skip: rustTestSkipReason);
}
