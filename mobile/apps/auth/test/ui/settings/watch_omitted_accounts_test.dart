import 'package:ente_auth/models/watch/state.dart';
import 'package:ente_auth/ui/settings/watch_omitted_accounts.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('expands the skipped accounts and identifies HOTP', (
    tester,
  ) async {
    Future<void> show(List<OmittedAccount> accounts) => tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: Scaffold(body: WatchOmittedAccounts(accounts: accounts)),
      ),
    );

    const counter = (label: 'Work (alice)', isHotp: true);
    await show([counter, (label: '', isHotp: false)]);
    await tester.pumpAndSettle();
    expect(find.text(counter.label), findsNothing);
    await tester.tap(find.text("2 accounts couldn't be added to your watch."));
    await tester.pumpAndSettle();
    expect(find.text(counter.label), findsOneWidget);
    expect(find.text('Unreadable account'), findsOneWidget);
    expect(find.textContaining('HOTP'), findsOneWidget);

    await show([(label: 'Personal', isHotp: false)]);
    expect(
      find.text("1 account couldn't be added to your watch."),
      findsOneWidget,
    );
    expect(find.text('Personal'), findsOneWidget);
    expect(find.textContaining('HOTP'), findsNothing);
  });
}
