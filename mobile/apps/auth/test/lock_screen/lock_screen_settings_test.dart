import 'dart:collection';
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
  group(
    'app lock storage with the native policy',
    _tests,
    skip: rustTestSkipReason,
  );
}

void _tests() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final settings = LockScreenSettings.instance;
  const storage = FlutterSecureStorage();
  var now = 1000000;

  setUpAll(initializeTestRust);

  setUp(() {
    now = 1000000;
    settings.clock = () => now;
  });

  tearDown(() => settings.clock = bootClockMillis);

  Future<void> load({
    Map<String, String> secure = const {},
    Map<String, Object> preferences = const {},
    bool loggedIn = true,
    bool useLegacyHashFallback = false,
  }) async {
    FlutterSecureStorage.setMockInitialValues(Map.of(secure));
    SharedPreferences.setMockInitialValues(preferences);
    await settings.init(_Host(loggedIn, legacyPhotos: useLegacyHashFallback));
    await settings.shouldShowLockScreen();
  }

  Future<Map<String, dynamic>> stored(String key) async =>
      jsonDecode((await storage.read(key: key))!) as Map<String, dynamic>;

  test('moves a PIN lock into one keychain item', () async {
    await load(
      secure: {'ls_salt': testLockSalt, 'ls_pin': testPinHash},
      preferences: {
        'ls_auto_lock_time': 15000,
        'ls_invalid_attempts': 5,
        'ls_last_invalid_attempt_time':
            DateTime.now().millisecondsSinceEpoch + 20000,
        'ls_is_app_lock_set': true,
      },
    );

    expect(settings.lockMethod, LockMethod.pin);
    expect(settings.getAutoLockTime(), 15000);
    expect(settings.getInvalidAttemptCount(), 5);
    expect(settings.cooldownRemaining().inSeconds, inInclusiveRange(18, 20));
    expect(await storage.read(key: 'ls_pin'), isNull);
    expect(await storage.read(key: 'ls_salt'), isNull);
    expect(
      (await SharedPreferences.getInstance()).getKeys(),
      isNot(contains('ls_auto_lock_time')),
    );
    expect(await stored(LockScreenSettings.configKey), {
      'v': 1,
      'method': 'pin',
      'hash': testPinHash,
      'salt': testLockSalt,
      'memLimit': 64 << 20,
      'opsLimit': 4,
      'autoLockMs': 15000,
    });

    now += 20000;
    expect(await settings.verifySecret('1234'), isTrue);
    expect(settings.getInvalidAttemptCount(), 0);
  });

  for (final missing in ['ls_pin', 'ls_salt']) {
    test(
      'preserves an incomplete migration and retries after $missing returns',
      () async {
        final legacy = {'ls_salt': testLockSalt, 'ls_pin': testPinHash};
        final incomplete = Map.of(legacy)..remove(missing);
        await expectLater(
          load(secure: incomplete, preferences: {'ls_is_app_lock_set': true}),
          throwsFormatException,
        );
        expect(await storage.readAll(), incomplete);

        FlutterSecureStorage.setMockInitialValues(legacy);
        expect(await settings.shouldShowLockScreen(), isTrue);
        expect(await settings.verifySecret('1234'), isTrue);
      },
    );
  }

  for (final deviceLock in [false, true]) {
    test(
      'a salt without a verifier preserves device lock = $deviceLock',
      () async {
        await load(
          secure: {'ls_salt': testLockSalt},
          preferences: {
            'should_show_lock_screen': deviceLock,
            'ls_invalid_attempts': 10,
          },
        );
        expect(settings.lockMethod, deviceLock ? LockMethod.device : null);
        await settings.init(_Host(true));
        expect(await settings.shouldShowLockScreen(), deviceLock);
        expect(settings.getInvalidAttemptCount(), 0);
        expect(await storage.read(key: 'ls_salt'), isNull);
      },
    );
  }

  test('keeps the legacy PIN until the new configuration is stored', () async {
    final values = _FaultyStore({
      'ls_salt': testLockSalt,
      'ls_pin': testPinHash,
    })..dropWrite = LockScreenSettings.configKey;
    FlutterSecureStorage.setMockInitialValues(values);
    SharedPreferences.setMockInitialValues({'ls_invalid_attempts': 2});
    await settings.init(_Host(true));
    await expectLater(settings.shouldShowLockScreen(), throwsStateError);
    expect(values['ls_pin'], testPinHash);
    expect(values['ls_salt'], testLockSalt);
    expect(values.containsKey(LockScreenSettings.configKey), isFalse);

    values.dropWrite = null;
    expect(await settings.shouldShowLockScreen(), isTrue);
    expect(settings.getInvalidAttemptCount(), 2);
    expect(await settings.verifySecret('1234'), isTrue);
    expect(values.containsKey('ls_pin'), isFalse);
    expect(values.containsKey('ls_salt'), isFalse);
  });

  test('retries interrupted legacy cleanup after restart', () async {
    final values = _FaultyStore({
      'ls_salt': testLockSalt,
      'ls_pin': testPinHash,
    })..failDelete = 'ls_pin';
    FlutterSecureStorage.setMockInitialValues(values);
    SharedPreferences.setMockInitialValues({'ls_invalid_attempts': 2});
    await settings.init(_Host(true));

    await expectLater(settings.shouldShowLockScreen(), throwsStateError);
    expect(values['ls_salt'], isNull);
    expect(values['ls_pin'], isNotNull);
    final config = values[LockScreenSettings.configKey]!;
    final state = values[LockScreenSettings.stateKey]!;

    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt('ls_invalid_attempts', 4);
    values.failDelete = null;
    await settings.init(_Host(true));
    expect(await settings.shouldShowLockScreen(), isTrue);
    expect(values['ls_pin'], isNull);
    expect(preferences.containsKey('ls_invalid_attempts'), isFalse);
    expect(values[LockScreenSettings.configKey], config);
    expect(values[LockScreenSettings.stateKey], state);
    expect(settings.getInvalidAttemptCount(), 2);
    expect(await settings.verifySecret('1234'), isTrue);
  });

  for (final (method, opsLimit) in [
    (LockMethod.pin, 4),
    (LockMethod.password, 4),
    (LockMethod.pin, 2),
  ]) {
    test(
      'recovers an interrupted switch to ${method.name} at ops $opsLimit',
      () async {
        const pin = '1234';
        const password = 'my password';
        final switchedToPin = method == LockMethod.pin;
        final secret = switchedToPin ? pin : password;
        final staleSecret = switchedToPin ? password : pin;
        await load(
          secure: {
            'ls_salt': testLockSalt,
            'ls_pin': switchedToPin
                ? (opsLimit == 2 ? _legacyPinHash : testPinHash)
                : _stalePinHash,
            'ls_password': switchedToPin ? _stalePasswordHash : _passwordHash,
          },
          preferences: {'ls_invalid_attempts': 2},
          useLegacyHashFallback: opsLimit == 2,
        );
        await settings.setAutoLockTime(const Duration(seconds: 15));
        await settings.init(_Host(true, legacyPhotos: opsLimit == 2));

        expect(await settings.verifySecret(staleSecret), isFalse);
        expect(settings.getInvalidAttemptCount(), 3);
        expect(settings.hasLegacyPinCandidate, isTrue);
        expect(settings.lockMethod, LockMethod.password);
        expect(await settings.verifySecret(secret), isTrue);
        expect(settings.hasLegacyPinCandidate, isFalse);
        expect(settings.lockMethod, method);
        expect(settings.getInvalidAttemptCount(), 0);
        expect(await stored(LockScreenSettings.configKey), {
          'v': 1,
          'method': method.name,
          'hash': switchedToPin ? testPinHash : _passwordHash,
          'salt': testLockSalt,
          'memLimit': 64 << 20,
          'opsLimit': 4,
          'autoLockMs': 15000,
        });
      },
    );
  }

  test('moves a device lock and drops its attempt count', () async {
    await load(
      preferences: {'should_show_lock_screen': true, 'ls_invalid_attempts': 3},
    );

    expect(settings.lockMethod, LockMethod.device);
    expect(settings.getInvalidAttemptCount(), 0);
    expect(await settings.shouldShowLockScreen(), isTrue);
  });

  test('clears the lock when signed out', () async {
    await load(
      secure: {'ls_salt': testLockSalt, 'ls_pin': testPinHash},
      preferences: {'ls_auto_lock_time': 15000},
      loggedIn: false,
    );

    expect(await settings.shouldShowLockScreen(), isFalse);
    expect(await storage.read(key: 'ls_pin'), isNull);
    expect(await storage.read(key: LockScreenSettings.configKey), isNull);
    expect(
      (await SharedPreferences.getInstance()).getKeys(),
      isNot(contains('ls_auto_lock_time')),
    );
  });

  test(
    'loads the lock again when a supported record becomes available',
    () async {
      final config = {'v': 2, 'method': 'device', 'autoLockMs': 5000};
      await expectLater(
        load(secure: {LockScreenSettings.configKey: jsonEncode(config)}),
        throwsFormatException,
      );
      config['v'] = 1;
      await storage.write(
        key: LockScreenSettings.configKey,
        value: jsonEncode(config),
      );
      expect(await settings.shouldShowLockScreen(), isTrue);
      expect(settings.lockMethod, LockMethod.device);
    },
  );

  for (final legacy in [true, false]) {
    test(
      'invalid verifier preserves records and attempts, legacy = $legacy',
      () async {
        const state = '{"v":1,"failedAttempts":9}';
        final records = {
          if (legacy) ...{
            'ls_salt': testLockSalt,
            'ls_pin': 'invalid-base64',
          } else
            LockScreenSettings.configKey:
                '{"v":1,"autoLockMs":5000,"method":"pin"}',
          LockScreenSettings.stateKey: state,
        };
        await expectLater(load(secure: records), throwsFormatException);
        await expectLater(settings.verifySecret('1234'), throwsFormatException);
        expect(await storage.readAll(), records);
      },
    );
  }

  test('the fifth wrong try starts a cooldown on the boot clock', () async {
    await load();
    await settings.setPin('123456');

    final checks = await Future.wait(
      List.generate(5, (_) => settings.verifySecret('0000')),
    );
    expect(checks, everyElement(isFalse));
    expect(settings.getInvalidAttemptCount(), 5);
    expect(await settings.verifySecret('123456'), isFalse);
    expect(settings.getInvalidAttemptCount(), 5);
    expect(settings.cooldownRemaining(), const Duration(seconds: 30));

    now += 10000;
    expect(settings.cooldownRemaining(), const Duration(seconds: 20));

    now += 20000;
    expect(settings.cooldownRemaining(), Duration.zero);
    expect(await settings.verifySecret('0000'), isFalse);
    expect(settings.cooldownRemaining(), const Duration(seconds: 60));
  });

  test('a reboot restarts the cooldown', () async {
    await load();
    await settings.setPin('123456');
    for (var i = 0; i < 5; i++) {
      await settings.verifySecret('0000');
    }

    now = 5000;
    await load(
      secure: {
        LockScreenSettings.configKey: (await storage.read(
          key: LockScreenSettings.configKey,
        ))!,
        LockScreenSettings.stateKey: (await storage.read(
          key: LockScreenSettings.stateKey,
        ))!,
      },
    );

    expect(settings.cooldownRemaining(), const Duration(seconds: 30));
    now += 30000;
    expect(settings.cooldownRemaining(), Duration.zero);
  });

  test(
    'only updates the lock and attempt count after storage confirms the write',
    () async {
      await load();
      final values = _FaultyStore(await storage.readAll());
      FlutterSecureStorage.setMockInitialValues(values);
      values.dropWrite = LockScreenSettings.configKey;
      await expectLater(settings.setPin('123456'), throwsStateError);
      expect(settings.lockMethod, isNull);

      values.dropWrite = null;
      await settings.setPin('123456');
      values.dropWrite = LockScreenSettings.stateKey;
      await expectLater(settings.verifySecret('0000'), throwsStateError);
      expect(settings.getInvalidAttemptCount(), 0);
      values.dropWrite = null;
      expect(await settings.verifySecret('123456'), isTrue);
    },
  );

  for (final loseDeletion in [false, true]) {
    test(
      'the final attempt unlocks only after a durable reset, lost delete = $loseDeletion',
      () async {
        await load(
          secure: {'ls_salt': testLockSalt, 'ls_pin': testPinHash},
          preferences: {'ls_invalid_attempts': 9},
        );
        final values = _FaultyStore(await storage.readAll());
        FlutterSecureStorage.setMockInitialValues(values);
        if (loseDeletion) {
          values.dropDelete = LockScreenSettings.stateKey;
          await expectLater(settings.verifySecret('1234'), throwsStateError);
        } else {
          expect(await settings.verifySecret('1234'), isTrue);
          expect(values.containsKey(LockScreenSettings.stateKey), isFalse);
        }
        expect(settings.getInvalidAttemptCount(), loseDeletion ? 10 : 0);
        await settings.init(_Host(true));
        expect(await settings.shouldShowLockScreen(), isTrue);
        expect(settings.attemptStatus.logout, loseDeletion);
      },
    );
  }

  test('changing the lock method clears the attempts', () async {
    await load();
    await settings.setPin('123456');
    for (var i = 0; i < 5; i++) {
      await settings.verifySecret('0000');
    }

    await settings.useDeviceLock();

    expect(settings.getInvalidAttemptCount(), 0);
    expect(settings.cooldownRemaining(), Duration.zero);
  });

  test('an older PIN stays four digits and a new one is six', () async {
    await load(secure: {'ls_salt': testLockSalt, 'ls_pin': testPinHash});
    expect(settings.pinLength, 4);
    await expectLater(settings.setPin('1234'), throwsA(isA<String>()));
    expect(await settings.verifySecret('1234'), isTrue);

    await settings.setPin('123456');
    await settings.setAutoLockTime(const Duration(seconds: 15));
    expect(settings.pinLength, 6);
    expect((await stored(LockScreenSettings.configKey))['pinLength'], 6);
    expect(await settings.verifySecret('123456'), isTrue);
  });

  test('upgrades a legacy Photos hash', () async {
    await load(
      secure: {'ls_salt': testLockSalt, 'ls_password': _legacyPasswordHash},
      useLegacyHashFallback: true,
    );

    expect(settings.lockMethod, LockMethod.password);
    expect(await settings.verifySecret('my password'), isTrue);
    expect((await stored(LockScreenSettings.configKey))['hash'], _passwordHash);
  });
}

