import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ente_auth/ente_theme_data.dart';
import 'package:ente_auth/events/icons_changed_event.dart';
import 'package:ente_auth/models/code_display.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_auth/ui/components/icon_circle.dart';
import 'package:ente_auth/ui/components/remote_icon_image.dart';
import 'package:ente_auth/ui/components/website_icon.dart';
import 'package:ente_auth/ui/custom_icon_page.dart';
import 'package:ente_auth/ui/settings/general_settings_page.dart';
import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:ente_components/ente_components.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_logging/logging.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_svg/svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/rust.dart';

final Uint8List _validPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

Widget _testApp(Widget home) {
  return MaterialApp(
    theme: lightThemeData,
    localizationsDelegates: StringsLocalizations.localizationsDelegates,
    supportedLocales: StringsLocalizations.supportedLocales,
    home: home,
  );
}

Future<void> _waitForCondition(
  WidgetTester tester,
  bool Function() condition,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

void main() {
  late Directory tempDir;
  late HttpServer server;
  late List<String> requestedPaths;

  late bool failFlaky;

  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    await initializeTestRust();
    await IconUtils.instance.init();
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await PreferenceService.instance.init();
    SuperLogging.appVersion = '1.0.0+1';
    await SuperLogging.main(LogConfig());

    tempDir = await Directory.systemTemp.createTemp('auth_remote_ui_');
    requestedPaths = <String>[];
    failFlaky = true;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      requestedPaths.add(req.uri.path);
      if (req.uri.path == '/v1/zed.dev' ||
          req.uri.path == '/v1/github.com' ||
          req.uri.path == '/v1/nocatalog.dev' ||
          (req.uri.path == '/v1/flaky.example' && !failFlaky)) {
        req.response.statusCode = 200;
        req.response.headers.contentType = ContentType('image', 'png');
        req.response.add(_validPng);
      } else if (req.uri.path == '/v1/corrupt.example') {
        req.response.headers.contentType = ContentType('image', 'png');
        req.response.add(
          requestedPaths.where((path) => path == req.uri.path).length == 1
              ? _validPng.sublist(0, 24)
              : _validPng,
        );
      } else if (req.uri.path == '/v1/flaky.example') {
        req.response.statusCode = 503;
      } else {
        req.response.statusCode = 404;
      }
      await req.response.close();
    });

    RemoteIconService.instance.openForTesting(
      cacheDir: '${tempDir.path}/remote_icons',
      key: Uint8List.fromList(List<int>.generate(32, (i) => i + 1)),
      endpoint: 'http://127.0.0.1:${server.port}',
    );
  });

  tearDown(() async {
    RemoteIconService.instance.resetForTesting();
    await server.close(force: true);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'GeneralSettingsPage toggle updates PreferenceService and fires IconsChangedEvent',
    (tester) async {
      var events = 0;
      final sub = Bus.instance.on<IconsChangedEvent>().listen((_) {
        events++;
      });
      addTearDown(sub.cancel);

      await tester.pumpWidget(_testApp(const GeneralSettingsPage()));
      await tester.pumpAndSettle();

      final toggleTitle = find.text('Use website icons');
      expect(toggleTitle, findsOneWidget);
      expect(PreferenceService.instance.shouldFetchRemoteIcons(), isFalse);

      final switchFinder = find.descendant(
        of: find.widgetWithText(SettingsItem, 'Use website icons'),
        matching: find.byType(ToggleSwitchComponent),
      );
      await tester.tap(switchFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Use website icons?'), findsOneWidget);
      expect(
        find.textContaining(
          "Requests go through our server and aren't logged or linked to you.",
        ),
        findsOneWidget,
      );

      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(PreferenceService.instance.shouldFetchRemoteIcons(), isFalse);
      expect(events, 0);

      await tester.tap(switchFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 250));
      expect(find.text('Use website icons?'), findsOneWidget);

      await tester.tap(find.text('Enable'));
      await _waitForCondition(
        tester,
        () =>
            events == 1 &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();

      expect(PreferenceService.instance.shouldFetchRemoteIcons(), isTrue);

      await tester.tap(switchFinder);
      await _waitForCondition(
        tester,
        () =>
            events == 2 &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.text('Use website icons?'), findsNothing);
      expect(PreferenceService.instance.shouldFetchRemoteIcons(), isFalse);
    },
    skip: rustTestSkipReason != null,
  );

  testWidgets(
    'IconUtils.getIcon renders bundled SVG icons, fallback avatars, and remote domains',
    (tester) async {
      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => Column(
              children: [
                IconUtils.instance.getIcon(context, 'github.com'),
                IconUtils.instance.getIcon(context, 'UIDAI'),
                IconUtils.instance.getIcon(context, 'Tailscale'),
                IconUtils.instance.getIcon(context, 'example.org'),
                IconUtils.instance.getIcon(context, 'zed.dev'),
                IconUtils.instance.getIcon(
                  context,
                  'zed.dev',
                  iconSrc: IconSource.website.value,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(RemoteIconImage), findsNothing);
      expect(requestedPaths, isEmpty);
      expect(
        tester
            .widgetList<SvgPicture>(find.byType(SvgPicture))
            .map((widget) => widget.semanticsLabel)
            .toList(),
        ['github', 'aadhaar', 'tailscale'],
      );
      final initials = tester.widgetList<CircleAvatar>(
        find.byType(CircleAvatar),
      );
      expect(initials.map((avatar) => avatar.backgroundColor), [
        const Color(0xff08c225),
        const Color(0xff1071ff),
        const Color(0xff1071ff),
      ]);
      expect(find.text('E'), findsOneWidget);

      await PreferenceService.instance.setShouldFetchRemoteIcons(true);

      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => Column(
              children: [
                IconUtils.instance.getIcon(context, 'github.com'),
                IconUtils.instance.getIcon(context, 'example.org'),
                IconUtils.instance.getIcon(
                  context,
                  'github.com',
                  iconSrc: IconSource.website.value,
                ),
                IconUtils.instance.getIcon(
                  context,
                  'zed.dev',
                  iconSrc: IconSource.website.value,
                ),
              ],
            ),
          ),
        ),
      );

      await _waitForCondition(
        tester,
        () =>
            tester
                .widgetList<RawImage>(find.byType(RawImage))
                .where((image) => image.image != null)
                .length ==
            2,
      );

      expect(find.byType(RemoteIconImage), findsNWidgets(2));
      expect(find.byType(Image), findsNWidgets(2));
      expect(
        tester
            .widgetList<SvgPicture>(find.byType(SvgPicture))
            .map((widget) => widget.semanticsLabel)
            .toList(),
        ['github'],
      );
      expect(find.text('E'), findsOneWidget);
      expect(requestedPaths, contains('/v1/github.com'));
      expect(requestedPaths, contains('/v1/zed.dev'));
      expect(requestedPaths, isNot(contains('/v1/example.org')));

      final originalCatalog = IconUtils.instance.catalog;
      addTearDown(() => IconUtils.instance.setCatalogForTest(originalCatalog));
      IconUtils.instance.setCatalogForTest(null);
      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => IconUtils.instance.getIcon(
              context,
              'nocatalog.dev',
              iconSrc: IconSource.website.value,
            ),
          ),
        ),
      );
      await _waitForCondition(
        tester,
        () => find.byType(Image).evaluate().isNotEmpty,
      );
      expect(find.byType(RemoteIconImage), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(requestedPaths, contains('/v1/nocatalog.dev'));
    },
    skip: rustTestSkipReason != null,
  );

  testWidgets(
    'duplicate rows share a decoded icon and reopen without a blank frame',
    (tester) async {
      const row = RemoteIconImage(
        host: 'zed.dev',
        width: 40,
        fallback: SizedBox(),
      );
      final icons = _testApp(const Row(children: [row, row]));
      bool painted() {
        final images = tester.widgetList<RawImage>(find.byType(RawImage));
        final count = images.where((image) => image.image != null).length;
        expect(find.byType(IconCircle), findsNWidgets(count));
        return count == 2;
      }

      await tester.pumpWidget(icons);
      await _waitForCondition(tester, painted);
      expect(painted(), isTrue);
      final rows = tester.widgetList<WebsiteIcon>(find.byType(WebsiteIcon));
      expect(rows.first.bytes, same(rows.last.bytes));
      expect(
        tester.getSize(find.byType(RawImage).first),
        const Size.square(40),
      );

      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(icons);
      expect(painted(), isTrue);
      expect(requestedPaths, ['/v1/zed.dev']);
    },
    skip: rustTestSkipReason != null,
  );

  for (final (name, background) in [
    ('Notesnook', 0x000000ff),
    ('NJTransit', 0x1a2b57ff),
    ('Stoat', 0x272038ff),
  ]) {
    testWidgets('$name paints its white logo, dark background and outline', (
      tester,
    ) async {
      final key = ValueKey(name);
      await tester.pumpWidget(
        MaterialApp(
          theme: darkThemeData,
          home: Center(
            child: RepaintBoundary(
              key: key,
              child: Builder(
                builder: (context) =>
                    IconUtils.instance.getIcon(context, name, width: 40),
              ),
            ),
          ),
        ),
      );
      await _waitForCondition(
        tester,
        () => find.byType(IconCircle).evaluate().isNotEmpty,
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      final pixels = await tester.runAsync(() async {
        final image = await boundary.toImage();
        try {
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          return List.generate(
            data.lengthInBytes ~/ 4,
            (i) => data.getUint32(i * 4),
          );
        } finally {
          image.dispose();
        }
      });
      expect(pixels, containsAll([background, 0xffffffff]));
      final decorations = tester.widgetList<DecoratedBox>(
        find.descendant(
          of: find.byType(IconCircle),
          matching: find.byType(DecoratedBox),
        ),
      );
      expect(
        decorations.where(
          (box) => (box.decoration as BoxDecoration).border != null,
        ),
        hasLength(1),
      );
    }, skip: rustTestSkipReason != null);
  }

  testWidgets('wide bundled artwork stays inside the logo area', (
    tester,
  ) async {
    await tester.pumpWidget(
      _testApp(
        Center(
          child: Builder(
            builder: (context) =>
                IconUtils.instance.getIcon(context, 'Hulu', width: 50),
          ),
        ),
      ),
    );
    final artwork = find.descendant(
      of: find.byType(SvgPicture),
      matching: find.byType(FittedBox),
    );
    await _waitForCondition(tester, () => artwork.evaluate().isNotEmpty);
    expect(tester.getSize(artwork).longestSide, 31);
  }, skip: rustTestSkipReason != null);

  testWidgets(
    'CustomIconPage shows domain hint and fetches website icon on explicit tap',
    (tester) async {
      await PreferenceService.instance.setShouldFetchRemoteIcons(true);
      SelectedIcon? popped;

      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                popped = await Navigator.of(context).push<SelectedIcon>(
                  MaterialPageRoute<SelectedIcon>(
                    builder: (_) => CustomIconPage(
                      catalog: icons_api.emptyIconCatalog(),
                      currentIcon: '',
                    ),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'not a domain');
      await tester.pump();
      expect(
        find.text(
          'Enter a website domain (e.g. example.com) to fetch its icon',
        ),
        findsOneWidget,
      );
      expect(requestedPaths, isEmpty);

      await tester.enterText(find.byType(TextField), 'zed.d');
      await tester.pump();
      expect(find.text('Fetch'), findsNothing);
      expect(requestedPaths, isEmpty);

      await tester.enterText(find.byType(TextField), 'zed.dev');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Tap to fetch website icon'), findsOneWidget);
      expect(find.text('Fetch'), findsOneWidget);
      expect(requestedPaths, isEmpty);

      await tester.tap(find.text('Fetch'));
      await tester.pump();
      await _waitForCondition(
        tester,
        () => find.text('Use website icon').evaluate().isNotEmpty,
      );

      expect(find.text('zed.dev'), findsAtLeastNWidgets(1));
      expect(find.text('Use website icon'), findsOneWidget);
      expect(requestedPaths, ['/v1/zed.dev']);

      await tester.tap(find.text('Use website icon'));
      await tester.pumpAndSettle();

      expect(popped?.title, 'zed.dev');
      expect(popped?.source, IconSource.website);
    },
    skip: rustTestSkipReason != null,
  );

  testWidgets(
    'CustomIconPage does not fetch when off, shows inline enable option, and fetches on submit',
    (tester) async {
      expect(PreferenceService.instance.shouldFetchRemoteIcons(), isFalse);
      var fired = false;
      final sub = Bus.instance.on<IconsChangedEvent>().listen((_) {
        fired = true;
      });
      addTearDown(sub.cancel);

      await tester.pumpWidget(
        _testApp(
          CustomIconPage(
            catalog: icons_api.emptyIconCatalog(),
            currentIcon: '',
          ),
        ),
      );
      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'zed.dev');
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Use website icon'), findsNothing);
      expect(requestedPaths, isEmpty);
      expect(find.text('Use website icons'), findsOneWidget);
      expect(
        find.text("Fetched privately through Ente's server."),
        findsOneWidget,
      );
      expect(find.byType(ToggleSwitchComponent), findsOneWidget);

      await tester.tap(find.byType(ToggleSwitchComponent));
      await _waitForCondition(tester, () => fired);
      await tester.pumpAndSettle();
      expect(PreferenceService.instance.shouldFetchRemoteIcons(), isTrue);
      expect(find.text('Fetch'), findsOneWidget);
      expect(requestedPaths, isEmpty);

      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pump();
      await _waitForCondition(
        tester,
        () => find.text('Use website icon').evaluate().isNotEmpty,
      );

      expect(requestedPaths, ['/v1/zed.dev']);
    },
    skip: rustTestSkipReason != null,
  );

  for (final cached in [false, true]) {
    testWidgets(
      'a corrupt ${cached ? "cached" : "fresh"} icon can be retried after the server replaces it',
      (tester) async {
        await PreferenceService.instance.setShouldFetchRemoteIcons(true);
        const host = 'corrupt.example';
        if (cached) {
          await tester.runAsync(
            () => RemoteIconService.instance.fetchIcon(host),
          );
        }
        await tester.pumpWidget(
          _testApp(
            CustomIconPage(
              catalog: icons_api.emptyIconCatalog(),
              currentIcon: '',
            ),
          ),
        );
        await tester.enterText(find.byType(TextField), host);
        await tester.pump();
        if (!cached) await tester.tap(find.text('Fetch'));
        await _waitForCondition(
          tester,
          () => find.text('Retry').evaluate().isNotEmpty,
        );
        expect(find.text("Couldn't fetch website icon"), findsOneWidget);
        expect(find.text('Use website icon'), findsNothing);
        expect(requestedPaths, ['/v1/$host']);

        await tester.tap(find.text('Retry'));
        await _waitForCondition(
          tester,
          () => find.text('Use website icon').evaluate().isNotEmpty,
        );
        expect(find.text('Use website icon'), findsOneWidget);
        expect(requestedPaths, ['/v1/$host', '/v1/$host']);
        expect(RemoteIconService.instance.getCachedSync(host), _validPng);
      },
      skip: rustTestSkipReason != null,
    );
  }

  testWidgets(
    'CustomIconPage allows retrying transient failures but keeps confirmed misses non-retryable',
    (tester) async {
      await PreferenceService.instance.setShouldFetchRemoteIcons(true);

      await tester.pumpWidget(
        _testApp(
          CustomIconPage(
            catalog: icons_api.emptyIconCatalog(),
            currentIcon: '',
          ),
        ),
      );
      expect(find.byType(TextField), findsOneWidget);

      await tester.enterText(find.byType(TextField), 'flaky.example');
      await tester.pump();
      await tester.tap(find.text('Fetch'));
      await tester.pump();
      await _waitForCondition(
        tester,
        () => find.text('Retry').evaluate().isNotEmpty,
      );

      expect(find.text("Couldn't fetch website icon"), findsOneWidget);
      expect(find.text('No website icon found'), findsNothing);
      expect(requestedPaths, ['/v1/flaky.example']);

      failFlaky = false;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await _waitForCondition(
        tester,
        () => find.text('Use website icon').evaluate().isNotEmpty,
      );
      expect(requestedPaths, ['/v1/flaky.example', '/v1/flaky.example']);

      await tester.enterText(find.byType(TextField), 'missing.example');
      await tester.pump();
      await tester.tap(find.text('Fetch'));
      await tester.pump();
      await _waitForCondition(
        tester,
        () => find.text('No website icon found').evaluate().isNotEmpty,
      );

      expect(find.text('Retry'), findsNothing);
      expect(find.text('Fetch'), findsNothing);
      expect(requestedPaths, [
        '/v1/flaky.example',
        '/v1/flaky.example',
        '/v1/missing.example',
      ]);
    },
    skip: rustTestSkipReason != null,
  );

  testWidgets(
    'CustomIconPage searches loaded Rust catalog by title and altNames',
    (tester) async {
      SelectedIcon? popped;

      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => ElevatedButton(
              onPressed: () async {
                popped = await Navigator.of(context).push<SelectedIcon>(
                  MaterialPageRoute<SelectedIcon>(
                    builder: (_) => const CustomIconPage(currentIcon: ''),
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );

      Future<SelectedIcon> pick(
        String query,
        String label, {
        String? absentLabel,
      }) async {
        popped = null;
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), query);
        await tester.pump();
        if (absentLabel != null) {
          expect(find.text(absentLabel), findsNothing);
        }
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
        return popped!;
      }

      final aadhaar = await pick('uidai', 'Aadhaar');
      expect(aadhaar.title, 'aadhaar');
      expect(aadhaar.source, IconSource.customIcon);

      final tailscale = await pick('tailscale', 'Tailscale');
      expect(tailscale.title, 'tailscale');
      expect(tailscale.source, IconSource.simpleIcon);

      final brave = await pick('brave', 'Bravecreators', absentLabel: 'Brave');
      expect(brave.title, 'bravecreators');
      expect(brave.source, IconSource.customIcon);

      await tester.pumpWidget(
        _testApp(
          Builder(
            builder: (context) => Column(
              children: [
                for (final selected in [aadhaar, tailscale, brave])
                  IconUtils.instance.getIcon(
                    context,
                    selected.title,
                    iconSrc: selected.source.value,
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
      expect(
        tester
            .widgetList<SvgPicture>(find.byType(SvgPicture))
            .map((widget) => widget.semanticsLabel)
            .toList(),
        ['aadhaar', 'tailscale', 'bravecreators'],
      );
    },
    skip: rustTestSkipReason != null,
  );
}
