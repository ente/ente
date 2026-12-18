import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/sharing/share_prepare_dialog.dart";

Future<void> _pumpDialog(
  WidgetTester tester, {
  required ValueNotifier<SharePrepareProgress> progressNotifier,
  required VoidCallback onCancel,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ComponentTheme.darkTheme().copyWith(platform: TargetPlatform.iOS),
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: const [Locale("en")],
      home: Scaffold(
        body: SharePrepareDialog(
          progressListenable: progressNotifier,
          onCancel: onCancel,
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets("renders all SharePreparePhase titles", (tester) async {
    final notifier = ValueNotifier(
      const SharePrepareProgress(
        phase: SharePreparePhase.preparing,
        done: 0,
        total: 1,
      ),
    );
    addTearDown(notifier.dispose);

    await _pumpDialog(tester, progressNotifier: notifier, onCancel: () {});
    expect(find.text("Preparing..."), findsOneWidget);

    notifier.value = const SharePrepareProgress(
      phase: SharePreparePhase.downloading,
      done: 0,
      total: 1,
    );
    await tester.pump();
    expect(find.text("Downloading original"), findsOneWidget);

    notifier.value = const SharePrepareProgress(
      phase: SharePreparePhase.downloadingFromICloud,
      done: 0,
      total: 1,
    );
    await tester.pump();
    expect(find.text("Downloading from iCloud"), findsOneWidget);

    notifier.value = const SharePrepareProgress(
      phase: SharePreparePhase.removingMetadata,
      done: 0,
      total: 1,
    );
    await tester.pump();
    expect(find.text("Removing metadata"), findsOneWidget);
  });

  testWidgets("single item toggles progress bar and percentage", (
    tester,
  ) async {
    final notifier = ValueNotifier(
      const SharePrepareProgress(
        phase: SharePreparePhase.downloadingFromICloud,
        done: 0,
        total: 1,
      ),
    );
    addTearDown(notifier.dispose);

    await _pumpDialog(tester, progressNotifier: notifier, onCancel: () {});
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.textContaining("%"), findsNothing);

    notifier.value = const SharePrepareProgress(
      phase: SharePreparePhase.downloadingFromICloud,
      done: 0,
      total: 1,
      progress: 0.42,
      itemPercent: 42,
    );
    await tester.pump();
    expect(find.text("42%"), findsOneWidget);
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.42, 0.001));
  });

  testWidgets("multi-item shows 1-indexed active item count and overall bar", (
    tester,
  ) async {
    final notifier = ValueNotifier(
      const SharePrepareProgress(
        phase: SharePreparePhase.downloading,
        done: 0,
        total: 3,
        progress: 0.15,
        itemPercent: 50,
      ),
    );
    addTearDown(notifier.dispose);

    await _pumpDialog(tester, progressNotifier: notifier, onCancel: () {});
    expect(find.text("1 of 3"), findsOneWidget);
    expect(find.textContaining("%"), findsNothing);
    var bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.15, 0.001));

    notifier.value = const SharePrepareProgress(
      phase: SharePreparePhase.downloading,
      done: 1,
      total: 3,
      progress: 0.55,
      itemPercent: 50,
    );
    await tester.pump();
    expect(find.text("2 of 3"), findsOneWidget);
    expect(find.textContaining("%"), findsNothing);
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(0.55, 0.001));

    notifier.value = const SharePrepareProgress(
      phase: SharePreparePhase.removingMetadata,
      done: 3,
      total: 3,
      progress: 1.0,
    );
    await tester.pump();
    expect(find.text("3 of 3"), findsOneWidget);
    bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, closeTo(1.0, 0.001));
  });

  testWidgets("tapping Cancel invokes onCancel", (tester) async {
    var cancelled = 0;
    final notifier = ValueNotifier(
      const SharePrepareProgress(
        phase: SharePreparePhase.preparing,
        done: 0,
        total: 1,
      ),
    );
    addTearDown(notifier.dispose);

    await _pumpDialog(
      tester,
      progressNotifier: notifier,
      onCancel: () => cancelled++,
    );
    await tester.tap(find.text("Cancel"));
    await tester.pump();
    expect(cancelled, 1);
  });
}
