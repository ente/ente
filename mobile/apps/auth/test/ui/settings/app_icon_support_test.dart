import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/ui/settings/app_icon_selection_screen.dart';
import 'package:ente_auth/ui/settings/search/settings_search_registry.dart';
import 'package:ente_strings/ente_strings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final root = await Directory.systemTemp.createTemp('auth_icon_support_');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await root.delete(recursive: true);
    });

    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Ente Auth',
      packageName: 'io.ente.auth',
      version: '4.4.28',
      buildNumber: '1007',
      buildSignature: '',
    );
    await Configuration.instance.init([]);
  });

  tearDown(() {
    AppIconSupport.resetForTesting();
  });

  testWidgets('SettingsSearchRegistry hides app icon when unsupported', (
    tester,
  ) async {
    late BuildContext capturedContext;
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        supportedLocales: StringsLocalizations.supportedLocales,
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final appIconTitle = capturedContext.strings.appIcon;

    AppIconSupport.resetForTesting(isSupported: false);
    final unsupportedItems = SettingsSearchRegistry.getSearchableItems(
      capturedContext,
      onSignIn: (_) {},
      onLogout: (_) {},
    );
    expect(unsupportedItems.any((item) => item.title == appIconTitle), isFalse);

    AppIconSupport.resetForTesting(isSupported: true);
    final supportedItems = SettingsSearchRegistry.getSearchableItems(
      capturedContext,
      onSignIn: (_) {},
      onLogout: (_) {},
    );
    expect(supportedItems.any((item) => item.title == appIconTitle), isTrue);
  });
}
