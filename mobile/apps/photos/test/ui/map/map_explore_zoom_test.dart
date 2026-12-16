import "package:ente_strings/ente_strings.dart";
import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:latlong2/latlong.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/ui/map/map_controls.dart";

const _center = LatLng(35, 24);

Future<MapController> _pumpMap(
  WidgetTester tester, {
  LatLng? focus,
  VoidCallback? onMapGesture,
}) async {
  final controller = MapController();
  await tester.pumpWidget(
    MaterialApp(
      theme: lightThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      home: Builder(
        builder: (context) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: const TextScaler.linear(2.5),
            disableAnimations: true,
          ),
          child: Scaffold(
            body: Stack(
              children: [
                FlutterMap(
                  mapController: controller,
                  options: const MapOptions(
                    initialCenter: _center,
                    initialZoom: 9,
                    minZoom: 2.8,
                    maxZoom: 18,
                  ),
                  children: const [],
                ),
                Align(
                  alignment: Alignment.bottomCenter,
                  child: MapExploreZoom(
                    controller: controller,
                    minZoom: 2.8,
                    maxZoom: 18,
                    focus: focus == null ? null : () => focus,
                    onMapGesture: onMapGesture,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  testWidgets("zoom steps respect both limits", (tester) async {
    var gestures = 0;
    final controller = await _pumpMap(tester, onMapGesture: () => gestures++);
    final plus = find.byTooltip("Zoom in");
    final minus = find.byTooltip("Zoom out");
    await tester.tap(plus);
    await tester.pumpAndSettle();
    expect(controller.camera.zoom, 10);
    await tester.tap(minus);
    await tester.pumpAndSettle();
    expect(controller.camera.zoom, 9);
    for (final entry in [(17.7, plus, 18.0), (3.0, minus, 2.8)]) {
      controller.move(_center, entry.$1);
      await tester.pumpAndSettle();
      await tester.tap(entry.$2);
      await tester.pumpAndSettle();
      await tester.tap(entry.$2, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(controller.camera.zoom, entry.$3);
    }
    expect(gestures, 4);
    expect(controller.camera.center, _center);

    await tester.binding.setSurfaceSize(const Size(1920, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    controller.move(_center, 3.5);
    await tester.pumpAndSettle();
    await tester.tap(minus);
    await tester.pumpAndSettle();
    expect(controller.camera.zoom, controller.camera.crs.zoom(1921));
  });

  testWidgets("zooming keeps the focused pin in place", (tester) async {
    const pin = LatLng(35.3, 24.6);
    final controller = await _pumpMap(tester, focus: pin);
    final before = controller.camera.latLngToScreenOffset(pin);
    await tester.tap(find.byTooltip("Zoom in"));
    await tester.pumpAndSettle();
    expect(controller.camera.zoom, 10);
    final after = controller.camera.latLngToScreenOffset(pin);
    expect((after - before).distance, lessThan(0.5));
  });
}
