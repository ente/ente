import "dart:async";
import "dart:ui" as ui;

import "package:dio/dio.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/locale.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/notification/update/change_log_page.dart";
import "package:photos/ui/notification/update/kit/change_log_art.dart";
import "package:photos/ui/notification/update/kit/change_log_kit.dart";
import "package:photos/ui/notification/update/release/change_log_release.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    ChangeLogArt.debugScale = 0.05;
    SharedPreferences.setMockInitialValues({});
    final dio = Dio();
    ServiceLocator.instance.init(
      await SharedPreferences.getInstance(),
      dio,
      dio,
      dio,
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1.0",
        buildNumber: "1",
      ),
    );
    for (final family in ["Inter", "Outfit"]) {
      final loader = FontLoader("packages/ente_components/$family");
      for (final weight in ["Regular", "Medium", "SemiBold", "Bold"]) {
        loader.addFont(
          rootBundle.load("packages/ente_components/fonts/$family-$weight.ttf"),
        );
      }
      await loader.load();
    }
  });

  Future<void> show(
    WidgetTester tester,
    Locale locale,
    ChangeLogRelease release, {
    double? textScale,
    bool disableAnimations = true,
    Size viewport = const Size(320, 568),
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = viewport;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: appSupportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: disableAnimations,
            textScaler: textScale == null ? null : TextScaler.linear(textScale),
          ),
          child: child!,
        ),
        home: ChangeLogPage(release: release, appTheme: lightThemeData),
      ),
    );
    await tester.pump();
  }

  Future<void> advance(WidgetTester tester) async {
    await tester.tapAt(
      tester.getRect(find.byType(PageView)).centerRight - const Offset(8, 0),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 550));
    await tester.pump();
  }

  Future<void> paint(WidgetTester tester, bool Function() isDone) async {
    for (var frame = 0; frame < 200 && !isDone(); frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  Future<void> swipe(WidgetTester tester) async {
    await tester.drag(find.byType(PageView), const Offset(-250, 0));
    await tester.pumpAndSettle();
  }

  for (final locale in appSupportedLocales) {
    for (final scale in [1.0, 2.0]) {
      testWidgets("shows the release at narrow width in $locale at ${scale}x", (
        tester,
      ) async {
        final release = changeLogReleaseFor(
          locale,
        ).forAudience(isAndroid: true)!;
        await show(tester, locale, release, textScale: scale);
        expect(find.text(release.summary), findsOneWidget);
        for (final story in release.stories) {
          await swipe(tester);
          expect(find.text(story.title).hitTestable(), findsOneWidget);
        }
        await swipe(tester);
        for (final note in release.notes) {
          expect(find.text(note.title), findsOneWidget);
        }
        expect(find.text(release.offer!.label), findsOneWidget);
      });
    }
  }

  for (final (viewport, scale) in const [
    (Size(320, 568), 1.0),
    (Size(844, 390), 1.0),
    (Size(320, 568), 2.0),
  ]) {
    testWidgets(
      "release text keeps its size and scrolls to actions at $viewport and ${scale}x",
      (tester) async {
        const locale = Locale("de");
        final release = changeLogReleaseFor(
          locale,
        ).forAudience(isAndroid: true)!;
        await show(
          tester,
          locale,
          release,
          textScale: scale,
          viewport: viewport,
        );
        await advance(tester);
        final description = find.text(release.stories.first.description);
        await tester.ensureVisible(description);
        final paragraph = tester.renderObject<RenderParagraph>(description);
        final fontSize = paragraph.text.style!.fontSize!;
        final scaled = paragraph.textScaler.scale(fontSize);
        expect(scaled, 14 * scale);
        expect(
          (paragraph.localToGlobal(Offset(0, scaled)) -
                  paragraph.localToGlobal(Offset.zero))
              .distance,
          closeTo(scaled, 0.01),
        );
        for (var i = 1; i < release.stories.length + 1; i++) {
          await advance(tester);
        }
        final offer = find.text(release.offer!.label);
        await tester.ensureVisible(offer);
        expect(offer.hitTestable(), findsOneWidget);
        final label = tester.element(offer).strings.continueLabel;
        await tester.ensureVisible(find.text(label));
        expect(find.text(label).hitTestable(), findsOneWidget);
      },
    );
  }

  testWidgets("resizing or changing text size keeps the current slide", (
    tester,
  ) async {
    const locale = Locale("en");
    final release = changeLogReleaseFor(locale).forAudience(isAndroid: false)!;
    await show(tester, locale, release, viewport: ChangeLogStage.size);
    await advance(tester);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    for (final (viewport, scale) in const [
      (Size(844, 390), 1.0),
      (ChangeLogStage.size, 1.0),
      (ChangeLogStage.size, 2.0),
      (ChangeLogStage.size, 1.0),
    ]) {
      tester.view.physicalSize = viewport;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      await tester.pumpAndSettle();
      final pages = tester.widget<PageView>(find.byType(PageView)).controller!;
      expect(pages.page, 1);
      expect(
        find.text(release.stories.first.title).hitTestable(),
        findsOneWidget,
      );
    }
  });

  testWidgets("story title clears the close button below a tall inset", (
    tester,
  ) async {
    const locale = Locale("en");
    final release = changeLogReleaseFor(locale).forAudience(isAndroid: false)!;
    tester.view.padding = const FakeViewPadding(top: 84);
    await show(tester, locale, release, viewport: ChangeLogStage.size);
    await advance(tester);
    final close = tester.getRect(find.bySemanticsLabel("Close"));
    final title = tester.getRect(find.text(release.stories.first.title));
    expect(close.bottom, lessThanOrEqualTo(title.top));
  });

  testWidgets("large text leaves room for each animated demo", (tester) async {
    const locale = Locale("en");
    final release = changeLogReleaseFor(locale).forAudience(isAndroid: false)!;
    await show(tester, locale, release, textScale: 2, disableAnimations: false);
    final pages = tester.widget<PageView>(find.byType(PageView)).controller!;
    for (var i = 0; i < release.stories.length; i++) {
      pages.jumpToPage(i + 1);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text(release.stories[i].title).hitTestable(), findsOneWidget);
    }
  });

  testWidgets("photos are painted over several frames and freed", (
    tester,
  ) async {
    var alive = 0;
    ui.Image.onCreate = (_) => alive++;
    ui.Image.onDispose = (_) => alive--;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
    final art = ChangeLogArt();
    bool isPainted(ChangeLogPhoto photo) => art.image(photo) != null;
    art.prepare(ChangeLogPhoto.values);
    var frames = 0;
    await paint(tester, () {
      if (ChangeLogPhoto.values.any(isPainted)) frames++;
      return ChangeLogPhoto.values.every(isPainted);
    });
    expect(ChangeLogPhoto.values.every(isPainted), isTrue);
    expect(frames, greaterThan(ChangeLogPhoto.values.length));
    art.dispose();
    expect(alive, 0);
  });

  testWidgets("closing while a photo is half painted frees it", (tester) async {
    var alive = 0;
    ui.Image.onCreate = (_) => alive++;
    ui.Image.onDispose = (_) => alive--;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
    final art = ChangeLogArt()..prepare([ChangeLogPhoto.goldenSea]);
    await paint(tester, () => alive > 1);
    expect(art.image(ChangeLogPhoto.goldenSea), isNull);
    art.dispose();
    expect(alive, 0);
  });

  testWidgets("photos wait while the app is in the background", (tester) async {
    final art = ChangeLogArt();
    addTearDown(art.dispose);
    art.prepare([ChangeLogPhoto.openSea]);
    bool isPainted() => art.image(ChangeLogPhoto.openSea) != null;
    for (final state in [
      AppLifecycleState.resumed,
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await paint(tester, isPainted);
    expect(isPainted(), isFalse);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await paint(tester, isPainted);
    expect(isPainted(), isTrue);
  });

  testWidgets("a slow first frame does not skip the opening fade", (
    tester,
  ) async {
    const release = ChangeLogRelease(summary: "", stories: [], notes: []);
    await show(tester, const Locale("en"), release, disableAnimations: false);
    final navigator = Navigator.of(tester.element(find.byType(ChangeLogPage)));
    final route =
        ChangeLogPage.route(release: release, appTheme: lightThemeData)
            as PageRoute<void>;
    unawaited(navigator.push(route));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(route.animation!.value, lessThan(0.1));
    for (var frame = 0; frame < 30; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(route.animation!.isCompleted, isTrue);
  });

  testWidgets(
    "closing an overlapping story preserves the visible demo images",
    (tester) async {
      const release = ChangeLogRelease(
        summary: "Release",
        notes: [],
        stories: [
          ChangeLogStory(
            title: "Map",
            description: "Places",
            tone: ChangeLogTone.pink,
            visual: ChangeLogSample(ChangeLogPhoto.openSea),
          ),
        ],
      );
      await show(tester, const Locale("en"), release);
      await advance(tester);
      final sample = find.descendant(
        of: find.byType(ChangeLogSample),
        matching: find.byType(RawImage),
      );
      await paint(tester, () => sample.evaluate().isNotEmpty);
      final navigator = Navigator.of(tester.element(sample));
      unawaited(
        navigator.push(
          ChangeLogPage.route(release: release, appTheme: lightThemeData),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      await advance(tester);
      navigator.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      tester.widget<RawImage>(sample).image!.clone().dispose();
    },
  );

  testWidgets(
    "a story action can be retried after its pending navigation finishes",
    (tester) async {
      var opens = 0;
      final pending = Completer<void>();
      final release = ChangeLogRelease(
        summary: "Release",
        notes: const [],
        stories: [
          ChangeLogStory(
            title: "Map",
            description: "Places",
            tone: ChangeLogTone.pink,
            visual: const SizedBox(),
            onTakeALook: (_) async {
              opens++;
              await pending.future;
            },
          ),
        ],
      );
      await show(
        tester,
        const Locale("en"),
        release,
        viewport: const Size(360, 780),
      );
      await advance(tester);
      for (final label in ["Close", "Take a look", "Continue"]) {
        final bounds = tester.getRect(find.bySemanticsLabel(label));
        expect(
          bounds.shortestSide,
          greaterThanOrEqualTo(kMinInteractiveDimension - 0.01),
        );
      }
      final action = find.text("Take a look");
      await tester.tap(action);
      await tester.tap(action);
      expect(opens, 1);
      await tester.pump();
      await tester.tapAt(
        tester.getRect(find.byType(PageView)).centerLeft + const Offset(8, 0),
      );
      await tester.drag(find.byType(PageView), const Offset(250, 0));
      await tester.pumpAndSettle();
      expect(
        tester.widget<PageView>(find.byType(PageView)).controller!.page,
        1,
      );
      pending.complete();
      await tester.pump();
      await tester.tap(action);
      expect(opens, 2);
    },
  );
}
