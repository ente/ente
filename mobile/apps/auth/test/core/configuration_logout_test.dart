import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('offline PIN lock survives sign-in and reinitialization', () async {
    final root = await Directory.systemTemp.createTemp('auth_offline_lock_');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await root.delete(recursive: true);
    });

    SharedPreferences.setMockInitialValues({
      Configuration.hasOptedForOfflineModeKey: true,
    });
    FlutterSecureStorage.setMockInitialValues({
      Configuration.offlineAuthSecretKey: 'offline-key',
      'ls_pin': 'pin-hash',
      'ls_salt': 'c2FsdA==',
    });
    final config = Configuration.instance;
    final lock = LockScreenSettings.instance;

    Future<void> expectPinLockPreserved() async {
      expect(await lock.shouldShowLockScreen(), true);
      expect(lock.lockMethod, LockMethod.pin);
    }

    await config.init([]);
    await lock.init(config, hasOptedForOfflineMode: true);
    expect(config.isLoggedIn(), false);
    await expectPinLockPreserved();

    await config.setKey('account-key');
    await config.setToken('token');
    expect(config.hasConfiguredAccount(), true);
    await expectPinLockPreserved();

    await config.init([]);
    await lock.init(
      config,
      hasOptedForOfflineMode: config.hasOptedForOfflineMode(),
    );
    expect(config.hasConfiguredAccount(), true);
    await expectPinLockPreserved();

    await config.logout();
    expect(await lock.shouldShowLockScreen(), false);
  });
}
