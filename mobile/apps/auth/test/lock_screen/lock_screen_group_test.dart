import 'dart:convert';

import 'package:ente_auth/src/rust/third_party/ente_frb_lib/lock.dart' as lock;
import 'package:ente_lock_screen/boot_clock.dart';
import 'package:ente_lock_screen/lock_screen_host.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/lock.dart';
import '../helpers/rust.dart';

void main() {
  group('app lock shared keychain group', _tests, skip: rustTestSkipReason);
}

void _tests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  final settings = LockScreenSettings.instance;
  var now = 1000000;

  setUpAll(initializeTestRust);

  setUp(() {
    now = 1000000;
    settings.clock = () => now;
  });

  tearDown(() => settings.clock = bootClockMillis);

  test('migrates lock config and attempts into the shared keychain group', () async {
    final buckets = <String, Map<String, String>>{
      'TEAM.io.ente.auth': {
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
      },
      'TEAM.io.ente.auth.lock': {},
    };

    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = Map<String, Object?>.from(call.arguments! as Map);
      final options = Map<String, Object?>.from(args['options']! as Map);
      final groupId = options['groupId'] as String?;
      final key = args['key'] as String?;
      if (groupId == null) {
        // Simulate iOS Keychain wildcard matching when kSecAttrAccessGroup is omitted.
        if (call.method == 'read') {
          return buckets.values
              .map((b) => b[key])
              .whereType<String>()
              .firstOrNull;
        }
        if (call.method == 'delete') {
          for (final b in buckets.values) {
            b.remove(key);
          }
        }
        return null;
      }
      final bucket = buckets.putIfAbsent(groupId, () => {});
      return switch (call.method) {
        'read' => bucket[key],
        'write' => bucket[key!] = args['value']! as String,
        'delete' => bucket.remove(key),
        'readAll' => Map<String, String>.from(bucket),
        'containsKey' => bucket.containsKey(key),
        _ => null,
      };
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    SharedPreferences.setMockInitialValues({});
    await settings.init(
      _Host(),
      iosKeychainGroups: (
        shared: 'TEAM.io.ente.auth.lock',
        unshared: 'TEAM.io.ente.auth',
      ),
    );
    expect(await settings.shouldShowLockScreen(), isTrue);
    expect(settings.lockMethod, LockMethod.pin);
    expect(settings.getInvalidAttemptCount(), 5);
    expect(settings.cooldownRemaining().inSeconds, 20);
    expect(buckets['TEAM.io.ente.auth'], isEmpty);
    expect(
      buckets['TEAM.io.ente.auth.lock'],
      contains(LockScreenSettings.configKey),
    );
    expect(
      buckets['TEAM.io.ente.auth.lock'],
      contains(LockScreenSettings.stateKey),
    );

    // External failed attempts written by AutoFill extension are reloaded on resume/verify.
    buckets['TEAM.io.ente.auth.lock']![LockScreenSettings.stateKey] =
        jsonEncode({
          'v': 1,
          'failedAttempts': 10,
          'cooldownUntil': now + 960000,
        });
    await settings.reloadAttempts();
    expect(settings.attemptStatus.logout, isTrue);
    expect(await settings.verifySecret('1234'), isFalse);

    // Clearing after logout removes items from both shared and unshared groups.
    buckets['TEAM.io.ente.auth']![LockScreenSettings.configKey] = 'stale';
    await settings.clearAfterLogout();
    expect(buckets['TEAM.io.ente.auth'], isEmpty);
    expect(buckets['TEAM.io.ente.auth.lock'], isEmpty);

    // Starting logged out leaves config unset; after sign-in, ensurePersisted writes explicit no-lock config.
    final host = _Host();
    host.hasLockData = false;
    SharedPreferences.setMockInitialValues({});
    await settings.init(
      host,
      iosKeychainGroups: (
        shared: 'TEAM.io.ente.auth.lock',
        unshared: 'TEAM.io.ente.auth',
      ),
    );
    expect(await settings.shouldShowLockScreen(), isFalse);
    expect(buckets['TEAM.io.ente.auth.lock'], isEmpty);
    host.hasLockData = true;
    await settings.ensurePersisted();
    expect(
      buckets['TEAM.io.ente.auth.lock'],
      contains(LockScreenSettings.configKey),
    );
  });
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
