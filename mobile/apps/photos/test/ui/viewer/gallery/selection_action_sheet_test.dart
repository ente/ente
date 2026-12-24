import "package:ente_strings/ente_strings.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/ui/components/bottom_action_bar/action_bar_widget.dart";
import "package:photos/ui/components/bottom_action_bar/selection_action_sheet.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/utils/share_util.dart";

void main() {
  testWidgets("scrolls a collapsed row and expands it into a grid", (
    tester,
  ) async {
    final gallery = ScrollController();
    final swipeActive = ValueNotifier(false);
    addTearDown(gallery.dispose);
    addTearDown(swipeActive.dispose);
    var tapped = "";
    await _pumpSheet(
      tester,
      gallery,
      galleryVisible: false,
      swipeActive: swipeActive,
      onTap: (label) => tapped = label,
    );
    await _pumpSheet(
      tester,
      gallery,
      swipeActive: swipeActive,
      onTap: (label) => tapped = label,
    );
    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    final controller = sheet.controller!;
    final rail = find.byWidgetPredicate(
      (widget) =>
          widget is ListView && widget.scrollDirection == Axis.horizontal,
    );
    expect(controller.size, sheet.minChildSize);
    expect(
      tester.getTopLeft(find.text("Add to album")).dy,
      tester.getTopLeft(find.text("Share")).dy,
    );
    final previewRect = tester.getRect(find.text("Add to album"));
    final railRect = tester.getRect(rail);
    expect(previewRect.left, lessThan(railRect.right));
    expect(previewRect.right, greaterThan(railRect.right));
    await tester.tapAt(const Offset(180, 660));
    expect(tapped, isEmpty);
    await tester.tap(find.text("Share"));
    expect(tapped, "Share");
    final guestView = find.descendant(
      of: rail,
      matching: find.text("Guest view"),
    );
    await tester.drag(rail, const Offset(-2000, 0));
    await tester.pumpAndSettle();
    await tester.tap(guestView);
    expect(tapped, "Guest view");
    controller.jumpTo(
      sheet.minChildSize + (sheet.maxChildSize - sheet.minChildSize) * 0.05,
    );
    await tester.pump();
    expect(tester.getRect(guestView).overlaps(tester.getRect(rail)), isTrue);
    expect(
      _paintOpacity(tester, guestView),
      allOf(greaterThan(0), lessThan(1)),
    );
    controller.jumpTo(sheet.minChildSize);
    await tester.pumpAndSettle();
    await tester.drag(rail, const Offset(2000, 0));
    await tester.pumpAndSettle();
    await tester.drag(rail, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(controller.size, sheet.minChildSize);
    await tester.tap(find.text("Download"));
    expect(tapped, "Download");
    final download = tester.getCenter(find.text("Download"));
    controller.jumpTo(
      sheet.minChildSize + (sheet.maxChildSize - sheet.minChildSize) * 0.03,
    );
    await tester.pump();
    tapped = "";
    await tester.tapAt(download);
    expect(tapped, isEmpty);
    final gesture = await tester.startGesture(
      tester.getCenter(find.bySemanticsLabel("More")),
    );
    await gesture.moveBy(const Offset(0, -20));
    await gesture.moveBy(const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(find.text("Delete"), findsNWidgets(2));
    expect(_paintOpacity(tester, find.text("Delete").first), 1);
    expect(_paintOpacity(tester, find.text("Delete").last), 0);
    final deleteRect = tester.getRect(find.text("Delete").first);
    expect(deleteRect.overlaps(tester.getRect(rail)), isTrue);
    expect(
      tester
          .getRect(find.text("Add to album").last)
          .overlaps(tester.getRect(find.byType(CustomScrollView))),
      isTrue,
    );
    expect(
      _paintOpacity(tester, find.text("Add to album").last),
      greaterThan(0),
    );
    await gesture.moveBy(const Offset(0, -320));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(controller.size, sheet.maxChildSize);
    expect(
      tester.getTopLeft(find.text("Add to album")).dy,
      greaterThan(tester.getTopLeft(find.text("Share")).dy),
    );
    gallery.jumpTo(30);
    await tester.pumpAndSettle();
    expect(controller.size, sheet.maxChildSize);
    await tester.tap(find.text("Guest view"));
    expect(tapped, "Guest view");
    await tester.dragFrom(const Offset(180, 30), const Offset(0, -100));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    expect(gallery.offset, greaterThan(30));
    expect(controller.size, sheet.minChildSize);
    await tester.pumpAndSettle();
    expect(rail, findsOneWidget);
    await tester.tap(find.bySemanticsLabel("More"));
    await tester.pumpAndSettle();
    expect(controller.size, sheet.maxChildSize);
    swipeActive.value = true;
    gallery.jumpTo(gallery.offset + 50);
    await tester.pumpAndSettle();
    expect(controller.size, sheet.minChildSize);
    swipeActive.value = false;
    await tester.tap(find.bySemanticsLabel("More"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 360));
    expect(controller.size, sheet.maxChildSize);
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(180, 100), const Offset(0, -60));
    await tester.pumpAndSettle();
    expect(controller.size, sheet.minChildSize);
    await tester.tap(find.bySemanticsLabel("More"));
    await tester.pumpAndSettle();
    expect(controller.size, sheet.maxChildSize);
    final galleryOffset = gallery.offset;
    await tester.drag(find.byType(CustomScrollView), const Offset(0, 330));
    await tester.pumpAndSettle();
    expect(gallery.offset, galleryOffset);
    expect(controller.size, sheet.minChildSize);
    expect(tester.takeException(), isNull);
  });

  testWidgets("pages the collapsed row and snaps the sheet quickly", (
    tester,
  ) async {
    final gallery = ScrollController();
    addTearDown(gallery.dispose);
    await _pumpSheet(
      tester,
      gallery,
      size: const Size(360, 667),
      onTap: (_) {},
    );
    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    final controller = sheet.controller!;
    final rail = find.byWidgetPredicate(
      (widget) =>
          widget is ListView && widget.scrollDirection == Axis.horizontal,
    );
    final railRect = tester.getRect(rail);
    Finder label(String text) =>
        find.descendant(of: rail, matching: find.text(text));
    Rect tile(String text) => tester.getRect(
      find.ancestor(of: label(text), matching: find.byType(InkWell)),
    );
    void expectPage(String first, String peek) {
      expect(tile(first).left, closeTo(railRect.left + 12, 0.01));
      expect(
        railRect.right - tile(peek).left,
        greaterThan(tile(peek).width / 3),
      );
      expect(tile(peek).right, greaterThan(railRect.right));
    }

    expectPage("Share", "Add to album");
    await tester.fling(rail, const Offset(-250, 0), 6000);
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      expect(tile("Add to album").left, greaterThan(railRect.left + 11.9));
    }
    await tester.pumpAndSettle();
    expectPage("Add to album", "Add person");
    await tester.fling(rail, const Offset(-60, 0), 1000);
    await tester.pumpAndSettle();
    expect(tile("Guest view").right, closeTo(railRect.right - 12, 0.01));
    await tester.fling(rail, const Offset(60, 0), 1000);
    await tester.pumpAndSettle();
    expectPage("Add to album", "Add person");

    await Scrollable.ensureVisible(
      tester.element(
        find.descendant(
          of: rail,
          matching: find.text("Edit time", skipOffstage: false),
          skipOffstage: false,
        ),
      ),
      alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
    );
    await tester.pumpAndSettle();
    expect(
      tester.getRect(label("Edit time")).right,
      closeTo(railRect.right, 0.01),
    );
    controller.jumpTo(
      sheet.minChildSize + (sheet.maxChildSize - sheet.minChildSize) * 0.2,
    );
    await tester.pump();
    controller.jumpTo(sheet.minChildSize);
    await tester.pumpAndSettle();
    expectPage("Share", "Add to album");

    final gridTile = find
        .descendant(
          of: find.byKey(const ValueKey("grid")),
          matching: find.byType(InkWell),
        )
        .first;
    final halfway = (sheet.minChildSize + sheet.maxChildSize) / 2;
    controller.jumpTo(halfway);
    await tester.pump();
    final gridElement = tester.element(gridTile);
    for (final size in [sheet.maxChildSize, halfway]) {
      controller.jumpTo(size);
      await tester.pump();
      expect(tester.element(gridTile), same(gridElement));
    }

    for (final (dy, size) in [
      (-80.0, sheet.maxChildSize),
      (80.0, sheet.minChildSize),
    ]) {
      await tester.fling(find.bySemanticsLabel("More"), Offset(0, dy), 3000);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(controller.size, size);
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant.mobile());

  testWidgets("contains tablets, split view, and large text while resizing", (
    tester,
  ) async {
    final gallery = ScrollController();
    addTearDown(gallery.dispose);
    final shareKey = GlobalKey();
    DraggableScrollableController? controller;
    var tapped = "";
    for (final (size, padding, width) in [
      (const Size(740, 280), EdgeInsets.zero, 640.0),
      (
        const Size(1024, 1366),
        const EdgeInsets.only(top: 24, bottom: 20),
        640.0,
      ),
      (const Size(1366, 1024), const EdgeInsets.all(24), 640.0),
      (const Size(390, 844), EdgeInsets.zero, 390.0),
      (
        const Size(320, 1024),
        const EdgeInsets.only(top: 24, bottom: 20),
        320.0,
      ),
    ]) {
      await _pumpSheet(
        tester,
        gallery,
        size: size,
        padding: padding,
        textScale: 2,
        dark: true,
        shareKey: shareKey,
        onTap: (label) => tapped = label,
      );
      final sheet = tester.widget<DraggableScrollableSheet>(
        find.byType(DraggableScrollableSheet),
      );
      controller ??= sheet.controller;
      expect(sheet.controller, same(controller));
      if (sheet.controller!.isAttached) {
        sheet.controller!.jumpTo(sheet.minChildSize);
      }
      final scrollable = find
          .descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          )
          .first;
      tester.state<ScrollableState>(scrollable).position.jumpTo(0);
      await tester.pumpAndSettle();
      final rail = find.byWidgetPredicate(
        (widget) =>
            widget is ListView && widget.scrollDirection == Axis.horizontal,
      );
      if (sheet.maxChildSize > sheet.minChildSize) {
        await tester.drag(rail, const Offset(-2000, 0));
        await tester.pumpAndSettle();
        sheet.controller!.jumpTo(
          sheet.minChildSize + (sheet.maxChildSize - sheet.minChildSize) * 0.25,
        );
        await tester.pump();
        final action = find.descendant(of: rail, matching: find.text("Share"));
        final actionRect = tester.getRect(action);
        final railRect = tester.getRect(rail);
        final sheetRect = tester.getRect(find.byType(CustomScrollView));
        expect(_paintOpacity(tester, action), 1);
        expect(actionRect.overlaps(railRect.intersect(sheetRect)), isTrue);
      }
      sheet.controller!.jumpTo(sheet.maxChildSize);
      await tester.pumpAndSettle();
      final material = find.descendant(
        of: find.byType(SelectionActionSheet),
        matching: find.byType(Material),
      );
      final rect = tester.getRect(material);
      expect(rect.width, width);
      expect(rect.left, (size.width - width) / 2);
      expect(rect.bottom, size.height);
      expect(rect.top, greaterThanOrEqualTo(padding.top + kToolbarHeight));
      final origin = shareButtonRect(tester.element(material), shareKey);
      expect(origin.isEmpty, isFalse);
      expect(rect.contains(origin.center), isTrue);
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      await tester.tap(find.text("Guest view"));
      expect(tapped, "Guest view");
      expect(gallery.offset, 0);
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets("keeps row actions visible when the sheet cannot expand", (
    tester,
  ) async {
    final gallery = ScrollController();
    addTearDown(gallery.dispose);
    var tapped = "";
    await _pumpSheet(
      tester,
      gallery,
      size: const Size(740, 260),
      textScale: 2,
      onTap: (label) => tapped = label,
    );
    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    expect(sheet.maxChildSize, sheet.minChildSize);
    final rail = find.byWidgetPredicate(
      (widget) =>
          widget is ListView && widget.scrollDirection == Axis.horizontal,
    );
    await tester.fling(rail, const Offset(-300, 0), 1000);
    await tester.pumpAndSettle();
    final action = find.descendant(
      of: rail,
      matching: find.text("Add to album"),
    );
    expect(_paintOpacity(tester, action), 1);
    await tester.tap(action);
    expect(tapped, "Add to album");
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Guest view"));
    expect(tapped, "Guest view");
  });

  testWidgets("preserves hidden and disabled actions and reduced motion", (
    tester,
  ) async {
    final gallery = ScrollController();
    addTearDown(gallery.dispose);
    var tapped = "";
    await _pumpSheet(
      tester,
      gallery,
      reduceMotion: true,
      shareKey: GlobalKey(),
      onTap: (label) => tapped = label,
    );
    expect(find.text("Hidden action"), findsNothing);
    await tester.tap(find.text("Send link"));
    expect(tapped, isEmpty);
    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    final rail = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is ListView && widget.scrollDirection == Axis.horizontal,
      ),
      matching: find.byType(Scrollable),
    );
    await tester.fling(rail, const Offset(-60, 0), 1000);
    await tester.pumpAndSettle();
    sheet.controller!.jumpTo(
      sheet.minChildSize + (sheet.maxChildSize - sheet.minChildSize) * 0.2,
    );
    await tester.pump();
    sheet.controller!.jumpTo(sheet.minChildSize);
    await tester.pump();
    expect(tester.state<ScrollableState>(rail).position.pixels, 0);
    await tester.tap(find.bySemanticsLabel("More"));
    await tester.pump();
    expect(sheet.controller!.size, sheet.maxChildSize);
    final semantics = tester.ensureSemantics();
    expect(
      tester.getSemantics(find.text("Send link")),
      matchesSemantics(
        label: "Send link",
        isButton: true,
        hasEnabledState: true,
      ),
    );
    semantics.dispose();
    await _pumpSheet(
      tester,
      gallery,
      onTap: (label) => tapped = label,
      actions: [
        for (final label in ["Delete", "Reject suggestions"])
          SelectionSheetAction(
            labelText: label,
            iconWidget: const Icon(Icons.circle),
            onTap: () => tapped = label,
          ),
      ],
    );
    await tester.tap(find.text("Reject suggestions"));
    expect(tapped, "Reject suggestions");
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            controller: gallery,
            children: const [SizedBox(height: 2000)],
          ),
        ),
      ),
    );
    gallery.jumpTo(10);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}