// libsodium Argon2id vectors. The stale credentials used a different salt.
const _stalePinHash = 'EOiobgbtDWPdEPuCDNA6kYRZEThDt4BSQIbbOxAydrM=';
const _legacyPinHash = 'zU+Bt98PvTdJMjY3Yc3KzVR2vAURGyzwwsqjCopl/n4=';
const _passwordHash = 'caRSNirz5k8cu3t48uM99CB2EoNYpRNox1cKrJWY4qU=';
const _stalePasswordHash = 'VbFjhwfUrhEEna8KpUfL9D0V0JqYvmYworGzG1vzeVg=';
const _legacyPasswordHash = 'U42H2QCEicToNWWnE/olRnHMouTPeuqFf0tfkQElvcA=';

class _Host implements LockScreenHost {
  _Host(this.loggedIn, {bool legacyPhotos = false})
    : lockPolicy = lock.lockPolicy(legacyPhotos: legacyPhotos);

  @override
  final LockPolicy lockPolicy;

  final bool loggedIn;

  @override
  LockScreenData? get lockScreenData =>
      loggedIn ? const LockScreenData() : null;

  @override
  bool isLoggedIn() => loggedIn;

  @override
  Future<void> logout() async {}
}

class _FaultyStore extends MapView<String, String> {
  _FaultyStore(super.map);
  String? dropWrite;
  String? failDelete;
  String? dropDelete;

  @override
  String? remove(Object? key) {
    if (key == dropDelete) return this[key];
    if (key == failDelete) throw StateError('delete failed');
    return super.remove(key);
  }

  @override
  void operator []=(String key, String value) {
    if (key != dropWrite) super[key] = value;
  }
}
