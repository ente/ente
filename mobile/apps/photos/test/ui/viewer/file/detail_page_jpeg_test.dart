import "dart:async";
import "dart:io";

import "package:dio/dio.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:image/image.dart" as img;
import "package:package_info_plus/package_info_plus.dart";
import "package:photos/core/cache/image_cache.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/constants.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/metadata/file_magic.dart";
import "package:photos/service_locator.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/actions/file/file_actions.dart";
import "package:photos/ui/viewer/album_slideshow/album_slideshow_page.dart";
import "package:photos/ui/viewer/file/detail_page.dart";
import "package:photos/ui/viewer/file/file_details_widget.dart";
import "package:photos/ui/viewer/file/image_zoom/image_zoom_viewer.dart";
import "package:photos/ui/viewer/file/image_zoom/viewer_jpeg_image.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const viewport = Size(320, 500);
  final files = <EnteFile>[];
  final previews = <ViewerJpegImage>[];
  final thumbnail = img.encodeJpg(img.Image(width: 32, height: 21));

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.init(
      await SharedPreferences.getInstance(),
      Dio(),
      Dio(),
      Dio(),
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1",
        buildNumber: "1",
      ),
    );
  });

  setUp(() {
    files.clear();
    previews.clear();
    final directory = Directory.systemTemp.createTempSync("viewer-jpegs-");
    final bytes = img.encodeJpg(img.Image(width: 960, height: 640));
    for (var id = 0; id < 4; id++) {
      final photo = EnteFile()
        ..localID = "photo-$id"
        ..title = "photo-$id.jpg"
        ..fileType = FileType.image;
      final file = File("${directory.path}/${photo.title}")
        ..writeAsBytesSync(bytes);
      FileLruCache.put("${photo.tag}falsefalse", file);
      ThumbnailInMemoryLruCache.put(photo, thumbnail, thumbnailSmallSize);
      ThumbnailInMemoryLruCache.put(photo, thumbnail, thumbnailLargeSize);
      files.add(photo);
      previews.add(ViewerJpegImage.fit(file, viewport));
    }
    addTearDown(() {
      FileLruCache.clearAll();
      ThumbnailInMemoryLruCache.clearAll();
      imageCache.clear();
      directory.deleteSync(recursive: true);
    });
  });

  Future<void> openPage(WidgetTester tester, Widget page) async {
    tester.binding.defaultBinaryMessenger.setMockMessageHandler(
      "dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle",
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    tester.view
      ..physicalSize = viewport
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: darkThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: page,
      ),
    );
  }

  DetailPage detailPage(List<EnteFile> items) => DetailPage(
    DetailPageConfiguration(
      items,
      1,
      "viewer-test",
      mode: DetailPageMode.selection,
      onSelectionRemoved: (_) {},
    ),
  );

  Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
    for (var frame = 0; frame < 100 && !ready(); frame++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(ready(), isTrue);
  }

  testWidgets("swiping between JPEGs reuses their fitted previews", (
    tester,
  ) async {
    await openPage(tester, detailPage(files));
    final viewer = find.byType(ImageZoomViewer).hitTestable();
    ImageZoomViewer visible() => tester.widget<ImageZoomViewer>(viewer);
    await waitFor(
      tester,
      () => previews
          .take(3)
          .every((preview) => imageCache.statusForKey(preview).keepAlive),
    );
    expect(visible().imageProvider, previews[1]);
    expect(imageCache.statusForKey(previews.last).untracked, isTrue);
    expect(
      previews.every(
        (preview) => imageCache.statusForKey(FileImage(preview.file)).untracked,
      ),
      isTrue,
    );
    for (final index in [2, 1]) {
      await tester.drag(viewer, Offset(index == 2 ? -250 : 250, 0));
      await tester.pumpAndSettle();
      await waitFor(tester, () => visible().imageProvider == previews[index]);
      if (index == 2) {
        await waitFor(
          tester,
          () => imageCache.statusForKey(previews.last).keepAlive,
        );
        final center = tester.getCenter(viewer);
        final detail = FileImage(previews[index].file);
        Future<void> pinch({required bool returnToFit}) async {
          final left = await tester.startGesture(center - const Offset(40, 0));
          final right = await tester.startGesture(center + const Offset(40, 0));
          await tester.pump();
          await left.moveTo(center - const Offset(80, 0));
          await right.moveTo(center + const Offset(80, 0));
          await tester.pump(const Duration(milliseconds: 60));
          expect(visible().controller!.transform.scale, closeTo(2.0, 0.01));
          expect(imageCache.statusForKey(detail).untracked, isTrue);
          if (returnToFit) {
            await left.moveTo(center - const Offset(40, 0));
            await right.moveTo(center + const Offset(40, 0));
          }
          await left.up();
          await right.up();
        }

        await pinch(returnToFit: true);
        await tester.pumpAndSettle();
        expect(visible().controller!.isZoomed, isFalse);
        expect(imageCache.statusForKey(detail).untracked, isTrue);

        await pinch(returnToFit: false);
        await tester.pump();
        expect(imageCache.statusForKey(detail).untracked, isFalse);
        await waitFor(tester, () => visible().imageProvider == detail);
        expect(visible().controller!.transform.scale, closeTo(2.0, 0.01));
        await visible().controller!.reset(animated: false);
        await waitFor(tester, () => visible().imageProvider == previews[index]);
      }
    }
    const landscape = Size(500, 320);
    tester.view.physicalSize = landscape;
    await tester.pump();
    await waitFor(
      tester,
      () => previews
          .take(3)
          .every(
            (preview) => imageCache
                .statusForKey(ViewerJpegImage.fit(preview.file, landscape))
                .keepAlive,
          ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  final detailsSheet = find.byType(FileDetailsWidget);
  final detailsHeading = find.descendant(
    of: detailsSheet,
    matching: find.text("Details"),
  );

  Offset detailsDragStart(WidgetTester tester) =>
      Offset(viewport.width / 2, tester.getCenter(detailsHeading).dy);

  Future<PageController> openDetails(WidgetTester tester) async {
    const paths = MethodChannel("plugins.flutter.io/path_provider");
    final messenger = tester.binding.defaultBinaryMessenger;
    final directory = previews.first.file.parent.path;
    messenger.setMockMethodCallHandler(paths, (_) async => directory);
    FlutterSecureStorage.setMockInitialValues({});
    EntePhotosRust.initMock(api: _DetailsRustApi());
    addTearDown(() {
      EntePhotosRust.dispose();
      messenger.setMockMethodCallHandler(paths, null);
    });
    await tester.runAsync(() async {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setInt(Configuration.userIDKey, 1);
      await Configuration.instance.init(preferences);
    });
    for (final file in files) {
      file
        ..localDateTime = DateTime.utc(2026).microsecondsSinceEpoch
        ..pubMagicMetadata = PubMagicMetadata(w: 960, h: 640, mediaType: 0)
        ..fileSize = 1000;
    }

    await openPage(tester, detailPage(files));
    final pageView = find.byType(PageView);
    final controller = tester.widget<PageView>(pageView).controller!;
    unawaited(showDetailsSheet(tester.element(pageView), files[1]));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    return controller;
  }

  Future<void> expectDetailsSelection(
    WidgetTester tester,
    PageController controller,
    int index,
  ) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.widget<FileDetailsWidget>(detailsSheet).file, files[index]);
    expect(controller.page, index.toDouble());
  }

  Future<void> slowDetailsSwipe(WidgetTester tester, double dx) async {
    await tester.timedDragFrom(
      detailsDragStart(tester),
      Offset(dx, 0),
      const Duration(seconds: 4),
    );
  }

  Future<void> dragDetailsByFrames(
    WidgetTester tester,
    Iterable<double> deltas,
  ) async {
    const frame = Duration(milliseconds: 16);
    final gesture = await tester.startGesture(detailsDragStart(tester));
    var elapsed = Duration.zero;
    for (final dx in deltas) {
      elapsed += frame;
      await gesture.moveBy(Offset(dx, 0), timeStamp: elapsed);
      await tester.pump(frame);
    }
    await gesture.up(timeStamp: elapsed + frame);
  }

  testWidgets("slow swipes keep the details sheet and viewer in sync", (
    tester,
  ) async {
    final controller = await openDetails(tester);
    final route = ModalRoute.of(tester.element(detailsSheet));
    Future<void> swipe(double dx, int expectedIndex) async {
      await slowDetailsSwipe(tester, dx);
      await expectDetailsSelection(tester, controller, expectedIndex);
      expect(ModalRoute.of(tester.element(detailsSheet)), same(route));
    }

    tester.view.viewInsets = const FakeViewPadding(bottom: 125);
    await tester.pump();
    await swipe(-120, 1);
    tester.view.resetViewInsets();
    await tester.pump();

    await swipe(-120, 2);
    await swipe(120, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets("pulling back a details swipe keeps the selected photo", (
    tester,
  ) async {
    final controller = await openDetails(tester);

    for (final outwardFrames in [8, 12]) {
      await dragDetailsByFrames(tester, [
        ...List.filled(outwardFrames, -10),
        ...List.filled(6, 10),
      ]);
      await expectDetailsSelection(tester, controller, 1);
    }

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets("short details drags page only with a fast flick", (
    tester,
  ) async {
    final controller = await openDetails(tester);

    await dragDetailsByFrames(tester, List.filled(10, -3.6));
    await expectDetailsSelection(tester, controller, 1);

    await dragDetailsByFrames(tester, List.filled(6, -6));
    await expectDetailsSelection(tester, controller, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets("a caption draft still blocks swipes after scrolling away", (
    tester,
  ) async {
    files[1] = _CaptionEditableFile(files[1]);
    final controller = await openDetails(tester);
    final scroll = tester
        .widget<FileDetailsWidget>(detailsSheet)
        .scrollController!;
    final caption = find.descendant(
      of: detailsSheet,
      matching: find.byType(EditableText),
    );
    const draft = "Unsaved caption";
    await tester.enterText(caption, draft);
    tester.view.viewInsets = const FakeViewPadding(bottom: 125);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    tester.view.resetViewInsets();
    tester.widget<EditableText>(caption).focusNode.unfocus();
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);

    await slowDetailsSwipe(tester, -120);
    await expectDetailsSelection(tester, controller, 1);

    tester.view.physicalSize = const Size(320, 240);
    await tester.pump();
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pump();
    expect(scroll.offset, greaterThan(0));
    expect(caption.hitTestable(), findsNothing);

    await slowDetailsSwipe(tester, -120);
    await expectDetailsSelection(tester, controller, 1);

    scroll.jumpTo(0);
    await tester.pump();
    expect(tester.widget<EditableText>(caption).controller.text, draft);
    await tester.enterText(caption, "");
    tester.widget<EditableText>(caption).focusNode.unfocus();
    await tester.pump();

    await slowDetailsSwipe(tester, -120);
    await expectDetailsSelection(tester, controller, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets("a steady pinch sharpens the open JPEG before release", (
    tester,
  ) async {
    await openPage(tester, detailPage(files));
    final viewer = find.byType(ImageZoomViewer).hitTestable();
    ImageZoomViewer visible() => tester.widget<ImageZoomViewer>(viewer);
    await waitFor(tester, () => visible().imageProvider == previews[1]);
    final detail = FileImage(previews[1].file);
    final center = tester.getCenter(viewer);
    final left = await tester.startGesture(center - const Offset(40, 0));
    final right = await tester.startGesture(center + const Offset(40, 0));
    for (var step = 0; step < 10; step++) {
      await right.moveBy(const Offset(8, 0));
      await tester.pump(const Duration(milliseconds: 40));
    }
    expect(imageCache.statusForKey(detail).untracked, isTrue);
    await tester.pump(const Duration(milliseconds: 120));
    await right.moveBy(const Offset(1, 1));
    await left.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(imageCache.statusForKey(detail).untracked, isFalse);
    await waitFor(tester, () => visible().imageProvider == detail);
    await right.up();
    await tester.pumpAndSettle();
    expect(visible().controller!.isZoomed, isTrue);
    expect(visible().imageProvider, detail);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets("JPEG neighbors warm when a video page settles", (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final cacheDirectory = Completer<String>();
    messenger.setMockMethodCallHandler(
      const MethodChannel("plugins.flutter.io/path_provider"),
      (_) => cacheDirectory.future,
    );

    EnteFile video(int id) {
      final file = EnteFile()
        ..generatedID = id
        ..title = "video-$id.mp4"
        ..fileType = FileType.video;
      ThumbnailInMemoryLruCache.put(file, thumbnail, thumbnailSmallSize);
      return file;
    }

    await openPage(
      tester,
      detailPage([files.first, video(1), video(2), files.last]),
    );
    await waitFor(
      tester,
      () => imageCache.statusForKey(previews.first).keepAlive,
    );
    expect(imageCache.statusForKey(previews.last).untracked, isTrue);

    final pageView = find.byType(PageView);
    final controller = tester.widget<PageView>(pageView).controller!;
    final drag = await tester.startGesture(tester.getCenter(pageView));
    await drag.moveBy(const Offset(-30, 0));
    await drag.moveBy(const Offset(-190, 0));
    await tester.pump(const Duration(milliseconds: 30));
    expect(controller.page!.round(), 2);
    expect(imageCache.statusForKey(previews.last).untracked, isTrue);
    await drag.up();
    await waitFor(
      tester,
      () => imageCache.statusForKey(previews.last).keepAlive,
    );
    expect(controller.position.isScrollingNotifier.value, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets("album slideshow decodes each JPEG only when displayed", (
    tester,
  ) async {
    await openPage(tester, AlbumSlideshowPage(files: files, title: "Album"));

    Future<void> expectCurrent(int index) async {
      await waitFor(
        tester,
        () => tester
            .widgetList<ImageZoomViewer>(find.byType(ImageZoomViewer))
            .any((viewer) => viewer.imageProvider == previews[index]),
      );
      expect(imageCache.statusForKey(previews[index + 1]).untracked, isTrue);
    }

    await expectCurrent(0);
    await tester.pump(
      Duration(seconds: localSettings.albumSlideshowDurationSeconds),
    );
    await expectCurrent(1);
    await tester.tapAt(const Offset(310, 250));
    await tester.pump();
    await expectCurrent(2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}

class _DetailsRustApi extends Fake implements EntePhotosRustApi {
  @override
  double? crateApiMetadataApiMegapixels({int? width, int? height}) => null;
}

class _CaptionEditableFile extends EnteFile {
  _CaptionEditableFile(super.file) : super.from();

  @override
  bool get isUploaded => true;
}
