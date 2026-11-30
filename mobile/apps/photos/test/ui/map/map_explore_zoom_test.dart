import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter_map/flutter_map.dart";
import "package:flutter_test/flutter_test.dart";
import "package:latlong2/latlong.dart";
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
  testWidgets("dragging opens the ruler and zooms", (tester) async {
    final controller = await _pumpMap(tester);
    final control = find.byType(MapExploreZoom);
    expect(tester.getSize(control), const Size(48, 136));
    final gesture = await tester.startGesture(tester.getCenter(control));
    await tester.pump();
    expect(tester.getSize(control), const Size(48, 184));
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump();
    expect(controller.camera.zoom, closeTo(12.8, 0.01));
    await gesture.moveBy(const Offset(0, -500));
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(controller.camera.zoom, closeTo(14.2, 0.01));
    await gesture.moveBy(const Offset(0, 500));
    await gesture.up();
    await tester.pump();
    expect(controller.camera.zoom, 2.8);
    expect(controller.camera.center, _center);
    expect(tester.getSize(control), const Size(48, 136));
  });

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
    expect(controller.camera.center, isNot(_center));
  });

  testWidgets("a short viewport keeps a shorter working control", (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 150);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = await _pumpMap(tester);
    final control = find.byType(MapExploreZoom);
    expect(tester.getSize(control), const Size(48, 88));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byTooltip("Zoom in")),
    );
    await tester.pump();
    expect(tester.getSize(control), const Size(48, 128));
    await gesture.up();
    await tester.pump();
    expect(controller.camera.zoom, 10);
    expect(tester.getSize(control), const Size(48, 88));
    tester.view.physicalSize = const Size(400, 80);
    await tester.pump();
    expect(find.byTooltip("Zoom in"), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
