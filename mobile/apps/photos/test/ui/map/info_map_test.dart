import "package:ente_strings/ente_strings.dart";
import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photo_manager/photo_manager.dart" show AssetEntity, AssetType;
import "package:photos/app_mode.dart";
import "package:photos/core/cache/thumbnail_in_memory_cache.dart";
import "package:photos/core/constants.dart" show thumbnailSmallSize;
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/location/location.dart";
import "package:photos/service_locator.dart";
import "package:photos/settings/local_settings.dart";
import "package:photos/ui/map/photo_map_marker.dart";
import "package:photos/ui/viewer/file_details/location_tags_widget.dart";
import "package:shared_preferences/shared_preferences.dart";

class _LocalVideo extends EnteFile {
  @override
  Future<AssetEntity?> get getAsset async => AssetEntity(
    id: localID!,
    typeInt: AssetType.video.index,
    width: 640,
    height: 480,
    duration: 80,
  );
}

void main() {
  testWidgets("enabling maps shows the local video's location and duration", (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.localSettings = LocalSettings(
      await SharedPreferences.getInstance(),
    );
    await localSettings.setAppMode(AppMode.localGallery);
    await setMapEnabled(false);
    final file = _LocalVideo()
      ..localID = "video"
      ..fileType = FileType.video
      ..location = const Location(latitude: -16.8, longitude: 179.999);
    ThumbnailInMemoryLruCache.put(
      file,
      TileProvider.transparentImage,
      thumbnailSmallSize,
    );
    addTearDown(() => ThumbnailInMemoryLruCache.clearCache(file));

    await tester.pumpWidget(
      MaterialApp(
        theme: darkThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: TickerMode(
              enabled: false,
              child: SizedBox(width: 320, child: InfoMap(file)),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(PhotoMapMarker), findsNothing);
    await tester.tap(find.text("Enable maps"));
    await tester.pumpAndSettle();

    final pin = find.byType(PhotoMapMarker);
    final camera = MapCamera.of(tester.element(pin));
    final point = camera.latLngToScreenOffset(const LatLng(-16.8, 179.999));
    expect(camera.zoom, 12);
    expect(point.dx, closeTo(160, 0.01));
    expect(point.dy, closeTo(82, 0.01));
    final fade = find.descendant(of: pin, matching: find.byType(Opacity));
    expect(tester.widget<Opacity>(fade.first).opacity, 1);
    expect(find.text("1:20"), findsOneWidget);
    expect(find.byType(Hero), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 20));
  });
}
