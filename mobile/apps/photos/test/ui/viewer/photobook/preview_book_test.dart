import "package:ente_strings/ente_strings.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/preview_book.dart";

void main() {
  testWidgets("keeps a one-photo book on its cover until tapped", (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Scaffold(
          body: PreviewBook(
            pageSize: 100,
            pages: [Text("Cover photo"), null, null, null, null, SizedBox()],
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(find.text("Cover photo"), findsOneWidget);

    await tester.tap(find.byType(PreviewBook));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text("Cover photo"), findsNothing);
  });

  for (final loadMs in [0, 60, 240, 700]) {
    testWidgets("times automatic flips with the preview ready at ${loadMs}ms", (
      tester,
    ) async {
      final ready = ValueNotifier(loadMs == 0);
      addTearDown(ready.dispose);
      await tester.pumpWidget(
        const MaterialApp(
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Scaffold(),
        ),
      );
      final book = find.byType(PreviewBook);
      final turn = find
          .descendant(of: book, matching: find.byType(AnimatedBuilder))
          .first;

      const page = SizedBox();
      showModalBottomSheet<void>(
        context: tester.element(find.byType(Scaffold)),
        sheetAnimationStyle: const AnimationStyle(
          duration: Duration(milliseconds: 610),
        ),
        builder: (_) => ValueListenableBuilder<bool>(
          valueListenable: ready,
          builder: (_, loaded, _) => loaded
              ? const PreviewBook(
                  pageSize: 100,
                  pages: [page, null, page, page, page, page],
                )
              : const SizedBox(height: 200),
        ),
      );
      await tester.pump();
      if (loadMs > 0) {
        await tester.pump(Duration(milliseconds: loadMs));
        ready.value = true;
        await tester.pump();
      }
      final position =
          tester.widget<AnimatedBuilder>(turn).animation as AnimationController;
      final sheet = ModalRoute.of(tester.element(book))!.animation!;
      if (loadMs < 610) {
        await tester.pump(Duration(milliseconds: 609 - loadMs));
        expect(sheet.status, AnimationStatus.forward);
        expect(position.isAnimating, isFalse);
        expect(position.value, 0);
        await tester.pump(const Duration(milliseconds: 2));
      }
      expect(sheet.status, AnimationStatus.completed);
      expect(position.isAnimating, isTrue);
      await tester.pump(const Duration(milliseconds: 16));
      expect(position.value, inExclusiveRange(0, 1));
      await tester.pump(const Duration(milliseconds: 980));
      await tester.pump(const Duration(milliseconds: 990));
      expect(position.value, 1);
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump(const Duration(milliseconds: 50));
      expect(position.value, inExclusiveRange(1, 2));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
