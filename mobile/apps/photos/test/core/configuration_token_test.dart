import 'dart:convert';
import 'dart:io';

import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/app_mode.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/settings/local_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const paths = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() async {
    final root = await Directory.systemTemp.createTemp('photos_token_');
    messenger.setMockMethodCallHandler(paths, (_) async => root.path);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(paths, null);
      await root.delete(recursive: true);
    });
  });

  test('keeps the session while secure storage is unavailable', () async {
    const secureStorage = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final secureValues = {
      Configuration.tokenKey: 'token',
      Configuration.keyKey: 'a2V5',
      LockScreenSettings.configKey: jsonEncode({
        'v': 1,
        'method': 'device',
        'autoLockMs': 5000,
      }),
    };
    var isAvailable = false;
    final changes = <String>[];
    messenger.setMockMethodCallHandler(secureStorage, (call) async {
      if (call.method != 'read') {
        changes.add(call.method);
        return null;
      }
      if (!isAvailable &&
          (call.arguments as Map)['key'] == Configuration.tokenKey) {
        throw PlatformException(code: 'unavailable');
      }
      return secureValues[(call.arguments as Map)['key']];
    });
    addTearDown(() => messenger.setMockMethodCallHandler(secureStorage, null));
    SharedPreferences.setMockInitialValues({
      Configuration.hasSecureTokenKey: true,
      Configuration.userIDKey: 1,
    });
    final preferences = await SharedPreferences.getInstance();
    final config = Configuration.instance;

    await config.init(preferences);

    expect(preferences.getBool(Configuration.hasSecureTokenKey), true);
    expect(config.isLoggedIn(), isTrue);
    final lock = LockScreenSettings.instance;
    await lock.init(config);
    expect(await lock.shouldShowLockScreen(), isTrue);
    expect(changes, isEmpty);

    isAvailable = true;
    await config.init(preferences);

    expect(config.getToken(), 'token');
    expect(changes, isEmpty);
  });

  test(
    'local gallery keeps its migrated device lock across two launches',
    () async {
      final values = <String, String>{};
      FlutterSecureStorage.setMockInitialValues(values);
      SharedPreferences.setMockInitialValues({'should_show_lock_screen': true});
      final preferences = await SharedPreferences.getInstance();
      final lock = LockScreenSettings.instance;
      final config = Configuration.instance;
      await LocalSettings(preferences).setAppMode(AppMode.localGallery);
      for (var launch = 0; launch < 2; launch++) {
        await config.init(preferences);
        await lock.init(
          config,
          hasOptedForOfflineMode: LocalSettings(preferences).isLocalGalleryMode,
        );
        expect(await lock.shouldShowLockScreen(), isTrue);
        expect(lock.lockMethod, LockMethod.device);
        expect(preferences.containsKey('should_show_lock_screen'), isFalse);
      }
    },
  );

  test('moves a plaintext token into secure storage', () async {
    SharedPreferences.setMockInitialValues({Configuration.tokenKey: 'token'});
    final secureValues = {
      Configuration.keyKey: 'a2V5',
      Configuration.secretKeyKey: 'c2VjcmV0',
    };
    FlutterSecureStorage.setMockInitialValues(secureValues);
    final config = Configuration.instance;

    await config.init(await SharedPreferences.getInstance());

    final preferences = await SharedPreferences.getInstance();
    expect(config.getToken(), 'token');
    expect(secureValues[Configuration.tokenKey], 'token');
    expect(preferences.getString(Configuration.tokenKey), 'token');

    await config.init(preferences);
    expect(preferences.containsKey(Configuration.tokenKey), false);
    expect(config.getToken(), 'token');
    expect(secureValues[Configuration.tokenKey], 'token');
  });
}
