import 'dart:collection';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_base/models/database.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/lock.dart';
import '../helpers/rust.dart';

void main() {
  group('configuration logout', _tests, skip: rustTestSkipReason);
}

void _tests() {
  setUpAll(initializeTestRust);
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('auth_offline_lock_');
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await root.delete(recursive: true);
    });
  });

  test('offline PIN lock survives sign-in and reinitialization', () async {
    SharedPreferences.setMockInitialValues({
      Configuration.hasOptedForOfflineModeKey: true,
    });
    FlutterSecureStorage.setMockInitialValues({
      Configuration.offlineAuthSecretKey: 'offline-key',
      'ls_pin': testPinHash,
      'ls_salt': testLockSalt,
    });
    final config = Configuration.instance;
    final lock = LockScreenSettings.instance;

    Future<void> expectPinLockPreserved() async {
      expect(await lock.shouldShowLockScreen(), true);
      expect(lock.lockMethod, LockMethod.pin);
    }

    await config.init([]);
    await lock.init(config);
    expect(config.isLoggedIn(), false);
    await expectPinLockPreserved();

    await config.setKey('account-key');
    await config.setToken('token');
    expect(config.hasConfiguredAccount(), true);
    await expectPinLockPreserved();

    await config.init([]);
    await lock.init(config);
    expect(config.hasConfiguredAccount(), true);
    await expectPinLockPreserved();

    await config.logout();
    expect(await lock.shouldShowLockScreen(), false);
  });
  test(
    'failed lock deletion still signs out and retries for the next account',
    () async {
      SharedPreferences.setMockInitialValues({});
      final values = _LockStorage();
      FlutterSecureStorage.setMockInitialValues(values);
      final db = _Database();
      final config = Configuration.instance;
      final lock = LockScreenSettings.instance;
      await config.init([db]);
      await config.setKey('old-key');
      await config.setToken('old-token');
      await lock.init(config);
      await lock.shouldShowLockScreen();
      await lock.useDeviceLock();

      values.rejectLockDelete = true;
      await config.logout();
      expect(config.isLoggedIn(), isFalse);
      expect(db.cleared, isTrue);
      expect(config.getKey(), isNull);
      expect(values.containsKey(LockScreenSettings.configKey), isTrue);
      expect(lock.getIsAppLockSet(), isFalse);

      await config.setKey('new-key');
      await config.setToken('new-token');
      await expectLater(lock.useDeviceLock(), throwsStateError);
      await lock.init(config);
      await expectLater(lock.shouldShowLockScreen(), throwsStateError);
      values.rejectLockDelete = false;
      expect(await lock.shouldShowLockScreen(), isFalse);
      expect(values.containsKey(LockScreenSettings.configKey), isFalse);
      await lock.useDeviceLock();
      await lock.init(config);
      expect(await lock.shouldShowLockScreen(), isTrue);
    },
  );
}

class _LockStorage extends MapView<String, String> {
  _LockStorage() : super({});
  bool rejectLockDelete = false;

  @override
  String? remove(Object? key) {
    if (rejectLockDelete && key == LockScreenSettings.configKey) {
      throw StateError('Could not delete lock config');
    }
    return super.remove(key);
  }
}

class _Database implements EnteBaseDatabase {
  bool cleared = false;

  @override
  Future<void> clearTable() async => cleared = true;
}