double _paintOpacity(WidgetTester tester, Finder label) => tester
    .widgetList<Opacity>(
      find.ancestor(of: label, matching: find.byType(Opacity)),
    )
    .fold(1.0, (opacity, widget) => opacity * widget.opacity);

Future<void> _pumpSheet(
  WidgetTester tester,
  ScrollController gallery, {
  Size size = const Size(375, 667),
  EdgeInsets padding = EdgeInsets.zero,
  double textScale = 1,
  bool galleryVisible = true,
  ValueNotifier<bool>? swipeActive,
  bool reduceMotion = false,
  bool dark = false,
  List<SelectionSheetAction>? actions,
  GlobalKey? shareKey,
  required ValueChanged<String> onTap,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  const labels = [
    "Share",
    "Send link",
    "Favourite",
    "Delete",
    "Add to album",
    "Hide",
    "Archive",
    "Download",
    "Add person",
    "Edit time",
    "Edit location",
    "Guest view",
  ];
  await tester.pumpWidget(
    MaterialApp(
      theme: dark ? darkThemeData : lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          disableAnimations: reduceMotion,
          padding: padding,
          viewPadding: padding,
        ),
        child: child!,
      ),
      home: Scaffold(
        body: GalleryBoundariesProvider(
          child: Builder(
            builder: (context) {
              WidgetsBinding.instance.addPostFrameCallback(
                (_) =>
                    GalleryBoundariesProvider.of(context)!.setScrollController(
                      gallery,
                      swipeActiveNotifier: swipeActive,
                    ),
              );
              return Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  if (galleryVisible)
                    ListView(
                      controller: gallery,
                      children: [
                        Container(height: 2000, color: Colors.transparent),
                      ],
                    ),
                  SelectionActionSheet(
                    backgroundScrollController: gallery,
                    selectionControls: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          for (final (label, semanticLabel, icon) in [
                            ("All", "Select all", Icons.check_circle),
                            ("3", "Cancel", Icons.close),
                          ])
                            Flexible(
                              child: SelectionControlChip(
                                label: label,
                                semanticLabel: semanticLabel,
                                icon: Icon(icon),
                                onTap: () {},
                              ),
                            ),
                        ],
                      ),
                    ),
                    actions:
                        actions ??
                        [
                          for (final (index, label) in labels.indexed)
                            SelectionSheetAction(
                              key: index == 0 ? shareKey : null,
                              labelText: label,
                              iconWidget: const Icon(Icons.circle),
                              gridOrder: index < 8 ? index : null,
                              isCritical: label == "Delete",
                              onTap: label == "Send link"
                                  ? null
                                  : () => onTap(label),
                            ),
                          SelectionSheetAction(
                            labelText: "Hidden action",
                            iconWidget: const Icon(Icons.circle),
                            shouldShow: false,
                            onTap: () => onTap("Hidden action"),
                          ),
                        ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final boundaries = tester.state<GalleryBoundariesProviderState>(
    find.byType(GalleryBoundariesProvider),
  );
  final sheet = tester.widget<DraggableScrollableSheet>(
    find.byType(DraggableScrollableSheet),
  );
  expect(
    boundaries.selectionSheetMinHeightNotifier.value,
    closeTo(sheet.minChildSize * size.height, 0.01),
  );
}
