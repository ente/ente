import "dart:io";

import "package:ente_strings/ente_strings.dart";
import "package:flutter/material.dart";
import "package:flutter/services.dart";
import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/core/configuration.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/ui/map/map_pull_up_gallery.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp("map_sheet_test_");
    const paths = MethodChannel("plugins.flutter.io/path_provider");
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await directory.delete(recursive: true);
    });
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    await Configuration.instance.init(await SharedPreferences.getInstance());
  });

  testWidgets("the collapsed gallery can be dragged", (tester) async {
    final controller = DraggableScrollableController();
    final selected = SelectedFiles();
    final visible = ValueNotifier<List<EnteFile>?>([]);
    addTearDown(controller.dispose);
    addTearDown(selected.dispose);
    addTearDown(visible.dispose);
    const minimum = 44 / 600;
    var toggles = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: lightThemeData,
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MapPullUpGallery(
              visibleImages: visible,
              bottomUnsafeArea: 0,
              controller: controller,
              headerHeight: 28,
              header: GestureDetector(
                onTap: () => toggles++,
                child: const SizedBox(height: 28, child: Text("0 photos")),
              ),
              selectedFiles: selected,
              minExtent: minimum,
              snapExtent: 0.4,
              openExtent: 0.65,
              maxExtent: 0.65,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final handle = find.text("0 photos");
    expect(controller.size, minimum);
    await tester.tap(handle);
    expect(toggles, 1);
    await tester.drag(handle, const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(controller.size, greaterThan(minimum));
    expect(find.text("No photos found here"), findsOneWidget);
    await tester.drag(handle, const Offset(0, 400));
    await tester.pumpAndSettle();
    expect(controller.size, closeTo(minimum, 0.0001));
  });
}
