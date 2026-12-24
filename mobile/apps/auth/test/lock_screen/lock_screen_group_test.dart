import 'dart:convert';

import 'package:ente_auth/src/rust/third_party/ente_frb_lib/lock.dart' as lock;
import 'package:ente_lock_screen/boot_clock.dart';
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/lock.dart';
import '../helpers/rust.dart';

void main() {
  group('app lock shared keychain group', _tests, skip: rustTestSkipReason);
}

void _tests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = LockScreenSettings.instance;
  var now = 1000000;

  setUpAll(initializeTestRust);

  setUp(() {
    now = 1000000;
    settings.clock = () => now;
  });

  tearDown(() => settings.clock = bootClockMillis);

  test('migrates lock config and attempts into the shared keychain group', () async {
    for (final group in ['TEAM.io.ente.auth', 'TEAM.io.ente.auth.lock']) {
      final storage = LockScreenSettings.lockStorage(groupId: group);
      for (final options in [storage.iOptions, storage.mOptions]) {
        final values = options.toMap();
        expect(values['groupId'], group);
        expect(values['accountName'], 'io.ente.lock');
        expect(values['synchronizable'], 'false');
      }
    }

    final sharedBucket = <String, String>{};
    final unsharedBucket = <String, String>{
      LockScreenSettings.configKey: jsonEncode({
        'v': 1,
        'method': 'pin',
        'hash': testPinHash,
        'salt': testLockSalt,
        'memLimit': 64 << 20,
        'opsLimit': 4,
        'autoLockMs': 5000,
      }),
      LockScreenSettings.stateKey: jsonEncode({
        'v': 1,
        'failedAttempts': 5,
        'cooldownUntil': now + 20000,
      }),
    };

    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await settings.init(
      _Host(),
      keychainStorage: (
        shared: _BucketSecureStorage(sharedBucket),
        unshared: _BucketSecureStorage(unsharedBucket),
      ),
    );
    expect(await settings.shouldShowLockScreen(), isTrue);
    expect(settings.lockMethod, LockMethod.pin);
    expect(settings.getInvalidAttemptCount(), 5);
    expect(settings.cooldownRemaining().inSeconds, 20);
    expect(unsharedBucket, isEmpty);
    expect(sharedBucket, contains(LockScreenSettings.configKey));
    expect(sharedBucket, contains(LockScreenSettings.stateKey));

    // External failed attempts written by AutoFill extension are reloaded on resume/verify.
    sharedBucket[LockScreenSettings.stateKey] = jsonEncode({
      'v': 1,
      'failedAttempts': 10,
      'cooldownUntil': now + 960000,
    });
    await settings.reloadAttempts();
    expect(settings.attemptStatus.logout, isTrue);
    expect(await settings.verifySecret('1234'), isFalse);

    // Clearing after logout removes items from both shared and unshared groups.
    unsharedBucket[LockScreenSettings.configKey] = 'stale';
    await settings.clearAfterLogout();
    expect(unsharedBucket, isEmpty);
    expect(sharedBucket, isEmpty);

    // Starting logged out leaves config unset; after sign-in, ensurePersisted writes explicit no-lock config.
    final host = _Host();
    host.hasLockData = false;
    SharedPreferences.setMockInitialValues({});
    await settings.init(
      host,
      keychainStorage: (
        shared: _BucketSecureStorage(sharedBucket),
        unshared: _BucketSecureStorage(unsharedBucket),
      ),
    );
    expect(await settings.shouldShowLockScreen(), isFalse);
    expect(sharedBucket, isEmpty);
    host.hasLockData = true;
    await settings.ensurePersisted();
    expect(sharedBucket, contains(LockScreenSettings.configKey));
  });
}

class _BucketSecureStorage extends Fake implements FlutterSecureStorage {
  _BucketSecureStorage(this._bucket);

  final Map<String, String> _bucket;

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => _bucket[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _bucket.remove(key);
    } else {
      _bucket[key] = value;
    }
  }

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    _bucket.remove(key);
  }
}

class _Host implements LockScreenHost {
  bool hasLockData = true;

  @override
  final LockPolicy lockPolicy = lock.lockPolicy(legacyPhotos: false);

  @override
  LockScreenData? get lockScreenData =>
      hasLockData ? const LockScreenData() : null;

  @override
  bool isLoggedIn() => true;

  @override
  Future<void> logout() async {}
}
