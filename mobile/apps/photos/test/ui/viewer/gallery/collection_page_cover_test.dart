import "dart:async";
import "dart:convert";
import "dart:io";
import "dart:ui" as ui;

import "package:dio/dio.dart";
import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/components/loading_widget.dart";
import "package:figma_squircle/figma_squircle.dart";
import "package:flutter/rendering.dart";
import "package:flutter/services.dart";
import "package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart"
    show PlatformInt64;
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:image/image.dart" as img;
import "package:material_ui/material_ui.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:path_provider_platform_interface/path_provider_platform_interface.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/constants.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/events/collection_meta_event.dart";
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/gateways/entity/models/type.dart";
import "package:photos/models/api/collection/user.dart";
import "package:photos/models/collection/collection.dart";
import "package:photos/models/collection/collection_items.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/file_load_result.dart";
import "package:photos/models/gallery_type.dart";
import "package:photos/models/ignored_file.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/models/metadata/collection_magic.dart";
import "package:photos/models/metadata/common_keys.dart";
import "package:photos/models/ml/face/detection.dart";
import "package:photos/models/ml/face/face_with_embedding.dart";
import "package:photos/models/ml/face/person.dart";
import "package:photos/models/search/hierarchical/camera_filter.dart";
import "package:photos/models/search/hierarchical/face_filter.dart";
import "package:photos/models/search/hierarchical/magic_filter.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/module/download/thumbnail.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/app_navigation_service.dart";
import "package:photos/services/collections_service.dart";
import "package:photos/services/entity_service.dart";
import "package:photos/services/favorites_service.dart";
import "package:photos/services/ignored_files_service.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/src/rust/api/ml_db_api.dart"
    show MlStore, VectorPrecision;
