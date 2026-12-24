import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_strings/l10n/strings_localizations_en.dart";
import "package:flutter/foundation.dart";
import "package:flutter/semantics.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/sharing/share_options_sheet.dart";
import "package:photos/ui/viewer/file/file_share_button.dart";

const _sheetKey = ValueKey("file-share-sheet");
const _optionsSheetKey = ValueKey("share-options-sheet");
const _linkKey = ValueKey("file-share-link");
const _withoutMetadataKey = ValueKey("share-mode-without-metadata");
const _originalKey = ValueKey("share-mode-original");
const _saveDefaultKey = ValueKey("share-mode-save-default");
const _saveDefaultRowKey = ValueKey("share-mode-save-default-row");

class _LongStrings extends StringsLocalizationsEn {
  @override
  String get sendLink =>
      "Einen Link zu diesem Video mit anderen Personen teilen";
}

class _LongStringsDelegate extends LocalizationsDelegate<StringsLocalizations> {
  const _LongStringsDelegate();
  @override
  bool isSupported(Locale locale) => true;
  @override
  Future<StringsLocalizations> load(Locale locale) =>
      SynchronousFuture(_LongStrings());
  @override
  bool shouldReload(_LongStringsDelegate old) => false;
}

Future<void> _pumpShareButton(
  WidgetTester tester, {
  required void Function(ShareMode mode) onSendFile,
  required VoidCallback onSendLink,
  VoidCallback? onBackgroundTap,
  bool canSendLink = true,
  bool shareOptionsEnabled = false,
  ShareMode? Function()? getDefaultShareMode,
  Future<void> Function(ShareMode? mode)? onSaveDefaultShareMode,
  double textScale = 1,
  bool longLabels = false,
  TextDirection direction = TextDirection.ltr,
  Size size = const Size(390, 844),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      theme: ComponentTheme.darkTheme().copyWith(platform: TargetPlatform.iOS),
      localizationsDelegates: [
        if (longLabels) const _LongStringsDelegate(),
        ...StringsLocalizations.localizationsDelegates,
      ],
      supportedLocales: const [Locale("en")],
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: Directionality(textDirection: direction, child: child!),
      ),
      home: Scaffold(
        body: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onBackgroundTap,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: SafeArea(
              child: FileShareButton(
                canSendLink: canSendLink,
                shareOptionsEnabled: shareOptionsEnabled,
                getDefaultShareMode: getDefaultShareMode,
                onSaveDefaultShareMode: onSaveDefaultShareMode,
                onSendFile: onSendFile,
                onSendLink: onSendLink,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = FontLoader("packages/ente_components/Inter")
      ..addFont(
        rootBundle.load("packages/ente_components/fonts/Inter-Medium.ttf"),
      );
    await font.load();
  });

  testWidgets("shares the selected action only after the sheet is removed", (
    tester,
  ) async {
    var filesSent = 0;
    var linksSent = 0;
    await _pumpShareButton(
      tester,
      onSendFile: (mode) {
        expect(find.byKey(_sheetKey), findsNothing);
        expect(mode, ShareMode.original);
        filesSent++;
      },
      onSendLink: () {
        expect(find.byKey(_sheetKey), findsNothing);
        linksSent++;
      },
    );
    final button = find.byType(FileShareButton);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheetComponent), findsOneWidget);
    expect(find.text("Send a copy"), findsOneWidget);
    expect(find.text("Send the file to another app"), findsOneWidget);
    expect(find.text("Share a link to this item"), findsOneWidget);
    await tester.tap(find.text("Send a copy"));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(filesSent, 0);
    await tester.pumpAndSettle();
    expect(filesSent, 1);
    expect(linksSent, 0);

    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Send link"));
    await tester.pumpAndSettle();
    expect(filesSent, 1);
    expect(linksSent, 1);
  });

  testWidgets("closing cancels without sharing or activating the viewer", (
    tester,
  ) async {
    var actions = 0;
    var backgroundTaps = 0;
    await _pumpShareButton(
      tester,
      onSendFile: (_) => actions++,
      onSendLink: () => actions++,
      onBackgroundTap: () => backgroundTaps++,
    );
    for (final cancel in <Future<void> Function()>[
      () => tester.tap(find.byTooltip("Close")),
      () => tester.tapAt(const Offset(20, 20)),
    ]) {
      await tester.tap(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      await cancel();
      await tester.pumpAndSettle();
      expect(find.byKey(_sheetKey), findsNothing);
      expect(actions, 0);
      expect(backgroundTaps, 0);
    }
  });

  testWidgets("shares directly when a link is unavailable", (tester) async {
    var filesSent = 0;
    var linksSent = 0;
    await _pumpShareButton(
      tester,
      canSendLink: false,
      onSendFile: (_) => filesSent++,
      onSendLink: () => linksSent++,
    );
    await tester.tap(find.byType(FileShareButton));
    await tester.pumpAndSettle();
    expect(filesSent, 1);
    expect(linksSent, 0);
    expect(find.byKey(_sheetKey), findsNothing);
  });

  testWidgets(
    "choices remain reachable with large text in a narrow RTL sheet",
    (tester) async {
      var linksSent = 0;
      await _pumpShareButton(
        tester,
        longLabels: true,
        textScale: 3,
        direction: TextDirection.rtl,
        size: const Size(320, 568),
        onSendFile: (_) {},
        onSendLink: () => linksSent++,
      );
      await tester.tap(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(
        find.byKey(_linkKey),
        100,
        scrollable: find.descendant(
          of: find.byKey(_sheetKey),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(find.text(_LongStrings().sendLink));
      await tester.pumpAndSettle();
      expect(linksSent, 1);
    },
  );

  testWidgets(
    "shareOptions merges copy modes and Send link when default is unset",
    (tester) async {
      ShareMode? savedDefault;
      var saveCalls = 0;
      final sentModes = <ShareMode>[];
      var linksSent = 0;
      await _pumpShareButton(
        tester,
        shareOptionsEnabled: true,
        canSendLink: true,
        getDefaultShareMode: () => savedDefault,
        onSaveDefaultShareMode: (mode) async {
          saveCalls++;
          savedDefault = mode;
        },
        onSendFile: (mode) {
          expect(find.byKey(_optionsSheetKey), findsNothing);
          sentModes.add(mode);
        },
        onSendLink: () => linksSent++,
      );

      await tester.tap(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(find.byKey(_optionsSheetKey), findsOneWidget);
      expect(find.text("Share as (i)"), findsOneWidget);
      expect(find.text("Recommended"), findsNothing);
      expect(find.text("Default"), findsNothing);
      expect(find.text("Use this every time"), findsOneWidget);
      expect(
        tester.widget<CheckboxComponent>(find.byKey(_saveDefaultKey)).selected,
        isFalse,
      );
      expect(
        find.text("Long-press Share to change this later."),
        findsOneWidget,
      );
      expect(find.byKey(_linkKey), findsOneWidget);
      final subtitle = tester.widget<Text>(
        find.text("Removes location, dates and camera details."),
      );
      expect(subtitle.maxLines, isNull);
      expect(subtitle.overflow, isNull);

      await tester.tap(find.byKey(_withoutMetadataKey));
      await tester.pumpAndSettle();
      expect(saveCalls, 0);
      expect(savedDefault, isNull);
      expect(sentModes, [ShareMode.withoutMetadata]);
      expect(linksSent, 0);
    },
  );

  testWidgets("ticking Use this every time when unset saves chosen default", (
    tester,
  ) async {
    ShareMode? savedDefault;
    final sentModes = <ShareMode>[];
    await _pumpShareButton(
      tester,
      shareOptionsEnabled: true,
      canSendLink: false,
      getDefaultShareMode: () => savedDefault,
      onSaveDefaultShareMode: (mode) async => savedDefault = mode,
      onSendFile: sentModes.add,
      onSendLink: () {},
    );

    await tester.tap(find.byType(FileShareButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_saveDefaultKey));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(_originalKey));
    await tester.pumpAndSettle();

    expect(savedDefault, ShareMode.original);
    expect(sentModes, [ShareMode.original]);
  });

  testWidgets("dismissing share options sheet does nothing and saves nothing", (
    tester,
  ) async {
    ShareMode? savedDefault;
    final sentModes = <ShareMode>[];
    await _pumpShareButton(
      tester,
      shareOptionsEnabled: true,
      canSendLink: false,
      getDefaultShareMode: () => savedDefault,
      onSaveDefaultShareMode: (mode) async => savedDefault = mode,
      onSendFile: sentModes.add,
      onSendLink: () {},
    );

    await tester.tap(find.byType(FileShareButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip("Close"));
    await tester.pumpAndSettle();
    expect(find.byKey(_optionsSheetKey), findsNothing);
    expect(savedDefault, isNull);
    expect(sentModes, isEmpty);
  });

  testWidgets(
    "saved default shares directly on tap, and long press can update or clear it",
    (tester) async {
      ShareMode? savedDefault = ShareMode.withoutMetadata;
      final sentModes = <ShareMode>[];
      await _pumpShareButton(
        tester,
        shareOptionsEnabled: true,
        canSendLink: false,
        getDefaultShareMode: () => savedDefault,
        onSaveDefaultShareMode: (mode) async => savedDefault = mode,
        onSendFile: sentModes.add,
        onSendLink: () {},
      );

      await tester.tap(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(find.byKey(_optionsSheetKey), findsNothing);
      expect(sentModes, [ShareMode.withoutMetadata]);

      await tester.longPress(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(find.byKey(_optionsSheetKey), findsOneWidget);
      expect(find.text("Default"), findsOneWidget);
      expect(find.text("Recommended"), findsNothing);
      expect(
        tester.widget<CheckboxComponent>(find.byKey(_saveDefaultKey)).selected,
        isTrue,
      );

      // Dismissing after unchecking leaves the saved default untouched.
      await tester.tap(find.byKey(_saveDefaultKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip("Close"));
      await tester.pumpAndSettle();
      expect(savedDefault, ShareMode.withoutMetadata);
      expect(sentModes, [ShareMode.withoutMetadata]);

      // Long-pressing and picking Original while checked updates the default.
      await tester.longPress(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(
        tester.widget<CheckboxComponent>(find.byKey(_saveDefaultKey)).selected,
        isTrue,
      );
      await tester.tap(find.byKey(_originalKey));
      await tester.pumpAndSettle();
      expect(savedDefault, ShareMode.original);
      expect(sentModes, [ShareMode.withoutMetadata, ShareMode.original]);

      // Long-pressing, unchecking, and picking a mode clears the default.
      await tester.longPress(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_saveDefaultKey));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_withoutMetadataKey));
      await tester.pumpAndSettle();
      expect(savedDefault, isNull);
      expect(sentModes, [
        ShareMode.withoutMetadata,
        ShareMode.original,
        ShareMode.withoutMetadata,
      ]);

      // Subsequent single tap reopens the options sheet.
      await tester.tap(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(find.byKey(_optionsSheetKey), findsOneWidget);
    },
  );

  testWidgets(
    "saved default keeps Send a copy and Send link sheet on tap for linkable files",
    (tester) async {
      final sentModes = <ShareMode>[];
      var linksSent = 0;
      await _pumpShareButton(
        tester,
        shareOptionsEnabled: true,
        canSendLink: true,
        getDefaultShareMode: () => ShareMode.withoutMetadata,
        onSendFile: sentModes.add,
        onSendLink: () => linksSent++,
      );

      await tester.tap(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(find.byKey(_sheetKey), findsOneWidget);
      expect(find.text("Without metadata"), findsOneWidget);
      await tester.tap(find.text("Send a copy"));
      await tester.pumpAndSettle();
      expect(sentModes, [ShareMode.withoutMetadata]);

      await tester.tap(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(_linkKey));
      await tester.pumpAndSettle();
      expect(linksSent, 1);

      await tester.longPress(find.byType(FileShareButton));
      await tester.pumpAndSettle();
      expect(find.byKey(_optionsSheetKey), findsOneWidget);
    },
  );

  testWidgets("shareOptions drops tooltip and exposes Share options action", (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await _pumpShareButton(
        tester,
        shareOptionsEnabled: true,
        canSendLink: false,
        getDefaultShareMode: () => ShareMode.original,
        onSendFile: (_) {},
        onSendLink: () {},
      );

      expect(find.byTooltip("Share"), findsNothing);
      final node = tester.getSemantics(find.byType(FileShareButton));
      expect(node.label, "Share");
      final actionId = CustomSemanticsAction.getIdentifier(
        const CustomSemanticsAction(label: "Share options"),
      );
      expect(
        node.getSemanticsData().customSemanticsActionIds,
        contains(actionId),
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets("shareOptions sheet handles large text in narrow RTL layout", (
    tester,
  ) async {
    var linksSent = 0;
    await _pumpShareButton(
      tester,
      shareOptionsEnabled: true,
      canSendLink: true,
      getDefaultShareMode: () => null,
      longLabels: true,
      textScale: 3,
      direction: TextDirection.rtl,
      size: const Size(320, 568),
      onSendFile: (_) {},
      onSendLink: () => linksSent++,
    );

    await tester.tap(find.byType(FileShareButton));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(
      find.byKey(_linkKey),
      100,
      scrollable: find.descendant(
        of: find.byKey(_optionsSheetKey),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(find.byKey(_linkKey));
    await tester.pumpAndSettle();
    expect(linksSent, 1);
  });

  testWidgets("ShareOptionsSheet title reflects itemCount", (tester) async {
    for (final (count, expected) in <(int?, String)>[
      (null, "Share as (i)"),
      (1, "Share 1 item as (i)"),
      (6, "Share 6 items as (i)"),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: ComponentTheme.darkTheme(),
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: const [Locale("en")],
          home: Scaffold(
            body: ShareOptionsSheet(currentDefault: null, itemCount: count),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(expected), findsOneWidget);
    }
  });

  testWidgets("tapping empty space on checkbox row toggles default once", (
    tester,
  ) async {
    await _pumpShareButton(
      tester,
      shareOptionsEnabled: true,
      canSendLink: false,
      getDefaultShareMode: () => null,
      onSendFile: (_) {},
      onSendLink: () {},
    );

    await tester.tap(find.byType(FileShareButton));
    await tester.pumpAndSettle();

    final rowRect = tester.getRect(find.byKey(_saveDefaultRowKey));
    final subtitleRect = tester.getRect(
      find.text("Long-press Share to change this later."),
    );
    final emptyRight = Offset(rowRect.right - 8, rowRect.center.dy);
    expect(emptyRight.dx, greaterThan(subtitleRect.right));

    expect(
      tester.widget<CheckboxComponent>(find.byKey(_saveDefaultKey)).selected,
      isFalse,
    );
    await tester.tapAt(emptyRight);
    await tester.pumpAndSettle();
    expect(
      tester.widget<CheckboxComponent>(find.byKey(_saveDefaultKey)).selected,
      isTrue,
    );

    await tester.tapAt(emptyRight);
    await tester.pumpAndSettle();
    expect(
      tester.widget<CheckboxComponent>(find.byKey(_saveDefaultKey)).selected,
      isFalse,
    );
  });
}
