import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:typed_data";

import "package:dio/dio.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/rendering.dart" show RenderParagraph;
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:image/image.dart" as img;
import "package:material_ui/material_ui.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:photo_manager/photo_manager.dart" show AssetEntity;
import "package:photos/core/cache/image_cache.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/details_sheet_event.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/models/memories/memory_music_track.dart";
import "package:photos/models/metadata/file_magic.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/memories/memory_faces.dart";
import "package:photos/services/memories/memory_music_controller.dart";
import "package:photos/services/memories/memory_music_player.dart";
import "package:photos/src/rust/api/memories_api.dart"
    show MemoryPhotoFraming, MemoryPhotoPose;
import "package:photos/src/rust/api/ml_db_api.dart"
    show FaceBox, ImageFaceBoxes;
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/home/memories/full_screen_memory.dart";
import "package:photos/ui/home/memories/memory_music_session.dart";
import "package:photos/ui/home/memories/memory_progress_indicator.dart";
import "package:photos/ui/home/memories/memory_share_sheet.dart";
import "package:photos/ui/home/memories/memory_viewer_cards.dart";
import "package:photos/ui/viewer/file/file_widget.dart";
import "package:photos/ui/viewer/file/image_zoom/image_zoom_viewer.dart";
import "package:photos/ui/viewer/file/image_zoom/viewer_jpeg_image.dart";
import "package:photos/ui/viewer/gallery/component/gallery_file_widget.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final imageBytes = base64Decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGP4z8DwHwAFAAH/iZk9HQAAAABJRU5ErkJggg==",
  );
  late Directory directory;
  late File imageFile;
  late EnteFile file;
  late ValueNotifier<int> indexNotifier;
  late _MemoryMusicPlayer player;
  late MemoryMusicController music;
  final rust = _RustApi();
  const track = MemoryMusicTrack(
    id: "track",
    url: "https://example.com/track.mp3",
  );

  setUpAll(() async {
    EntePhotosRust.initMock(api: rust);
    SharedPreferences.setMockInitialValues({"remote_flags": "{}"});
    final preferences = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(
      preferences,
      Dio(),
      Dio(),
      Dio(),
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1.0.0",
        buildNumber: "1",
      ),
    );
    expect(hasGrantedMLConsent, isFalse);
    // Configuration stores preferences before initializing native plugins.
    try {
      await Configuration.instance.init(preferences);
    } on MissingPluginException catch (_) {}

    memoriesCacheService;
    directory = Directory.systemTemp.createTempSync("memory_popup_test");
    imageFile = File("${directory.path}/photo.png")
      ..writeAsBytesSync(imageBytes);
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  setUp(() {
    file = EnteFile()
      ..generatedID = 1
      ..localID = "memory-photo"
      ..fileType = FileType.image
      ..title = "photo.png"
      ..creationTime = DateTime(2026).microsecondsSinceEpoch;
    ThumbnailInMemoryLruCache.put(file, imageBytes, thumbnailSmallSize);
    ThumbnailInMemoryLruCache.put(file, imageBytes, thumbnailLargeSize);
    FileLruCache.put("${file.tag}falsefalse", imageFile);
    indexNotifier = ValueNotifier(0);
    player = _MemoryMusicPlayer();
    music = MemoryMusicController(
      assignments: const {"memory": track},
      initiallyMuted: false,
      persistMuted: (_) async {},
      player: player,
      tracks: const [track],
    );
  });

  tearDown(() {
    music.dispose();
    indexNotifier.dispose();
    ThumbnailInMemoryLruCache.clearAll();
    FileLruCache.clearAll();
  });

  Future<void> openMemory(
    WidgetTester tester, {
    String title = "Memory",
    bool isActive = true,
    ValueChanged<bool>? onLockChanged,
    VoidCallback? onNextMemory,
    List<EnteFile>? files,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: MemoryAudioScope(
          controller: music,
          isMusicMuted: false,
          isVideoMuted: false,
          toggleMusicMuted: music.toggleMuted,
          toggleVideoMuted: () async {},
          child: FullScreenMemoryData(
            memories: [
              for (final file in files ?? [file]) Memory(file, -1),
            ],
            indexNotifier: indexNotifier,
            removeCurrentMemory: () {},
            preloadThumbnail: (_) {},
            preloadVideos: (_) {},
            child: FullScreenMemory(
              title,
              0,
              memoryID: "memory",
              personID: "person",
              isActive: isActive,
              onMediaInteractionLockChanged: onLockChanged,
              onNextMemory: onNextMemory,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  double progress(WidgetTester tester) => tester
      .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
      .value!;

  List<double> zoom(WidgetTester tester) => tester
      .widget<Transform>(
        find
            .descendant(
              of: find.byType(MemoriesZoomWidget).last,
              matching: find.byType(Transform),
            )
            .first,
      )
      .transform
      .storage
      .toList();

  FileWidget media(WidgetTester tester) =>
      tester.widget<FileWidget>(find.byType(FileWidget));

  testWidgets("a held memory pinch sharpens until the last finger lifts", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(720, 1440);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final jpeg = File("${directory.path}/portrait.jpg")
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 1200, height: 1600)));
    file.title = "portrait.jpg";
    FileLruCache.put("${file.tag}falsefalse", jpeg);
    final fit = ViewerJpegImage.fit(
      jpeg,
      const Size(720, 1440) * 1.15,
      maxSide: 6000,
    );
    final detail = FileImage(jpeg);
    final viewerFinder = find.byType(ImageZoomViewer);
    ImageZoomViewer viewer() => tester.widget<ImageZoomViewer>(viewerFinder);
    Future<void> waitFor(ImageProvider expected) async {
      final image = find.descendant(
        of: viewerFinder,
        matching: find.image(expected),
      );
      for (var i = 0; i < 100 && image.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(image, findsOneWidget);
    }

    await openMemory(tester, isActive: false);
    await waitFor(MemoryImage(imageBytes));
    expect(imageCache.statusForKey(fit).untracked, isTrue);
    expect(imageCache.statusForKey(detail).untracked, isTrue);
    await openMemory(tester);
    await waitFor(fit);
    final preview = viewer().imageProvider;
    final startZoom = zoom(tester);
    await tester.pump(const Duration(seconds: 2));
    expect(zoom(tester), isNot(startZoom));
    expect(viewer().imageProvider, same(preview));
    expect(imageCache.statusForKey(detail).untracked, isTrue);

    final center = tester.getCenter(viewerFinder);
    const radius = Offset(35, 0);
    final quickLeft = await tester.startGesture(center - radius);
    final quickRight = await tester.startGesture(center + radius);
    await quickRight.moveBy(radius);
    await tester.pump(const Duration(milliseconds: 50));
    await quickLeft.up();
    await quickRight.up();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(viewer().controller!.isZoomed, isFalse);
    expect(imageCache.statusForKey(detail).untracked, isTrue);

    final left = await tester.startGesture(center - radius);
    final right = await tester.startGesture(center + radius);
    await left.moveTo(center - radius * 2);
    await right.moveTo(center + radius * 2);
    await tester.pump();
    expect(viewer().controller!.isZoomed, isTrue);
    final pausedProgress = progress(tester);
    for (var i = 0; i < 12; i++) {
      await right.moveBy(const Offset(3, 0));
      await tester.pump(const Duration(milliseconds: 30));
    }
    expect(imageCache.statusForKey(detail).untracked, isTrue);
    for (var i = 0; i < 3; i++) {
      await right.moveBy(const Offset(0.3, 1));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await left.up();
    await tester.pump(const Duration(milliseconds: 110));
    expect(imageCache.statusForKey(detail).untracked, isFalse);
    final extraFinger = await tester.startGesture(center - radius);
    await right.moveBy(radius);
    await tester.pump();
    await waitFor(detail);
    await extraFinger.up();
    expect(progress(tester), pausedProgress);
    expect(viewer().controller!.isZoomed, isTrue);
    await right.up();
    await tester.pump();
    await tester.pump(viewer().animationDuration);
    expect(viewer().controller!.isZoomed, isFalse);
    expect(progress(tester), greaterThan(pausedProgress));
    await waitFor(fit);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 50));
  });

  EnteFile laterPhoto() {
    final later = EnteFile()
      ..generatedID = 2
      ..localID = "later-photo"
      ..fileType = FileType.image
      ..creationTime = DateTime(2026, 1, 4).microsecondsSinceEpoch;
    ThumbnailInMemoryLruCache.put(later, imageBytes, thumbnailSmallSize);
    ThumbnailInMemoryLruCache.put(later, imageBytes, thumbnailLargeSize);
    FileLruCache.put("${later.tag}falsefalse", imageFile);
    return later;
  }

  testWidgets("a photo moves along the framing planned for its faces", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = const Size(720, 1440);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const faces = ImageFaceBoxes(
      imageWidth: 1200,
      imageHeight: 1600,
      boxes: [FaceBox(x: 0.1, y: 0.2, width: 0.3, height: 0.4)],
      people: ["person"],
    );
    final preferences = await SharedPreferences.getInstance();
    addTearDown(() {
      memoryFaces = const {};
      rust.framing = _RustApi.still;
      return preferences.setString("remote_flags", "{}");
    });
    memoryFaces = {file.localID!: faces};
    expect(memoryFaces, isEmpty);
    await preferences.setString("remote_flags", '{"faceSearchEnabled":true}');
    expect(memoryFaces, isNotEmpty);
    rust.framing = const MemoryPhotoFraming(
      start: MemoryPhotoPose(scale: 1.5, dx: 0.3, dy: 0),
      end: MemoryPhotoPose(scale: 1.8, dx: -0.18, dy: 0.09),
      decodeScale: 1.8,
      fills: true,
    );
    file.pubMagicMetadata = PubMagicMetadata(w: 1200, h: 1600);
    final later = laterPhoto();
    Offset shift() => tester
        .widget<FractionalTranslation>(
          find.descendant(
            of: find.byType(MemoriesZoomWidget),
            matching: find.byType(FractionalTranslation),
          ),
        )
        .translation;

    await openMemory(tester, files: [file, later]);
    expect(rust.planned, (
      0.75,
      0.5,
      faces,
      "person",
      108 / 720,
      80 / 720,
      false,
    ));
    expect(media(tester).jpegPreviewScale, 1.8);
    expect(find.byType(ImageFiltered), findsOneWidget);
    expect(zoom(tester).first, 1.5);
    expect(shift(), const Offset(0.3 / 1.5, 0));
    await tester.pump(const Duration(seconds: 2));
    expect(zoom(tester).first, inExclusiveRange(1.5, 1.8));
    expect(shift().dx, lessThan(0.3 / 1.5));

    memoryFaces = {later.localID!: faces};
    rust.planned = null;
    await openMemory(tester, files: [file, later]);
    expect(rust.planned?.$3, faces);
    indexNotifier.value = 1;
    await tester.pump();
    expect(rust.planned?.$3, faces);
    expect(rust.planned?.$7, isTrue);
    indexNotifier.value = 0;
    await tester.pump();
    expect(rust.planned?.$3, isNull);
    expect(rust.planned?.$7, isFalse);
    rust.framing = _RustApi.still;
    indexNotifier.value = 1;
    await tester.pump();
    expect(find.byType(ImageFiltered), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("a slow first photo gets the full title", (tester) async {
    final photo = _PendingPhoto()
      ..localID = "pending"
      ..fileType = FileType.image;
    await openMemory(tester, title: "a day in new-york/NYC", files: [photo]);
    await tester.pump(const Duration(seconds: 7));
    expect(find.byTooltip("Share"), findsOneWidget);
    final screen = tester.getRect(find.byType(FullScreenMemory));
    await tester.tapAt(Offset(screen.width * 0.1, screen.center.dy));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), 0);
    media(tester).onFinalFileLoad!(memoryDuration: 5);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1900));
    expect(find.bySemanticsLabel("A Day In New-York/NYC"), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byTooltip("Share"), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("the loader stays centered until a framed photo shows", (
    tester,
  ) async {
    addTearDown(() => rust.framing = _RustApi.still);
    const pose = MemoryPhotoPose(scale: 3, dx: 0.4, dy: -0.3);
    rust.framing = const MemoryPhotoFraming(
      start: pose,
      end: pose,
      decodeScale: 3,
      fills: true,
    );
    final photo = _PendingPhoto()
      ..localID = "pending"
      ..fileType = FileType.image;
    final thumbnail = Uint8List.fromList(imageBytes);
    ThumbnailInMemoryLruCache.put(photo, thumbnail, thumbnailLargeSize);
    await openMemory(tester, files: [photo]);
    await tester.pump(const Duration(milliseconds: 400));
    final loader = find.byType(CircularProgressIndicator);
    final memory = find.byType(FullScreenMemory);
    expect(
      tester.getRect(loader),
      Rect.fromCenter(center: tester.getCenter(memory), width: 14, height: 14),
    );
    await tester.runAsync(
      () => precacheImage(MemoryImage(thumbnail), tester.element(memory)),
    );
    await tester.pump();
    expect(loader, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  Future<void> checkOpeningTitle(WidgetTester tester, String date) async {
    await tester.pump(const Duration(seconds: 1));
    final openingTitle = find.descendant(
      of: find.byType(MemoryOpeningTitle),
      matching: find.text("Memory"),
    );
    expect(openingTitle, findsOneWidget);
    expect(find.bySemanticsLabel(date), findsOneWidget);
    expect(
      tester.widget<Text>(openingTitle).style?.fontFamily,
      "packages/${TextStyles.fontPackage}/Gochi Hand",
    );
    expect(
      tester.widget<Text>(find.text(date)).style?.fontFamily,
      TextStyles.mini.fontFamily,
    );
  }

  testWidgets("rapid returns keep the active photo's zoom pausable", (
    tester,
  ) async {
    final later = laterPhoto();
    file.pubMagicMetadata = PubMagicMetadata(caption: "First photo");
    await openMemory(tester, files: [file, later]);
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byType(MemoryOpeningTitle), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(MemoryOpeningTitle), findsNothing);
    expect(find.byTooltip("Share"), findsOneWidget);
    expect(progress(tester), greaterThan(0));

    final screen = tester.getRect(find.byType(FullScreenMemory));
    await tester.tapAt(Offset(screen.width * 0.1, screen.center.dy));
    await tester.pump();
    await checkOpeningTitle(tester, "JAN 2026");
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.text("Memory"), findsOneWidget);

    for (final x in [0.9, 0.1]) {
      await tester.tapAt(Offset(screen.width * x, screen.center.dy));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }
    await checkOpeningTitle(tester, "JAN 2026");
    await tester.tapAt(screen.center);
    await tester.pump();
    expect(find.text("First photo"), findsOneWidget);
    expect(indexNotifier.value, 0);
    await tester.tapAt(screen.center);
    await tester.pump();
    expect(indexNotifier.value, 1);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pump();
    final hold = await tester.startGesture(screen.center);
    await tester.pump();
    final zoomAfterReturn = zoom(tester);
    await tester.pump(const Duration(milliseconds: 500));
    expect(zoom(tester), zoomAfterReturn);
    await hold.up();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), greaterThan(0));
    expect(zoom(tester), isNot(zoomAfterReturn));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  const popup = Key("popup");

  void showPopup(WidgetTester tester) => unawaited(
    Navigator.of(tester.element(find.byType(FullScreenMemory))).push(
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, _, _) => const SizedBox.expand(key: popup),
      ),
    ),
  );

  MemoryProgressIndicator steps(WidgetTester tester) => tester
      .widget<MemoryProgressIndicator>(find.byType(MemoryProgressIndicator));

  testWidgets("the poster shares alone or with selected originals", (
    tester,
  ) async {
    tester.view.physicalSize =
        const Size(390, 844) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await openMemory(tester, isActive: false);
    final viewer = find.byType(FullScreenMemory);
    await tester.runAsync(
      () => precacheImage(MemoryImage(imageBytes), tester.element(viewer)),
    );
    final memories = [Memory(file, -1), Memory(laterPhoto(), -1)];
    final collage = MemoryCollage(memories, landscape: false);
    for (final addPhoto in [false, true]) {
      final result = showMemoryShareSelectionSheet(
        tester.element(viewer),
        memories: memories,
        initialIndex: memories.length,
        canShareMemoryLink: true,
        collage: collage,
      );
      await tester.pumpAndSettle();
      expect(find.text("Share 3 items"), findsOneWidget);
      expect(
        tester.getCenter(find.text("or share")).dx,
        closeTo(
          tester
              .getCenter(
                find.widgetWithText(ButtonComponent, "Share private link"),
              )
              .dx,
          0.5,
        ),
      );
      final tiles = find.byType(GalleryFileWidget);
      await tester.tap(tiles.at(0));
      await tester.tap(tiles.at(1));
      await tester.pumpAndSettle();
      expect(find.text("Share 1 item"), findsOneWidget);
      for (final label in ["Share private link", "Video"]) {
        final button = find.widgetWithText(ButtonComponent, label);
        expect(tester.widget<ButtonComponent>(button).isDisabled, isTrue);
      }
      if (addPhoto) {
        await tester.tap(tiles.last);
        await tester.pumpAndSettle();
        final originals = find.widgetWithText(ButtonComponent, "Originals");
        expect(tester.widget<ButtonComponent>(originals).isDisabled, isTrue);
        final drag = await tester.startGesture(tester.getCenter(tiles.last));
        await tester.pump(const Duration(milliseconds: 600));
        await drag.moveBy(const Offset(-8, 0));
        await tester.pump();
        await drag.moveTo(tester.getCenter(tiles.at(1)));
        await drag.up();
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text(addPhoto ? "Share 2 items" : "Share 1 item"));
      await tester.pumpAndSettle();
      final selection = (await result)!;
      expect(selection.action, MemoryShareSheetAction.shareItems);
      expect(selection.selectedMemories, [if (addPhoto) memories.last]);
      expect(selection.collage, same(collage));
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("share actions start with all items selected", (tester) async {
    tester.view.physicalSize =
        const Size(812, 375) * tester.view.devicePixelRatio;
    addTearDown(tester.view.resetPhysicalSize);
    await openMemory(tester, isActive: false);
    final viewer = find.byType(FullScreenMemory);
    final memories = [Memory(file, -1), Memory(laterPhoto(), -1)];

    for (final (label, action) in [
      ("Share private link", MemoryShareSheetAction.shareMemory),
      ("Originals", MemoryShareSheetAction.shareItems),
      ("Video", MemoryShareSheetAction.shareVideo),
    ]) {
      final result = showMemoryShareSelectionSheet(
        tester.element(viewer),
        memories: memories,
        initialIndex: 0,
        canShareMemoryLink: true,
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(Gallery)).height, greaterThan(0));
      expect(find.text("2 selected"), findsOneWidget);
      await tester.tap(find.byType(GalleryFileWidget).first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(ButtonComponent, label));
      await tester.pumpAndSettle();

      final selection = (await result)!;
      expect(selection.action, action);
      expect(selection.selectedMemories, [memories.last]);
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("share options keep their full labels at large text sizes", (
    tester,
  ) async {
    tester.view.physicalSize =
        const Size(320, 568) * tester.view.devicePixelRatio;
    tester.platformDispatcher.textScaleFactorTestValue = 3.1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openMemory(tester, isActive: false);
    final viewer = find.byType(FullScreenMemory);
    final result = showMemoryShareSelectionSheet(
      tester.element(viewer),
      memories: [Memory(file, -1)],
      initialIndex: 0,
      canShareMemoryLink: false,
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final originals = find.widgetWithText(ButtonComponent, "Originals");
    final actions = find.ancestor(
      of: originals,
      matching: find.byType(SingleChildScrollView),
    );
    final visibleActions = tester.getRect(actions).inflate(0.5);
    for (final label in ["Originals", "Video"]) {
      final text = find.text(label);
      final paragraph = tester.renderObject<RenderParagraph>(text);
      for (final (index, alignment) in [(0, 0.0), (label.length - 1, 1.0)]) {
        await Scrollable.ensureVisible(
          tester.element(text),
          alignment: alignment,
        );
        await tester.pump();
        final glyph = paragraph
            .getBoxesForSelection(
              TextSelection(baseOffset: index, extentOffset: index + 1),
            )
            .single
            .toRect()
            .shift(paragraph.localToGlobal(Offset.zero));
        expect(visibleActions.contains(glyph.topLeft), isTrue);
        expect(visibleActions.contains(glyph.bottomRight), isTrue);
      }
    }
    await Scrollable.ensureVisible(tester.element(originals), alignment: 0.5);
    await tester.pump();
    expect(originals.hitTestable(), findsOneWidget);
    await tester.tap(originals);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(originals, findsNothing);
    expect((await result)!.action, MemoryShareSheetAction.shareItems);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("the public share sheet retains its original actions", (
    tester,
  ) async {
    await localSettings.setInternalUserDisabled(true);
    addTearDown(() => localSettings.setInternalUserDisabled(false));
    await openMemory(tester, isActive: false);
    final viewer = find.byType(FullScreenMemory);
    final memories = [Memory(file, -1), Memory(laterPhoto(), -1)];
    final result = showMemoryShareSelectionSheet(
      tester.element(viewer),
      memories: memories,
      initialIndex: 0,
      canShareMemoryLink: true,
    );
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(ButtonComponent, "Share memory"),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(ButtonComponent, "Share 2 items"));
    await tester.pumpAndSettle();
    expect((await result)!.selectedMemories, memories);

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("the public viewer still goes straight to the next memory", (
    tester,
  ) async {
    await localSettings.setInternalUserDisabled(true);
    addTearDown(() => localSettings.setInternalUserDisabled(false));
    var advances = 0;
    await openMemory(tester, onNextMemory: () => advances++);
    expect(find.byType(BottomIcons), findsOneWidget);
    expect(find.byType(MemoryOpeningTitle), findsNothing);
    expect(steps(tester).totalSteps, 1);
    await tester.pump(const Duration(milliseconds: 5016));
    expect(advances, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("sync can remove the last photo during the opening title", (
    tester,
  ) async {
    await openMemory(tester);
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    final data = tester.widget<FullScreenMemoryData>(
      find.byType(FullScreenMemoryData),
    );
    data.memories.clear();
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("sharing pauses and resumes memory music", (tester) async {
    await openMemory(tester);
    await checkOpeningTitle(tester, "1 JAN 2026");
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byTooltip("Close"), findsOneWidget);
    expect(player.playing, isTrue);
    expect(player.loads, 1);
    await tester.tap(find.byType(MemoryAudioMuteButton));
    await tester.pump();
    expect(player.playing, isFalse);
    await tester.tap(find.byType(MemoryAudioMuteButton));
    await tester.pump();
    expect(player.playing, isTrue);

    await tester.tap(find.byTooltip("Share"));
    await tester.pumpAndSettle();
    expect(find.byType(GalleryFileWidget), findsOneWidget);
    for (final label in ["Share private link", "Originals", "Video"]) {
      final button = find.widgetWithText(ButtonComponent, label);
      expect(tester.widget<ButtonComponent>(button).isDisabled, isFalse);
    }
    expect(player.playing, isFalse);
    final paused = progress(tester);
    await tester.pump(const Duration(seconds: 6));
    expect(progress(tester), paused);
    Navigator.of(tester.element(find.byType(FullScreenMemory))).pop();
    await tester.pumpAndSettle();
    expect(player.playing, isTrue);
    expect(progress(tester), 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("video pauses music before the next memory", (tester) async {
    file.fileType = FileType.video;
    var advances = 0;
    await openMemory(tester, onNextMemory: () => advances++);
    await tester.pump();
    final video = media(tester);
    video.onFinalFileLoad!(memoryDuration: 8);
    await tester.pump();
    await tester.pump(const Duration(seconds: 7));
    expect(advances, 0);
    expect(player.playing, isFalse);
    expect(video.isAudioMutedOverride, isFalse);
    expect(
      tester
          .widget<MemoryAudioMuteButton>(find.byType(MemoryAudioMuteButton))
          .mutesVideoAudio,
      isTrue,
    );
    await tester.pump(const Duration(seconds: 2));
    expect(advances, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 500));
  });

  testWidgets("advancing past the last photo unlocks paging", (tester) async {
    final later = laterPhoto();
    var advances = 0;
    var locked = false;
    await openMemory(
      tester,
      files: [file, later],
      onLockChanged: (value) => locked = value,
      onNextMemory: () => advances++,
    );
    final screen = tester.getRect(find.byType(FullScreenMemory));
    for (var i = 0; i < 2; i++) {
      await tester.tapAt(screen.center);
      await tester.pump();
    }
    await tester.pump(const Duration(milliseconds: 601));
    expect(media(tester).file, later);
    expect(steps(tester).currentIndex, 1);
    expect(advances, 0);

    media(tester).shouldDisableScroll!(true);
    expect(locked, isTrue);
    await tester.tapAt(screen.center);
    await tester.pump();
    expect(advances, 1);
    expect(locked, isFalse);
    expect(indexNotifier.value, 1);
    await tester.pump(const Duration(milliseconds: 5016));
    expect(advances, 1);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("a popup pauses memories and resumes from the same point", (
    tester,
  ) async {
    await openMemory(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), greaterThan(0));
    expect(player.playing, isTrue);

    showPopup(tester);
    await tester.pump();
    final pausedProgress = progress(tester);
    final pausedZoom = zoom(tester);
    expect(media(tester).isActive, isFalse);
    expect(player.playing, isFalse);

    await tester.pump(const Duration(seconds: 6));
    expect(progress(tester), pausedProgress);
    expect(zoom(tester), pausedZoom);

    Navigator.of(tester.element(find.byKey(popup))).pop();
    await tester.pump();
    expect(progress(tester), pausedProgress);
    expect(media(tester).isActive, isTrue);
    expect(player.playing, isTrue);
    expect(player.loads, 1);
    await tester.pump(const Duration(milliseconds: 100));
    expect(progress(tester), greaterThan(pausedProgress));
    expect(zoom(tester), isNot(pausedZoom));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });

  testWidgets("ready media respects the popup and existing viewer pause", (
    tester,
  ) async {
    final loadCompleted = Completer<void>();
    player.loadCompleted = loadCompleted.future;
    await openMemory(tester);
    showPopup(tester);
    await tester.pump();

    media(tester).onFinalFileLoad!(memoryDuration: 5);
    loadCompleted.complete();
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(progress(tester), 0);
    expect(media(tester).isActive, isFalse);
    expect(player.playing, isFalse);

    Bus.instance.fire(
      DetailsSheetEvent(
        localID: file.localID,
        uploadedFileID: file.uploadedFileID,
        opened: true,
      ),
    );
    await tester.pump();
    Navigator.of(tester.element(find.byKey(popup))).pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(progress(tester), 0);
    expect(media(tester).isActive, isFalse);
    expect(player.playing, isFalse);

    Bus.instance.fire(
      DetailsSheetEvent(
        localID: file.localID,
        uploadedFileID: file.uploadedFileID,
        opened: false,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(media(tester).isActive, isTrue);
    expect(player.playing, isTrue);
    await tester.pump(const Duration(milliseconds: 100));
    expect(progress(tester), greaterThan(0));

    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 20));
  });
}

class _MemoryMusicPlayer implements MemoryMusicPlayer {
  bool playing = false;
  int loads = 0;
  Future<void>? loadCompleted;

  @override
  Future<void> configureAudioSession() async {}

  @override
  Future<void> load(MemoryMusicTrack track) async {
    loads++;
    await loadCompleted;
  }

  @override
  Future<void> play() async => playing = true;

  @override
  Future<void> playImmediately() => play();

  @override
  Future<void> pause() async => playing = false;

  @override
  Future<void> pauseImmediately() => pause();

  @override
  Future<void> dispose() async {}
}

class _PendingPhoto extends EnteFile {
  @override
  final getAsset = Completer<AssetEntity?>().future;
}

class _RustApi extends Fake implements EntePhotosRustApi {
  @override
  Uint32List crateApiMemoriesApiSelectMemoryCollagePhotos({
    required List<(int, double)> items,
  }) => Uint32List.fromList([items.length - 1, if (items.length > 1) 0]);

  @override
  double crateApiMemoriesApiMemoryVideoScale({
    required double videoAspect,
    double? posterAspect,
    required double viewportAspect,
  }) => 1;

  static const still = MemoryPhotoFraming(
    start: MemoryPhotoPose(scale: 1, dx: 0, dy: 0),
    end: MemoryPhotoPose(scale: 1.08, dx: 0, dy: 0),
    decodeScale: 1.15,
    fills: false,
  );
  MemoryPhotoFraming framing = still;
  (double, double, ImageFaceBoxes?, String?, double, double, bool)? planned;

  @override
  MemoryPhotoFraming crateApiMemoriesApiPlanMemoryPhotoFraming({
    required double metadataAspect,
    required double viewportAspect,
    ImageFaceBoxes? faces,
    String? person,
    required double safeTop,
    required double safeBottom,
    required bool reverse,
  }) {
    planned = (
      metadataAspect,
      viewportAspect,
      faces,
      person,
      safeTop,
      safeBottom,
      reverse,
    );
    return framing;
  }

  @override
  int crateApiMetadataApiPhotoLocalTime({
    required int creationTime,
    String? localDateTime,
    required int utcOffsetSeconds,
  }) => creationTime + utcOffsetSeconds * Duration.microsecondsPerSecond;
}