import "package:photos/src/rust/api/photobook_api.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:photos/ui/collections/album/row_item.dart";
import "package:photos/ui/collections/collection_list_page.dart";
import "package:photos/ui/components/bottom_action_bar/action_bar_widget.dart";
import "package:photos/ui/components/bottom_action_bar/selection_action_sheet.dart";
import "package:photos/ui/picker/external_media_picker_page.dart";
import "package:photos/ui/viewer/actions/album_selection_overlay_bar.dart";
import "package:photos/ui/viewer/actions/file_selection_overlay_bar.dart";
import "package:photos/ui/viewer/file/thumbnail_widget.dart";
import "package:photos/ui/viewer/gallery/collection_page.dart";
import "package:photos/ui/viewer/gallery/component/album_cover_app_bar.dart";
import "package:photos/ui/viewer/gallery/component/gallery_file_widget.dart";
import "package:photos/ui/viewer/gallery/component/group/group_header_widget.dart";
import "package:photos/ui/viewer/gallery/gallery.dart";
import "package:photos/ui/viewer/gallery/gallery_app_bar_widget.dart";
import "package:photos/ui/viewer/gallery/hooks/edit_album_details_sheet.dart";
import "package:photos/ui/viewer/gallery/state/gallery_boundaries_provider.dart";
import "package:photos/ui/viewer/gallery/state/gallery_files_inherited_widget.dart";
import "package:photos/ui/viewer/gallery/state/inherited_search_filter_data.dart";
import "package:photos/ui/viewer/gallery/state/search_filter_data_provider.dart";
import "package:photos/ui/viewer/hierarchical_search/app_bar_filter_chips.dart";
import "package:photos/ui/viewer/people/person_face_widget.dart";
import "package:photos/ui/viewer/photobook/book_binding.dart";
import "package:photos/ui/viewer/photobook/photobook_button_stars.dart";
import "package:photos/ui/viewer/photobook/preview_book.dart";
import "package:photos/ui/viewer/search/result/magic_result_screen.dart";
import "package:photos/utils/face/face_thumbnail_cache.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  late PathProviderPlatform previousPathProvider;

  setUpAll(() async {
    EntePhotosRust.initMock(api: _LocalTimeRustApi());
    tempDir = await Directory.systemTemp.createTemp("collection_page_cover_");
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({
      "remote_flags": "{}",
      "ls.photobook_opened": true,
    });
    final preferences = await SharedPreferences.getInstance();
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.resolve(
            Response(requestOptions: options, data: <String, dynamic>{}),
          ),
        ),
      );
    ServiceLocator.instance.init(
      preferences,
      dio,
      Dio(),
      Dio(),
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1.0.0",
        buildNumber: "1",
      ),
    );
    try {
      await Configuration.instance.init(preferences);
    } catch (_) {}
    await Configuration.instance.setUserID(1);
    await Configuration.instance.setKey(base64Encode(List.filled(32, 0)));
    await Configuration.instance.setToken("test-token");
    await CollectionsService.instance.init(preferences);
    await FavoritesService.instance.initFav();
    expect(flagService.internalUser, isTrue);
  });

  setUp(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel("dev.fluttercommunity.plus/connectivity_status"),
          (_) async => null,
        );
    await FilesDB.instance.clearTable();
    await IgnoredFilesService.instance.reset();
    Bus.instance.fire(CollectionUpdatedEvent(1, [], "test_reset"));
    await Future<void>.delayed(Duration.zero);
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = previousPathProvider;
    await tempDir.delete(recursive: true);
  });

  Future<void> mountPicker(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      theme: lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: const ExternalMediaPickerPage(allowMultiple: true),
    ),
  );

  testWidgets("picker search preserves its query on Back and animates tabs", (
    tester,
  ) async {
    final album = _collection()..setName("Cat photos");
    final albums = CollectionsService.instance.collectionIDToCollections;
    albums[album.id] = album;
    addTearDown(() => albums.remove(album.id));
    await mountPicker(tester);
    final field = find.byType(TextField);
    final row = find.byType(AnimatedCrossFade);
    final tabs = find.byType(FilterChipComponent).hitTestable();
    final height = tester.getSize(row).height;
    addTearDown(tester.view.resetViewInsets);
    tester.view.systemGestureInsets = const FakeViewPadding(left: 30);
    addTearDown(tester.view.resetSystemGestureInsets);
    await tester.tap(field);
    tester.view.viewInsets = const FakeViewPadding(bottom: 200);
    await tester.pump();
    await tester.pump(Motion.quick);
    expect(tester.getSize(row).height, inExclusiveRange(0, height));
    await tester.enterText(field, "cat");
    final input = tester.widget<EditableText>(find.byType(EditableText));
    final edgeSwipe = await tester.startGesture(const Offset(1, 240));
    await edgeSwipe.moveBy(const Offset(100, 0));
    await edgeSwipe.up();
    await tester.pump();
    expect(input.focusNode.hasFocus, isTrue);
    final back = SystemChannels.backGesture;
    Future<void> gesture(String method, [Object? args]) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          back.name,
          back.codec.encodeMethodCall(MethodCall(method, args)),
          (_) {},
        );
    tester.view.resetViewInsets();
    await tester.pump();
    await gesture("startBackGesture", {
      "touchOffset": [1.0, 240.0],
      "progress": 0.0,
      "swipeEdge": 0,
    });
    await gesture("commitBackGesture");
    await tester.pump();
    expect(input.controller.text, "cat");
    expect(input.focusNode.hasFocus, isFalse);
    await tester.pump(const Duration(seconds: 1));
    final result = find.text(album.displayName).hitTestable();
    for (var i = 0; i < 100 && result.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.tap(result);
    await tester.pump(const Duration(seconds: 3));
    expect(find.widgetWithText(AppBar, album.displayName), findsOneWidget);
    await tester.tap(find.byTooltip("Back"));
    await tester.pump();
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(disableAnimations: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await tester.enterText(field, "");
    await tester.pump();
    expect(tabs, findsNWidgets(2));
    await _disposeAlbum(tester);
  });

  testWidgets("picker keeps the photo selected through its surviving album", (
    tester,
  ) async {
    await tester.runAsync(() async {
      final original = _file(1);
      final surviving = EnteFile.from(original)
        ..generatedID = 2
        ..collectionID = 2;
      final db = FilesDB.instance;
      await db.insertMultiple([original, surviving]);
      await mountPicker(tester);
      final selection = tester
          .widget<Gallery>(find.byType(Gallery))
          .selectedFiles!;
      selection.selectAll({original});
      await db.deleteFilesFromCollection(1, [original.uploadedFileID!]);
      final refreshed = Completer<void>();
      selection.addListener(() => refreshed.complete());
      Bus.instance.fire(
        CollectionUpdatedEvent(
          1,
          [original],
          "syncDeleteFromRemote",
          type: EventType.deletedFromRemote,
        ),
      );
      await refreshed.future.timeout(const Duration(seconds: 5));
      expect(selection.files, orderedEquals([surviving]));
    });
    await _disposeAlbum(tester);
  });

  testWidgets("sorts Discover photos using the shared sheet", (tester) async {
    final files = [_file(1), _file(3), _file(2)];
    final originalOrder = List<EnteFile>.of(files);
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: MagicResultScreen(
          files,
          name: "Discovery",
          heroTag: "discovery",
          magicFilter: MagicFilter(filterName: "Discovery", occurrence: 3),
        ),
      ),
    );
    await _expectCover(tester, files.first, count: 3);
    for (final (current, next, expected) in [
      ("Most relevant", "Most recent", [files[1], files[2], files[0]]),
      ("Most recent", "Most relevant", originalOrder),
    ]) {
      await tester.tap(find.byTooltip("Sort"));
      await tester.pumpAndSettle();
      expect(find.text("Sort photos"), findsOneWidget);
      expect(
        tester
            .widgetList<MenuComponent>(find.byType(MenuComponent))
            .singleWhere((choice) => choice.trailing != null)
            .title,
        current,
      );
      await tester.tap(find.text(next));
      await _expectCover(tester, expected.first, count: 3);
      expect(
        tester
            .widget<GalleryFilesState>(find.byType(GalleryFilesState))
            .galleryFiles,
        expected,
      );
    }
    await tester.pump(const Duration(seconds: 4));
    await _disposeAlbum(tester);
  });

  testWidgets("keeps interactive back when the album route fades", (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData.copyWith(platform: TargetPlatform.iOS),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => routeToPage(
              context,
              const Scaffold(body: Center(child: Text("Album route"))),
              useFadeTransition: true,
            ),
            child: const Text("Open album"),
          ),
        ),
      ),
    );
    await tester.tap(find.text("Open album"));
    await tester.pumpAndSettle();
    await tester.timedDragFrom(
      const Offset(1, 300),
      const Offset(80, 0),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text("Album route"), findsOneWidget);
    await tester.timedDragFrom(
      const Offset(1, 300),
      const Offset(700, 0),
      const Duration(seconds: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text("Album route"), findsNothing);
    expect(find.text("Open album"), findsOneWidget);
  });

  for (final isOwner in [true, false]) {
    testWidgets(
      "hiding ${isOwner ? 'an owned' : 'a received'} album keeps it usable until closed",
      (tester) async {
        final collection = _collection(ownerID: isOwner ? 1 : 2);
        final file = _file(1);
        await tester.runAsync(() => FilesDB.instance.insertMultiple([file]));
        await _pumpAlbum(tester, collection);
        await _expectCover(tester, file, count: 1);

        expect(find.byTooltip("Make a photobook"), findsOneWidget);
        if (isOwner) {
          collection.mMdVersion = 1;
          collection.magicMetadata = CollectionMagicMetadata(
            visibility: hiddenVisibility,
          );
        } else {
          collection.sharedMmdVersion = 1;
          collection.sharedMagicMetadata = ShareeMagicMetadata(
            visibility: hiddenVisibility,
          );
        }
        Bus.instance.fire(
          CollectionUpdatedEvent(1, [], "test_hide", type: EventType.hide),
        );
        await tester.pumpAndSettle();
        expect(find.byTooltip("Make a photobook"), findsNothing);
        await tester.tap(find.byTooltip("More"));
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheetComponent), findsOneWidget);
        expect(find.text("Make a photobook"), findsNothing);

        await _disposeAlbum(tester);
        await _pumpAlbum(tester, collection);
        expect(find.byType(Gallery), findsNothing);
        await _disposeAlbum(tester);
      },
    );
  }

  testWidgets(
    "photobook keeps the small thumbnail visible until the large one is ready",
    (tester) async {
      final file = _file(17)..pubMmdEncodedJson = '{"w":1024,"h":1024}';
      await tester.runAsync(() => FilesDB.instance.insertMultiple([file]));
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await _pumpAlbum(tester, _collection());
      await _expectCover(tester, file);

      Uint8List thumbnail(int size) =>
          img.encodePng(img.Image(width: size, height: size));
      final small = thumbnail(thumbnailSmallSize);
      ThumbnailInMemoryLruCache.clearCache(file);
      ThumbnailInMemoryLruCache.put(file, small, thumbnailSmallSize);
      addTearDown(() => ThumbnailInMemoryLruCache.clearCache(file));
      await precacheTestImage(
        Image.memory(small, cacheHeight: thumbnailSmallSize).image,
      );

      final large = Completer<Uint8List>();
      final requestedSizes = <int>[];
      const channel = MethodChannel("com.fluttercandies/photo_manager");
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        switch (call.method) {
          case "fetchEntityProperties":
            return {
              "id": file.localID,
              "type": 1,
              "width": 1024,
              "height": 1024,
            };
          case "assetExists":
            return true;
          case "getThumb":
            expect(call.arguments["id"], file.localID);
            requestedSizes.add(call.arguments["option"]["width"] as int);
            return large.future;
          default:
            throw StateError("Unexpected photo manager call: ${call.method}");
        }
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      await tester.tap(find.byTooltip("Make a photobook"));
      for (var i = 0; i < 100 && requestedSizes.isEmpty; i++) {
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(requestedSizes, [thumbnailLargeSize]);
      final photo = find.descendant(
        of: find.byType(PreviewBook),
        matching: find.byType(RawImage),
      );
      int? renderedWidth() =>
          tester.renderObject<RenderImage>(photo).image?.width;
      expect(renderedWidth(), thumbnailSmallSize);
      await tester.pump(const Duration(seconds: 4));
      expect(renderedWidth(), thumbnailSmallSize);

      large.complete(thumbnail(thumbnailLargeSize));
      await tester.idle();
      await tester.pump();
      for (var i = 0; i < 100 && renderedWidth() != thumbnailLargeSize; i++) {
        expect(renderedWidth(), thumbnailSmallSize);
        await tester.pump();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(renderedWidth(), thumbnailLargeSize);
      await _disposeAlbum(tester);
    },
  );

  testWidgets("photobook finds a live photo after the first 100 videos", (
    tester,
  ) async {
    final files = [
      for (var i = 1; i <= 100; i++) _file(i)..fileType = FileType.video,
      _file(101)..fileType = FileType.livePhoto,
    ];
    final fullLoad = Completer<FileLoadResult>();
    final selection = SelectedFiles();
    addTearDown(selection.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: GalleryFilesState(
          child: GalleryBoundariesProvider(
            child: Scaffold(
              body: Gallery(
                tagPrefix: "photobook",
                selectedFiles: selection,
                appBar: GalleryAppBarWidget.sliverConfig(
                  GalleryType.ownedCollection,
                  "Album",
                  selection,
                  collection: _collection(),
                  cover: files.first,
                ),
                asyncLoader: (start, end, {limit, asc}) async => limit == null
                    ? await fullLoad.future
                    : FileLoadResult(files.take(limit).toList(), true),
              ),
            ),
          ),
        ),
      ),
    );
    final book = find.byTooltip("Make a photobook");
    await _expectCover(tester, files.first, count: 100);
    expect(book, findsNothing);

    fullLoad.complete(FileLoadResult(files, false));
    await tester.pumpAndSettle();
    await tester.tap(book);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final coverPhoto = find.descendant(
      of: find.byType(PreviewBook),
      matching: find.byType(ThumbnailWidget),
    );
    expect(tester.widget<ThumbnailWidget>(coverPhoto).file, same(files.last));
    await _disposeAlbum(tester);
  });

  testWidgets("an empty album hides the photobook action", (tester) async {
    await _pumpAlbum(tester, _collection());
    await _expectCover(tester, null, count: 0);
    expect(find.byTooltip("Make a photobook"), findsNothing);
    await _disposeAlbum(tester);
  });

  testWidgets(
    "the photobook stars disappear across albums after the first tap",
    (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove("ls.photobook_opened");
      final file = _file(1);
      final otherFile = _file(2)..collectionID = 2;
      await tester.runAsync(
        () => FilesDB.instance.insertMultiple([file, otherFile]),
      );
      await _pumpAlbum(tester, _collection());
      await _expectCover(tester, file, count: 1);
      final stars = find.byType(PhotobookButtonStars);
      expect(stars, findsOneWidget);
      await tester.tap(find.byTooltip("Make a photobook"));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(PreviewBook), findsOneWidget);
      await _disposeAlbum(tester);

      await prefs.reload();
      expect(LocalSettings(prefs).hasOpenedPhotobook, isTrue);
      await _pumpAlbum(tester, _collection().copyWith(id: 2));
      await _expectCover(tester, otherFile, count: 1);
      await tester.pump(const Duration(seconds: 3));
      expect(find.byTooltip("Make a photobook"), findsOneWidget);
      expect(stars, findsNothing);
      await _disposeAlbum(tester);
    },
  );

  testWidgets("Favorites opens the photobook and a backdrop tap closes it", (
    tester,
  ) async {
    final file = _file(1);
    await tester.runAsync(() => FilesDB.instance.insertMultiple([file]));
    await _pumpAlbum(
      tester,
      _collection().copyWith(type: CollectionType.favorites),
    );
    await _expectCover(tester, file, count: 1);
    await tester.tap(find.byTooltip("Make a photobook"));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final preview = find.byType(PreviewBook);
    final stage = tester.getRect(preview);
    await tester.tapAt(stage.bottomLeft + const Offset(8, -8));
    await tester.pump();
    expect(preview, findsOneWidget);
    await tester.tapAt(stage.topCenter + const Offset(0, 8));
    await tester.pumpAndSettle();
    expect(preview, findsNothing);
    expect(find.byTooltip("Make a photobook"), findsOneWidget);
    await _disposeAlbum(tester);
  });

  testWidgets("a video-only album shows the photobook cover and hint", (
    tester,
  ) async {
    final video = _file(4)..fileType = FileType.video;
    await tester.runAsync(() => FilesDB.instance.insertMultiple([video]));
    await _pumpAlbum(tester, _collection());
    await _expectCover(tester, video, count: 1);
    await tester.tap(find.byTooltip("Make a photobook"));
    await tester.pumpAndSettle();
    expect(find.text("Your favorite moments, in a book"), findsOneWidget);
    expect(find.text("Add photos to preview your photobook"), findsOneWidget);
    expect(find.text("Learn more"), findsOneWidget);
    expect(find.text("Make your book"), findsNothing);
    final illustratedCover = find.descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is BookBoard,
      ),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is HugeIcon && widget.icon == HugeIcons.strokeRoundedImage01,
      ),
    );
    expect(illustratedCover, findsOneWidget);
    await _disposeAlbum(tester);
  });

  testWidgets(
    "shows photobook actions only to internal users on unarchived albums",
    (tester) async {
      final file = _file(1);
      await tester.runAsync(() => FilesDB.instance.insertMultiple([file]));
      for (final collection in [
        _collection()
          ..mMdVersion = 1
          ..magicMetadata = CollectionMagicMetadata(
            visibility: archiveVisibility,
          ),
        _collection(ownerID: 2)
          ..sharedMmdVersion = 1
          ..sharedMagicMetadata = ShareeMagicMetadata(
            visibility: archiveVisibility,
          ),
      ]) {
        await _pumpAlbum(tester, collection);
        await _expectCover(tester, file, count: 1);
        expect(find.byTooltip("Make a photobook"), findsNothing);
        await _disposeAlbum(tester);
      }
      await _pumpAlbum(tester, _collection());
      await _expectCover(tester, file, count: 1);
      expect(find.byTooltip("Make a photobook"), findsOneWidget);
      await tester.tap(find.byTooltip("More"));
      await tester.pumpAndSettle();
      final labels = find.descendant(
        of: find.byType(BottomSheetComponent),
        matching: find.byType(Text),
      );
      expect(tester.widgetList<Text>(labels).last.data, "Make a photobook");
      final menuItem = find.text("Make a photobook");
      await tester.ensureVisible(menuItem);
      await tester.tap(menuItem);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(PreviewBook), findsOneWidget);
      await _disposeAlbum(tester);

      await localSettings.setInternalUserDisabled(true);
      addTearDown(() => localSettings.setInternalUserDisabled(false));
      await _pumpAlbum(tester, _collection());
      await _expectCover(tester, file, count: 1);
      expect(find.byTooltip("Slideshow"), findsOneWidget);
      expect(find.byTooltip("Make a photobook"), findsNothing);
      await tester.tap(find.byTooltip("More"));
      await tester.pumpAndSettle();
      expect(find.text("Guest view"), findsOneWidget);
      expect(find.text("Make a photobook"), findsNothing);
      await _disposeAlbum(tester);
    },
  );

  testWidgets("paints the pinned date flush with the album app bar", (
    tester,
  ) async {
    const pixelRatio = 2.8125;
    tester.view.devicePixelRatio = pixelRatio;
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.padding = const FakeViewPadding(top: 95, bottom: 135);
    addTearDown(tester.view.reset);
    final files = List.generate(100, (index) => _file(index + 1));
    await tester.runAsync(() => FilesDB.instance.insertMultiple(files));
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundaryKey,
        child: MaterialApp(
          theme: darkThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: CollectionPage(
            CollectionWithThumbnail(_collection(), files.last),
          ),
        ),
      ),
    );
    await _expectCover(tester, files.last, count: files.length);
    final pinned = tester.widget<PinnedGroupHeader>(
      find.byType(PinnedGroupHeader),
    );
    pinned.scrollController.jumpTo(pinned.scrollOffsetBase + 80);
    await tester.pumpAndSettle();
    final header = find.byWidgetPredicate(
      (widget) => widget is GroupHeaderWidget && widget.isPinnedHeader,
    );
    expect(header, findsOneWidget);
    final top = tester.getTopLeft(header).dy * pixelRatio;
    final background = GalleryAppBarWidget.backgroundColor(
      tester.element(header),
    );
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = (await tester.runAsync(
      () => boundary.toImage(pixelRatio: pixelRatio),
    ))!;
    addTearDown(image.dispose);
    final pixels = (await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!;
    final backgroundArgb = background.toARGB32();
    for (var y = top.floor() - 1; y <= top.ceil(); y++) {
      final offset = (y * image.width + 4) * 4;
      expect(
        pixels.buffer.asUint8List(offset, 3),
        [
          (backgroundArgb >> 16) & 0xff,
          (backgroundArgb >> 8) & 0xff,
          backgroundArgb & 0xff,
        ],
        reason:
            "The album/date boundary must hide the photos at physical row $y",
      );
    }
    await _disposeAlbum(tester);
  });

  for (final fileCount in [1, 30]) {
    testWidgets("anchors $fileCount photos through album cover collapse", (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final previousLayout = localSettings.getGalleryLayoutType();
      final previousGridSize = localSettings.getPhotoGridSize();
      addTearDown(() async {
        await localSettings.setGalleryLayoutType(previousLayout);
        await localSettings.setPhotoGridSize(previousGridSize);
      });
      await localSettings.setGalleryLayoutType(GalleryLayoutType.justified);
      await localSettings.setPhotoGridSize(5);
      final collection = _collection();
      final files = List.generate(
        fileCount,
        (index) => _file(index + 1)..pubMmdEncodedJson = '{"w":400,"h":600}',
      );
      await tester.runAsync(() async {
        await FilesDB.instance.insertMultiple(files);
        await CollectionsService.instance.getCover(collection);
      });
      await _pumpAlbum(tester, collection);
      await _expectCover(tester, files.last, count: fileCount);
      final boundaries = tester.state<GalleryBoundariesProviderState>(
        find.byType(GalleryBoundariesProvider),
      );
      final position = boundaries.scrollControllerNotifier.value!.position;
      final header = tester.widget<AlbumCoverAppBar>(
        find.byType(AlbumCoverAppBar),
      );
      final geometry = AlbumCoverAppBar.resolveGeometry(
        tester.element(find.byType(AlbumCoverAppBar)),
        collapsedHeight: header.collapsedHeight,
        bottomHeight: header.bottom?.preferredSize.height ?? 0,
      );
      if (fileCount == 1) {
        expect(
          position.maxScrollExtent,
          closeTo(geometry.collapseExtent, 0.01),
        );
      }
      for (final fraction in [0.0, 0.5, 1.0]) {
        final offset = geometry.collapseExtent * fraction;
        position.jumpTo(offset);
        await tester.pumpAndSettle();
        final tileRect = tester.getRect(find.byType(GalleryFileWidget).first);
        final viewport = tester.getRect(find.byType(CustomScrollView));
        final focalPoint = tileRect.intersect(viewport).center;
        final first = await tester.startGesture(
          focalPoint - const Offset(30, 0),
          pointer: 1,
        );
        final second = await tester.startGesture(
          focalPoint + const Offset(30, 0),
          pointer: 2,
        );
        await tester.pump();
        final overlayTile = find.byKey(
          const ValueKey(("gallery-grid-zoom-tile", 0)),
        );
        expect(overlayTile, findsOneWidget);
        expect(
          tester.getRect(overlayTile),
          rectMoreOrLessEquals(tileRect, epsilon: 0.01),
        );
        await second.up();
        await first.up();
        await tester.pumpAndSettle();
        expect(position.pixels, closeTo(offset, 0.01));
      }
      if (fileCount == 1) {
        position.jumpTo(0);
        await tester.pump();
        await tester.drag(
          find.byType(CustomScrollView),
          Offset(0, -geometry.collapseExtent * 1.5),
        );
        await tester.pumpAndSettle();
        expect(position.pixels, closeTo(geometry.collapseExtent, 0.01));
      }
      expect(tester.takeException(), isNull);
      await _disposeAlbum(tester);
    });
  }

  testWidgets("uses a pending local photo and excludes ignored photos", (
    tester,
  ) async {
    final collection = _collection();
    final files = List.generate(
      101,
      (index) => _file(index + 1, uploaded: false),
    );
    final cover = files[99];
    final ignored = files.last;
    await tester.runAsync(() async {
      await FilesDB.instance.insertMultiple(files);
      await IgnoredFilesService.instance.cacheAndInsert([
        IgnoredFile(
          ignored.localID,
          ignored.title,
          ignored.deviceFolder,
          "ignored",
        ),
      ]);
    });

    await _pumpAlbum(tester, collection);
    await _expectCover(tester, cover, count: 100);
    expect(find.text("1 JAN – 10 APR 2026"), findsOneWidget);
    await _disposeAlbum(tester);
  });

  testWidgets(
    "refreshes sorted covers and preserves an explicitly selected cover",
    (tester) async {
      final collection = _collection();
      final oldest = _file(1);
      final newest = _file(3);
      await tester.runAsync(() async {
        await FilesDB.instance.insertMultiple([oldest, newest]);
        expect(await CollectionsService.instance.getCover(collection), newest);
      });
      await _pumpAlbum(tester, collection);
      await _expectCover(tester, newest, count: 2);
      final selectedFiles = tester
          .widget<GalleryAppBarWidget>(find.byType(GalleryAppBarWidget))
          .selectedFiles;
      expect(find.byType(AlbumCoverActionButton), findsNWidgets(3));
      expect(find.byTooltip("Sort"), findsNothing);
      await tester.tap(find.byTooltip("More"));
      await tester.pumpAndSettle();
      expect(find.text("Newest first"), findsOneWidget);
      await tester.tap(find.text("Sort"));
      await tester.pumpAndSettle();
      expect(find.text("Sort photos"), findsOneWidget);
      await tester.tap(find.text("Newest first"));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheetComponent), findsNothing);
      selectedFiles.toggleSelection(newest);
      await tester.pumpAndSettle();
      expect(find.byType(AlbumCoverActionButton), findsNothing);
      expect(find.byTooltip("Sort"), findsNothing);
      final boundaries = tester.state<GalleryBoundariesProviderState>(
        find.byType(GalleryBoundariesProvider),
      );
      final gallery = tester.state<GalleryState>(find.byType(Gallery));
      final padding = gallery.scrollbarBottomPaddingNotifier;
      final minHeight = boundaries.selectionSheetMinHeightNotifier.value!;
      expect(padding.value, minHeight);
      final position = boundaries.scrollControllerNotifier.value!.position;
      final scrollExtent = position.maxScrollExtent;
      final sheetToggle = find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.bySemanticsLabel("More"),
      );
      var paddingUpdates = 0;
      void trackPadding() => paddingUpdates++;
      padding.addListener(trackPadding);
      await tester.tap(sheetToggle);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      final expandedBoundary = boundaries.bottomBoundaryNotifier.value!;
      expect(padding.value, minHeight);
      expect(position.maxScrollExtent, scrollExtent);
      await tester.tap(sheetToggle);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 100));
      expect(
        boundaries.bottomBoundaryNotifier.value!,
        greaterThan(expandedBoundary),
      );
      expect(paddingUpdates, 0);
      expect(padding.value, minHeight);
      expect(position.maxScrollExtent, scrollExtent);
      padding.removeListener(trackPadding);
      await tester.tap(find.byType(SelectAllButton));
      await tester.pumpAndSettle();
      expect(selectedFiles.files, containsAll([oldest, newest]));
      await tester.tap(find.byType(ActionBarWidget));
      await tester.pumpAndSettle();
      expect(selectedFiles.files, isEmpty);
      expect(
        padding.value,
        MediaQuery.paddingOf(tester.element(find.byType(Gallery))).bottom,
      );
      expect(find.byType(AlbumCoverActionButton), findsNWidgets(3));
      expect(find.byTooltip("Sort"), findsNothing);

      collection.pubMagicMetadata = CollectionPubMagicMetadata(asc: true);
      Bus.instance.fire(
        CollectionMetaEvent(collection.id, CollectionMetaEventType.sortChanged),
      );
      await _expectCover(tester, oldest, count: 2);
      expect(find.text("1–3 JAN 2026"), findsOneWidget);
      await tester.tap(find.byTooltip("More"));
      await tester.pumpAndSettle();
      expect(find.text("Oldest first"), findsOneWidget);
      Navigator.of(tester.element(find.byType(CollectionPage))).pop();
      await tester.pumpAndSettle();

      final middle = _file(2);
      await tester.runAsync(() => FilesDB.instance.insertMultiple([middle]));
      Bus.instance.fire(
        CollectionUpdatedEvent(collection.id, [middle], "added"),
      );
      await _expectCover(tester, oldest, count: 3);

      collection.pubMagicMetadata = CollectionPubMagicMetadata(
        asc: true,
        coverID: 3,
      );
      Bus.instance.fire(
        CollectionUpdatedEvent(collection.id, [], "cover_change"),
      );
      await _expectCover(tester, newest);

      collection.pubMagicMetadata = CollectionPubMagicMetadata(asc: true);
      Bus.instance.fire(
        CollectionUpdatedEvent(collection.id, [], "cover_change"),
      );
      await _expectCover(tester, oldest);

      await tester.runAsync(
        () => FilesDB.instance.deleteCollection(collection.id),
      );
      Bus.instance.fire(CollectionUpdatedEvent(collection.id, [], "removed"));
      await _expectCover(tester, null);
      await _disposeAlbum(tester);
    },
  );

  testWidgets(
    "filename sorting keeps date defaults and prefers an explicit cover",
    (tester) async {
      final oldest = _file(1)..title = "IMG10.jpg";
      final customCover = _file(2)..title = "IMG2.jpg";
      final newest = _file(3)..title = "IMG1.jpg";
      final collection = _collection()
        ..pubMagicMetadata = CollectionPubMagicMetadata(
          asc: true,
          sortBy: "fileName",
        );
      await tester.runAsync(() async {
        await FilesDB.instance.insertMultiple([oldest, customCover, newest]);
        expect(await CollectionsService.instance.getCover(collection), oldest);
      });
      await _pumpAlbum(tester, collection);
      await _expectCover(tester, oldest, count: 3, firstFile: newest);

      collection.pubMagicMetadata = CollectionPubMagicMetadata(
        asc: false,
        sortBy: "fileName",
      );
      Bus.instance.fire(
        CollectionMetaEvent(collection.id, CollectionMetaEventType.sortChanged),
      );
      await _expectCover(tester, newest, firstFile: oldest);
      await tester.runAsync(() async {
        expect(await CollectionsService.instance.getCover(collection), newest);
      });

      collection.pubMagicMetadata = CollectionPubMagicMetadata(
        asc: false,
        sortBy: "fileName",
        coverID: customCover.uploadedFileID,
      );
      Bus.instance.fire(
        CollectionUpdatedEvent(collection.id, [], "cover_change"),
      );
      await _expectCover(tester, customCover, firstFile: oldest);
      await tester.runAsync(() async {
        expect(
          await CollectionsService.instance.getCover(collection),
          customCover,
        );
      });
      await _disposeAlbum(tester);
    },
  );

  testWidgets("cover editor resets to the date default in a filename album", (
    tester,
  ) async {
    final oldest = _file(1)..title = "IMG10.jpg";
    final firstByName = _file(2)..title = "IMG1.jpg";
    final customCover = _file(3)..title = "IMG2.jpg";
    final collection = _collection()
      ..pubMagicMetadata = CollectionPubMagicMetadata(
        asc: true,
        sortBy: "fileName",
        coverID: customCover.uploadedFileID,
      );
    await tester.runAsync(
      () => FilesDB.instance.insertMultiple([oldest, firstByName, customCover]),
    );
    await _pumpAlbum(tester, collection);
    await _expectCover(tester, customCover, count: 3);

    int? savedCoverID;
    unawaited(
      showEditAlbumDetailsSheet(
        context: tester.element(find.byType(CollectionPage)),
        collection: collection,
        onSave: (update) async => savedCoverID = update.coverID,
      ),
    );
    await _expectEditorCover(tester, customCover);
    await tester.tap(find.byKey(const ValueKey("edit_album_cover")));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.tap(find.text("Reset to default"));
    await _expectEditorCover(tester, oldest);
    expect(savedCoverID, isNull);
    await tester.tap(find.byKey(const ValueKey("save_album_details")));
    await tester.pumpAndSettle();
    expect(savedCoverID, 0);
    await _disposeAlbum(tester);
  });

  testWidgets(
    "reuses capture dates across selection and refreshes date edits",
    (tester) async {
      final files = [_CountingFile(_file(1)), _CountingFile(_file(3))];
      final selectedFiles = SelectedFiles();
      final cover = _file(99);
      late StateSetter refresh;
      final galleryFiles = GalleryFilesState(
        child: StatefulBuilder(
          builder: (context, setState) {
            refresh = setState;
            final appBar = GalleryAppBarWidget.sliverConfig(
              GalleryType.ownedCollection,
              "Album",
              selectedFiles,
              collection: _collection(),
              cover: cover,
            );
            return Scaffold(
              body: CustomScrollView(slivers: [appBar.buildSliver(context)]),
            );
          },
        ),
      )..setGalleryFiles = files;
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          navigatorObservers: [AppNavigationService.instance.routeObserver],
          home: galleryFiles,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text("1–3 JAN 2026"), findsOneWidget);
      final reads = files.map((file) => file.creationTimeReads).toList();
      for (final file in [files.first, files.last, files.first, files.last]) {
        selectedFiles.toggleSelection(file);
        await tester.pumpAndSettle();
        expect(files.map((file) => file.creationTimeReads), reads);
      }
      files.setAll(0, files.reversed.toList());
      files.last.creationTime = DateTime(2026, 1, 5).microsecondsSinceEpoch;
      galleryFiles.setGalleryFiles = files;
      refresh(() {});
      await tester.pumpAndSettle();
      expect(find.text("3–5 JAN 2026"), findsOneWidget);
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      navigator
          .push(MaterialPageRoute<void>(builder: (_) => const Scaffold()))
          .ignore();
      await tester.pumpAndSettle();
      files.last.creationTime = DateTime(2026, 1, 7).microsecondsSinceEpoch;
      navigator.pop();
      await tester.pumpAndSettle();
      expect(find.text("3–7 JAN 2026"), findsOneWidget);
      await _disposeAlbum(tester);
      selectedFiles.dispose();
    },
  );

  testWidgets(
    "keeps custom-bottom header geometry and menu actions consistent",
    (tester) async {
      final selectedFiles = SelectedFiles();
      final collection = _collection()
        ..pubMagicMetadata = CollectionPubMagicMetadata(
          description: "Description",
        );
      final appBar = GalleryAppBarWidget.sliverConfig(
        GalleryType.ownedCollection,
        "Album",
        selectedFiles,
        collection: collection,
        cover: _file(1),
        bottom: const PreferredSize(
          preferredSize: Size.fromHeight(40),
          child: SizedBox(height: 40, child: Text("Custom bottom")),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Scaffold(
            body: Builder(
              builder: (context) =>
                  CustomScrollView(slivers: [appBar.buildSliver(context)]),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SliverAppBarComponent), findsOneWidget);
      expect(find.text("Custom bottom"), findsOneWidget);
      final geometry = appBar.resolveGeometry(
        tester.element(find.byType(GalleryAppBarWidget)),
      );
      final header = tester.widget<SliverPersistentHeader>(
        find.byType(SliverPersistentHeader),
      );
      expect(geometry.minExtent, header.delegate.minExtent);
      expect(geometry.maxExtent, header.delegate.maxExtent);
      final menu = tester.widget<EntePopupMenuButton<AlbumPopupAction>>(
        find.byType(EntePopupMenuButton<AlbumPopupAction>),
      );
      final options = await menu.optionsBuilder();
      expect(
        options.map((option) => option.value),
        containsAll([
          AlbumPopupAction.map,
          AlbumPopupAction.sort,
          AlbumPopupAction.albumSlideshow,
        ]),
      );
      final sortSelection = Future.sync(
        () => menu.onSelected(AlbumPopupAction.sort),
      );
      await tester.pumpAndSettle();
      expect(find.text("Sort photos"), findsOneWidget);
      await tester.tap(find.text("Newest first"));
      await tester.pumpAndSettle();
      await sortSelection;
      await _disposeAlbum(tester);
      selectedFiles.dispose();
    },
  );

  testWidgets("album selection controls align and fill the bottom safe area", (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 34);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: CollectionListPage([
          _collection(),
        ], sectionType: UISectionType.archivedCollections),
      ),
    );
    await tester.pumpAndSettle();
    final selected = tester
        .widget<AlbumSelectionOverlayBar>(find.byType(AlbumSelectionOverlayBar))
        .selectedAlbums;
    selected.select({_collection()});
    await tester.pumpAndSettle();
    final material = find.descendant(
      of: find.byType(SelectionActionSheet),
      matching: find.byType(Material),
    );
    expect(tester.getBottomRight(material).dy, 812);
    expect(
      tester.getTopLeft(find.byType(SelectAllAlbumsButton)).dx,
      tester.getTopLeft(material).dx + Spacing.sm,
    );
    await tester.tap(find.bySemanticsLabel(RegExp("Cancel,")));
    await tester.pumpAndSettle();
    expect(selected.albums, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets("anchors the selection sheet during interrupted resizing", (
    tester,
  ) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final file = _file(1);
    await tester.runAsync(() => FilesDB.instance.insertMultiple([file]));
    await _pumpAlbum(tester, _collection());
    await _expectCover(tester, file);
    final selectedFiles = tester
        .widget<FileSelectionOverlayBar>(find.byType(FileSelectionOverlayBar))
        .selectedFiles;
    selectedFiles.toggleSelection(file);
    await tester.pumpAndSettle();
    final sheet = find.byType(SelectionActionSheet);
    final material = find.descendant(
      of: sheet,
      matching: find.byType(Material),
    );
    final handle = find.descendant(
      of: sheet,
      matching: find.bySemanticsLabel("More"),
    );
    await tester.tap(handle);
    await tester.pumpAndSettle();
    await tester.tap(handle);
    await tester.pump();
    for (var frame = 0; frame < 24; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getBottomRight(material).dy, closeTo(812, 0.01));
      if (frame == 3) await tester.tap(handle);
    }
    selectedFiles.clearAll();
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(tester.takeException(), isNull);
    await _disposeAlbum(tester);
  });

  testWidgets(
    "animates the thumbnail into the header through reversal and cover changes",
    (tester) async {
      late StateSetter refreshAlbums;
      final collection = _collection();
      final oldest = _file(1);
      final newest = _file(2);
      ThumbnailInMemoryLruCache.clearCache(newest);
      ThumbnailInMemoryLruCache.put(
        newest,
        base64Decode(_onePixelPng),
        thumbnailSmallSize,
      );
      await tester.runAsync(() async {
        await FilesDB.instance.insertMultiple([oldest, newest]);
        expect(await CollectionsService.instance.getCover(collection), newest);
        await cachedThumbnailPath(
          newest,
        ).writeAsBytes(base64Decode(_onePixelPng));
      });
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData.copyWith(platform: TargetPlatform.iOS),
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: StatefulBuilder(
            builder: (context, setState) {
              refreshAlbums = setState;
              return Scaffold(
                body: Align(
                  alignment: Alignment.topLeft,
                  child: AlbumRowItemWidget(collection, 100),
                ),
              );
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      const heroTag = "collection_1";
      expect(
        tester.widgetList<Hero>(find.byType(Hero)).map((hero) => hero.tag),
        contains(heroTag),
      );

      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is Hero && widget.tag == heroTag,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      final pageFade = find
          .ancestor(
            of: find.byType(CollectionPage),
            matching: find.byType(FadeTransition),
          )
          .first;
      final opacity = tester.widget<FadeTransition>(pageFade).opacity.value;
      expect(opacity, inExclusiveRange(0, 1));
      final flightClip = find.ancestor(
        of: find.byType(RawImage),
        matching: find.byType(ClipSmoothRect),
      );
      final radius = tester.widget<ClipSmoothRect>(flightClip).radius.topLeft.x;
      expect(radius, inExclusiveRange(0, 20));
      Navigator.of(tester.element(find.byType(CollectionPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 30));
      expect(
        tester.widget<FadeTransition>(pageFade).opacity.value,
        lessThan(opacity),
      );
      expect(
        tester.widget<ClipSmoothRect>(flightClip).radius.topLeft.x,
        greaterThan(radius),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(
        find.byWidgetPredicate(
          (widget) => widget is Hero && widget.tag == heroTag,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 75));
      final headerHero = find.descendant(
        of: find.byType(AlbumCoverAppBar),
        matching: find.byType(Hero),
      );
      final provider = InheritedSearchFilterData.of(
        tester.element(headerHero),
      ).searchFilterDataProvider!;
      void refreshRecommendations() => provider.clearAndAddRecommendations([
        FaceFilter(
          personId: null,
          clusterId: "hero-cluster",
          faceName: "Person",
          faceFile: newest,
          occurrence: 2,
        ),
        for (var i = 0; i < 12; i++)
          CameraFilter(cameraModel: "Camera ${i % 10}", occurrence: 1),
      ]);
      var notifications = 0;
      provider.addListener(
        toRecommended: true,
        listener: () => notifications++,
      );
      refreshRecommendations();
      expect(notifications, 1);
      await tester.pump();
      final carousel = find.byType(AppBarFilterChips);
      final face = find.byType(PersonFaceWidget);
      final faceElement = tester.element(face);
      final coverImage = find.descendant(
        of: headerHero,
        matching: find.byType(Image, skipOffstage: false),
        skipOffstage: false,
      );
      final coverImageElement = tester.element(coverImage);
      expect(
        find.descendant(of: headerHero, matching: find.byType(Image)),
        findsNothing,
      );
      expect(
        find.descendant(of: flightClip, matching: carousel),
        findsOneWidget,
      );
      final carouselFade = find
          .descendant(of: carousel, matching: find.byType(FadeTransition))
          .first;
      expect(tester.widget<FadeTransition>(carouselFade).opacity.value, 0);
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        tester.widget<FadeTransition>(carouselFade).opacity.value,
        inExclusiveRange(0, 1),
      );
      final shuttleFade = find
          .ancestor(of: flightClip, matching: find.byType(FadeTransition))
          .first;
      expect(tester.widget<FadeTransition>(shuttleFade).opacity.value, 1);
      await tester.pumpAndSettle();
      expect(tester.element(coverImage), same(coverImageElement));
      expect(tester.element(face), same(faceElement));
      final beforeRefresh = notifications;
      refreshRecommendations();
      expect(notifications, beforeRefresh + 1);
      await tester.pumpAndSettle();
      expect(tester.element(face), same(faceElement));
      final carouselScroll = tester.state<ScrollableState>(
        find.descendant(of: carousel, matching: find.byType(Scrollable)),
      );
      carouselScroll.position.jumpTo(60);
      final galleryScroll = tester
          .state<GalleryBoundariesProviderState>(
            find.byType(GalleryBoundariesProvider),
          )
          .scrollControllerNotifier
          .value!;
      for (final offset in [galleryScroll.position.maxScrollExtent, 0.0]) {
        galleryScroll.jumpTo(offset);
        await tester.pump();
        expect(tester.element(face), same(faceElement));
        expect(carouselScroll.position.pixels, 60);
      }
      await _expectCover(tester, newest, count: 2);
      expect(
        find.descendant(
          of: find.byType(AlbumCoverAppBar),
          matching: find.byType(Image),
        ),
        findsOneWidget,
      );

      expect(tester.widget<Hero>(headerHero).tag, heroTag);

      collection.pubMagicMetadata = CollectionPubMagicMetadata(asc: true);
      Bus.instance.fire(
        CollectionMetaEvent(collection.id, CollectionMetaEventType.sortChanged),
      );
      await _expectCover(tester, oldest, count: 2);
      expect(tester.widget<Hero>(headerHero).tag, heroTag);
      Bus.instance.fire(
        CollectionUpdatedEvent(collection.id, [], "cover_change"),
      );
      await tester.pump();
      await tester.runAsync(() async {
        expect(await CollectionsService.instance.getCover(collection), oldest);
      });
      refreshAlbums(() {});
      await _expectCover(tester, oldest, count: 2);
      final albumHero = find.descendant(
        of: find.byType(AlbumRowItemWidget, skipOffstage: false),
        matching: find.byWidgetPredicate(
          (widget) => widget is Hero && widget.child is ClipSmoothRect,
          skipOffstage: false,
        ),
        skipOffstage: false,
      );
      expect(tester.widget<Hero>(albumHero).tag, heroTag);

      await tester.timedDragFrom(
        const Offset(1, 300),
        const Offset(80, 0),
        const Duration(seconds: 1),
      );
      await tester.pumpAndSettle();
      expect(tester.element(face), same(faceElement));
      expect(carouselScroll.position.pixels, 60);
      Navigator.of(tester.element(find.byType(CollectionPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      expect(
        find.descendant(of: flightClip, matching: carousel),
        findsOneWidget,
      );
      expect(tester.element(face), same(faceElement));
      expect(
        tester.widget<ClipSmoothRect>(flightClip).radius.topLeft.x,
        inExclusiveRange(0, 20),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlbumRowItemWidget), findsOneWidget);
      expect(tester.takeException(), isNull);
      await _disposeAlbum(tester);
    },
  );
  testWidgets(
    "retries failed faces on refresh without reloading loaded faces",
    (tester) async {
      EntePhotosRust.dispose();
      EntePhotosRust.initMock(api: _FakePhotosRustApi());
      Future<void> cacheFace(String cluster, int id) async {
        final face = FaceWithoutEmbedding(
          "${id}_0_0_0_0",
          id,
          0.0,
          Detection.empty(),
          0.0,
        );
        await cachedFaceCropPath(
          face.faceID,
          false,
        ).writeAsBytes(base64Decode(_onePixelPng));
        await getCachedFaceCrops(
          _file(id),
          [face],
          personOrClusterID: cluster,
          useTempCache: false,
        );
      }

      await tester.runAsync(() => cacheFace("loaded-cluster", 901));
      final provider = SearchFilterDataProvider(
        initialGalleryFilter: CameraFilter(
          cameraModel: "initial",
          occurrence: 100,
        ),
      );
      addTearDown(provider.dispose);
      void refresh([String missing = "failed-cluster"]) =>
          provider.clearAndAddRecommendations([
            for (final cluster in ["loaded-cluster", missing])
              FaceFilter(
                personId: cluster == "pending-person" ? cluster : null,
                clusterId: cluster == "pending-person" ? null : cluster,
                faceName: null,
                faceFile: null,
                occurrence: 1,
              ),
          ]);
      refresh();
      await tester.pumpWidget(
        MaterialApp(
          theme: lightThemeData,
          localizationsDelegates: StringsLocalizations.localizationsDelegates,
          supportedLocales: StringsLocalizations.supportedLocales,
          home: Scaffold(
            body: InheritedSearchFilterData(
              searchFilterDataProvider: provider,
              child: const AppBarFilterChips(animateRecommendations: true),
            ),
          ),
        ),
      );
      Finder face(String cluster) => find.byWidgetPredicate(
        (widget) =>
            widget is PersonFaceWidget &&
            (widget.clusterID == cluster || widget.personId == cluster),
      );
      Future<Uint8List?>? future(String cluster) => tester
          .widget<FutureBuilder<Uint8List?>>(
            find.descendant(
              of: face(cluster),
              matching: find.byType(FutureBuilder<Uint8List?>),
            ),
          )
          .future;
      Future<void> settleFaces(int imageCount) async {
        await tester.runAsync(() async {
          for (var i = 0; i < 100; i++) {
            await tester.pump();
            final images = tester.widgetList<RawImage>(find.byType(RawImage));
            if (find.byType(EnteLoadingWidget).evaluate().isEmpty &&
                images.length == imageCount &&
                images.every((image) => image.image != null)) {
              return;
            }
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        expect(find.byType(EnteLoadingWidget), findsNothing);
        expect(find.byType(RawImage), findsNWidgets(imageCount));
      }

      await settleFaces(1);
      final loadedElement = tester.element(face("loaded-cluster"));
      final loadedFuture = future("loaded-cluster");
      final failedFuture = future("failed-cluster");
      final loadedImage = tester.widget<RawImage>(find.byType(RawImage)).image;
      await tester.runAsync(() => cacheFace("failed-cluster", 902));
      refresh();
      await tester.pump();
      expect(tester.element(face("loaded-cluster")), same(loadedElement));
      expect(future("loaded-cluster"), same(loadedFuture));
      expect(future("failed-cluster"), isNot(same(failedFuture)));
      expect(
        tester
            .widget<RawImage>(
              find.descendant(
                of: face("loaded-cluster"),
                matching: find.byType(RawImage),
              ),
            )
            .image,
        same(loadedImage),
      );
      await settleFaces(2);
      final recoveredFuture = future("failed-cluster");
      refresh();
      await tester.pump();
      expect(future("loaded-cluster"), same(loadedFuture));
      expect(future("failed-cluster"), same(recoveredFuture));
      expect(
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity,
        1,
      );
      final entities = _PendingEntityService();
      PersonService.init(
        entities,
        MLDataDB.instance,
        await SharedPreferences.getInstance(),
      );
      refresh("pending-person");
      await tester.pump();
      final pendingFuture = future("pending-person");
      expect(entities.lookups, 1);
      await tester.runAsync(() => cacheFace("pending-person", 903));
      for (var i = 0; i < 3; i++) {
        refresh("pending-person");
        await tester.pump();
        expect(future("pending-person"), same(pendingFuture));
        expect(future("loaded-cluster"), same(loadedFuture));
        expect(entities.lookups, 1);
      }
      entities.firstLookup.complete(null);
      await settleFaces(2);
      expect(entities.lookups, 2);
      expect(tester.element(face("loaded-cluster")), same(loadedElement));
      refresh("pending-person");
      await tester.pump();
      expect(entities.lookups, 2);
      await _disposeAlbum(tester);
    },
  );
}

Collection _collection({int ownerID = 1}) => Collection(
  1,
  User(id: ownerID, email: "a@b.c"),
  "",
  null,
  "Album",
  null,
  null,
  CollectionType.album,
  CollectionAttributes(),
  [],
  [],
  0,
);

EnteFile _file(int id, {bool uploaded = true}) {
  final file = EnteFile()
    ..generatedID = id
    ..uploadedFileID = uploaded ? id : null
    ..ownerID = 1
    ..collectionID = 1
    ..localID = "local-$id"
    ..title = "$id.jpg"
    ..deviceFolder = "Camera"
    ..fileType = FileType.image
    ..creationTime = DateTime(2026, 1, id).microsecondsSinceEpoch
    ..modificationTime = DateTime(2026, 1, id).microsecondsSinceEpoch;
  final bytes = base64Decode(_onePixelPng);
  ThumbnailInMemoryLruCache.put(file, bytes, thumbnailSmallSize);
  ThumbnailInMemoryLruCache.put(file, bytes, thumbnailLargeSize);
  return file;
}

Future<void> _pumpAlbum(WidgetTester tester, Collection collection) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      home: CollectionPage(CollectionWithThumbnail(collection, null)),
    ),
  );
}

Future<void> _expectCover(
  WidgetTester tester,
  EnteFile? file, {
  int? count,
  EnteFile? firstFile,
}) async {
  await tester.runAsync(() async {
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      final covers = tester.widgetList<AlbumCoverAppBar>(
        find.byType(AlbumCoverAppBar),
      );
      final hasExpectedCover = file == null
          ? covers.isEmpty
          : covers.singleOrNull?.cover == file;
      final galleryFiles = tester
          .widget<GalleryFilesState>(find.byType(GalleryFilesState))
          .galleryFilesOrNull;
      final hasExpectedCount = count == null || galleryFiles?.length == count;
      final hasExpectedFirstFile =
          firstFile == null || galleryFiles?.firstOrNull == firstFile;
      if (hasExpectedCover && hasExpectedCount && hasExpectedFirstFile) {
        await tester.pump(const Duration(seconds: 1));
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  final covers = tester.widgetList<AlbumCoverAppBar>(
    find.byType(AlbumCoverAppBar),
  );
  expect(covers.map((cover) => cover.cover), file == null ? isEmpty : [file]);
  if (count != null) {
    expect(
      tester
          .widget<GalleryFilesState>(find.byType(GalleryFilesState))
          .galleryFilesOrNull
          ?.length,
      count,
    );
  }
  if (firstFile != null) {
    expect(
      tester
          .widget<GalleryFilesState>(find.byType(GalleryFilesState))
          .galleryFiles
          .firstOrNull,
      firstFile,
    );
  }
  expect(tester.takeException(), isNull);
}

Future<void> _expectEditorCover(WidgetTester tester, EnteFile file) async {
  final thumbnail = find.descendant(
    of: find.byType(EditAlbumDetailsSheet),
    matching: find.byType(ThumbnailWidget),
  );
  await tester.runAsync(() async {
    for (var i = 0; i < 100; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      if (tester.widgetList<ThumbnailWidget>(thumbnail).singleOrNull?.file ==
          file) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  });
  expect(tester.widget<ThumbnailWidget>(thumbnail).file, file);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Future<void> _disposeAlbum(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 1));
}

class _CountingFile extends EnteFile {
  _CountingFile(super.file) : super.from();

  int creationTimeReads = 0;

  @override
  int? get creationTime {
    creationTimeReads++;
    return super.creationTime;
  }
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}

const _onePixelPng =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==";

class _LocalTimeRustApi extends Fake implements EntePhotosRustApi {
  @override
  Future<List<List<PhotobookSlot>>> crateApiPhotobookApiPhotobookPreview({
    required List<PhotobookFile> files,
  }) async => [
    [
      PhotobookSlot(
        fileId: files.single.id,
        x: 0,
        y: 0,
        width: 100,
        height: 100,
      ),
    ],
    [],
  ];

  @override
  int crateApiMetadataApiPhotoLocalTime({
    required int creationTime,
    String? localDateTime,
    required int utcOffsetSeconds,
  }) => creationTime + utcOffsetSeconds * Duration.microsecondsPerSecond;
}

class _FakePhotosRustApi extends _LocalTimeRustApi {
  @override
  Future<MlStore> crateApiMlDbApiMlStoreOpen({
    required String path,
    required VectorPrecision precision,
  }) async => _FakeMlStore();
}

class _FakeMlStore extends Fake implements MlStore {
  final _cachedFaceIDs = <String, String>{};

  @override
  Future<void> putFaceIdCachedForPersonOrCluster({
    required String personOrClusterId,
    required String faceId,
  }) async {
    _cachedFaceIDs[personOrClusterId] = faceId;
  }

  @override
  Future<String?> getFaceIdUsedForPersonOrCluster({
    required String personOrClusterId,
  }) async => _cachedFaceIDs[personOrClusterId];

  @override
  Future<void> removeFaceIdCachedForPersonOrCluster({
    required String personOrClusterId,
  }) async {
    _cachedFaceIDs.remove(personOrClusterId);
  }

  @override
  Future<List<String>> getFaceIdsForClusterOrderedByScore({
    required String clusterId,
    required PlatformInt64 limit,
  }) async => const [];

  @override
  Future<List<String>> getFaceIdsForCluster({
    required String clusterId,
  }) async => const [];
}

class _PendingEntityService extends Fake implements EntityService {
  final firstLookup = Completer<LocalEntityData?>();
  int lookups = 0;

  @override
  int lastSyncTime(EntityType type) => 0;

  @override
  Future<LocalEntityData?> getEntity(EntityType type, String id) async {
    if (++lookups == 1) return firstLookup.future;
    return LocalEntityData(
      id: id,
      type: type,
      data: jsonEncode(PersonData(name: "Person").toJson()),
      ownerID: 1,
      updatedAt: 1,
    );
  }
}
