import "package:ente_strings/ente_strings.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/errors.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/home/header_error_widget.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  const photoManagerChannel = MethodChannel("com.fluttercandies/photo_manager");
  const permissionHandlerChannel = MethodChannel(
    "flutter.baseflow.com/permissions/methods",
  );

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ServiceLocator.instance.prefs = await SharedPreferences.getInstance();
  });

  setUp(() async {
    await ServiceLocator.instance.prefs.clear();
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(photoManagerChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(permissionHandlerChannel, null);
  });

  void mockPermissions({
    required Future<Object?> Function() onRequestPhotos,
    int mediaLocationStatus = 1,
    VoidCallback? onOpenAppSettings,
  }) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(photoManagerChannel, (call) async {
      if (call.method == "requestPermissionExtend") {
        return onRequestPhotos();
      }
      return null;
    });
    messenger.setMockMethodCallHandler(permissionHandlerChannel, (call) async {
      if (call.method == "checkPermissionStatus") {
        return mediaLocationStatus;
      }
      if (call.method == "openAppSettings") {
        onOpenAppSettings?.call();
        return true;
      }
      return null;
    });
  }

  Future<void> show(WidgetTester tester, Error? error) => tester.pumpWidget(
    MaterialApp(
      theme: darkThemeData,
      localizationsDelegates: StringsLocalizations.localizationsDelegates,
      supportedLocales: StringsLocalizations.supportedLocales,
      locale: const Locale("en"),
      home: Scaffold(body: HeaderErrorWidget(error: error)),
    ),
  );

  testWidgets("grants and saves full access when authorized with location", (
    tester,
  ) async {
    var openSettingsCalls = 0;
    mockPermissions(
      onRequestPhotos: () async => PermissionState.authorized.index,
      onOpenAppSettings: () => openSettingsCalls++,
    );

    await show(tester, NoMediaLocationAccessError());

    expect(find.text("Allow full photo access"), findsOneWidget);
    expect(
      find.text(
        "Backup is paused. Choose “Allow all” under Photos and videos permissions to resume.",
      ),
      findsOneWidget,
    );

    await tester.tap(find.text("Allow full photo access"));
    await tester.pump();

    expect(permissionService.hasGrantedFullPermission(), isTrue);
    expect(openSettingsCalls, 0);
  });

  testWidgets("opens settings when photo access is only limited", (
    tester,
  ) async {
    var openSettingsCalls = 0;
    mockPermissions(
      onRequestPhotos: () async => PermissionState.limited.index,
      onOpenAppSettings: () => openSettingsCalls++,
    );

    await show(tester, NoMediaLocationAccessError());

    await tester.tap(find.text("Allow full photo access"));
    await tester.pump();

    expect(permissionService.hasGrantedFullPermission(), isFalse);
    expect(openSettingsCalls, 1);
  });

  testWidgets("falls back to settings and stays tappable when request throws", (
    tester,
  ) async {
    var requestCalls = 0;
    var openSettingsCalls = 0;
    mockPermissions(
      onRequestPhotos: () async {
        requestCalls++;
        throw PlatformException(code: "ERROR_ALREADY_REQUESTING_PERMISSIONS");
      },
      onOpenAppSettings: () => openSettingsCalls++,
    );

    await show(tester, NoMediaLocationAccessError());

    await tester.tap(find.text("Allow full photo access"));
    await tester.pump();
    await tester.tap(find.text("Allow full photo access"));
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(requestCalls, 2);
    expect(openSettingsCalls, 2);
    expect(permissionService.hasGrantedFullPermission(), isFalse);
  });

  testWidgets("falls back to generic backup failed banner when error is null", (
    tester,
  ) async {
    await show(tester, null);

    expect(find.text("Backup failed"), findsOneWidget);
  });
}
