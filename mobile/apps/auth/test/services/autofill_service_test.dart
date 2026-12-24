import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppLifecycleState;

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/codes_updated_event.dart';
import 'package:ente_auth/models/code.dart';
import 'package:ente_auth/models/code_display.dart';
import 'package:ente_auth/services/autofill_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_events/models/signed_in_event.dart';
import 'package:ente_events/models/signed_out_event.dart';
import 'package:ente_lock_screen/lock_screen_settings.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/rust.dart';

void main() {
  final skipReason = rustTestSkipReason;
  if (skipReason != null) {
    test('AutoFillService', () {}, skip: skipReason);
    return;
  }

  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    registerCryptoApi(_FakeCrypto());
    await initializeTestRust();
  });

  late Directory tempRoot;
  late List<({String method, Object? args})> calls;
  late bool enabled;
  Completer<void>? nextPublish;
  Completer<void>? nextClear;

  Code totpCode({
    required int id,
    required String issuer,
    required String account,
    List<String> websites = const [],
  }) => Code(
    account,
    issuer,
    6,
    30,
    'GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ',
    Algorithm.sha1,
    Type.totp,
    0,
    'otpauth://totp/$issuer:$account?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=$issuer',
    generatedID: id,
    display: CodeDisplay(websites: websites),
  );

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('auth_autofill_test_');
    calls = [];
    enabled = true;
    nextPublish = null;
    nextClear = null;

    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => tempRoot.path);
    messenger.setMockMethodCallHandler(AutoFillService.channel, (call) async {
      calls.add((method: call.method, args: call.arguments));
      if (call.method == 'publish') {
        nextPublish?.complete();
        nextPublish = null;
      } else if (call.method == 'clear') {
        nextClear?.complete();
        nextClear = null;
      }
      return switch (call.method) {
        'isEnabled' => enabled,
        'lockKeychainGroups' => {
          'shared': 'TEAM.io.ente.auth.lock',
          'unshared': 'TEAM.io.ente.auth',
        },
        _ => null,
      };
    });

    SharedPreferences.setMockInitialValues({
      Configuration.hasOptedForOfflineModeKey: true,
      PreferenceService.kLocalTimeOffsetKey: 30000,
    });
    FlutterSecureStorage.setMockInitialValues({
      Configuration.offlineAuthSecretKey: base64Encode(List.filled(32, 0x11)),
    });
    await PreferenceService.instance.init();
    await Configuration.instance.init([]);
    await LockScreenSettings.instance.init(Configuration.instance);
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

    addTearDown(() async {
      debugDefaultTargetPlatformOverride = null;
      AutoFillService.resetForTest();
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      messenger.setMockMethodCallHandler(paths, null);
      messenger.setMockMethodCallHandler(AutoFillService.channel, null);
      await tempRoot.delete(recursive: true);
    });
  });

  test(
    'holds publish while locked and publishes automatically on unlock',
    () async {
      AutoFillService.loadCodesOverride = () async => [
        totpCode(
          id: 7,
          issuer: 'GitHub',
          account: 'alice@example.com',
          websites: ['github.com'],
        ),
        totpCode(id: 8, issuer: 'ente.io', account: 'bob@example.com'),
      ];

      AutoFillService.initialize();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(calls.where((c) => c.method == 'publish'), isEmpty);

      final published = nextPublish = Completer<void>();
      AutoFillService.appLockChanged(false);
      await published.future;

      final publish = calls.where((c) => c.method == 'publish').single;
      final args = Map<Object?, Object?>.from(publish.args! as Map);
      final payload =
          jsonDecode(utf8.decode(args['payload']! as Uint8List))
              as Map<String, dynamic>;
      expect(payload['v'], 1);
      expect(payload['timeOffsetMs'], 30000);
      expect(payload['loggedIn'], isFalse);
      expect((payload['snapshot']['entries'] as List).length, 2);

      final identities = (args['identities']! as List)
          .map((e) => Map<Object?, Object?>.from(e as Map))
          .toList();
      final githubEntry = (payload['snapshot']['entries'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((e) => e['issuer'] == 'GitHub');
      final publishedId = githubEntry['id'] as String;
      expect(publishedId, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(publishedId, isNot(contains('offline')));
      expect(publishedId, isNot(contains('GitHub')));
      expect(publishedId, isNot(contains('alice@example.com')));
      expect(identities, [
        {
          'id': publishedId,
          'domain': 'github.com',
          'label': 'alice@example.com',
        },
      ]);
    },
  );

  test('domain issuers do not restore removed suggestions', () async {
    final original = totpCode(id: 7, issuer: 'example.com', account: 'alice');
    final edited = original.copyWith(
      display: original.display.copyWith(
        websites: ['example.com', 'login.example.org'],
      ),
    );
    final saved = Code.fromOTPAuthUrl(jsonDecode(edited.toOTPAuthUrlFormat()))
      ..generatedID = original.generatedID;
    var code = saved.copyWith(display: saved.display.copyWith(pinned: true));
    AutoFillService.loadCodesOverride = () async => [code];
    AutoFillService.initialize();
    AutoFillService.appLockChanged(false);
    await (nextPublish = Completer<void>()).future;

    Map lastPublish() =>
        calls.lastWhere((call) => call.method == 'publish').args! as Map;
    final identities = (lastPublish()['identities'] as List).cast<Map>();
    expect(identities.map((i) => i['domain']), [
      'example.com',
      'login.example.org',
    ]);
    expect(identities.first['id'], identities.last['id']);
    expect(identities.first['label'], 'alice');

    code = code.copyWith(display: code.display.copyWith(websites: []));
    expect(code.display.toJson(), isNot(contains('websites')));
    Bus.instance.fire(CodesUpdatedEvent());
    await (nextPublish = Completer<void>()).future;
    expect(lastPublish()['identities'], isEmpty);
  });

  test(
    'collapses duplicate domains and hides account labels while app lock is enabled',
    () async {
      AutoFillService.loadCodesOverride = () async => [
        totpCode(
          id: 7,
          issuer: 'GitHub',
          account: 'alice@example.com',
          websites: ['github.com'],
        ),
        totpCode(
          id: 8,
          issuer: 'GitHub',
          account: 'bob@example.com',
          websites: ['github.com'],
        ),
        totpCode(
          id: 9,
          issuer: 'Ente',
          account: 'carol@example.com',
          websites: ['ente.io'],
        ),
      ];

      AutoFillService.initialize();
      AutoFillService.appLockChanged(false);
      await (nextPublish = Completer<void>()).future;
      calls.clear();

      await LockScreenSettings.instance.useDeviceLock();
      await (nextPublish = Completer<void>()).future;
      final lockedArgs = Map<Object?, Object?>.from(
        calls.where((c) => c.method == 'publish').last.args! as Map,
      );
      final lockedIdentities = (lockedArgs['identities']! as List)
          .map((e) => Map<Object?, Object?>.from(e as Map))
          .toList();
      expect(lockedIdentities, [
        {
          'id': matches(RegExp(r'^[0-9a-f]{64}$')),
          'domain': 'ente.io',
          'label': 'ente.io',
        },
        {'id': null, 'domain': 'github.com', 'label': 'github.com'},
      ]);

      calls.clear();
      await LockScreenSettings.instance.removeLock();
      await (nextPublish = Completer<void>()).future;
      final unlockedArgs = Map<Object?, Object?>.from(
        calls.where((c) => c.method == 'publish').last.args! as Map,
      );
      final unlockedIdentities = (unlockedArgs['identities']! as List)
          .map((e) => Map<Object?, Object?>.from(e as Map))
          .toList();
      expect(unlockedIdentities, [
        {
          'id': matches(RegExp(r'^[0-9a-f]{64}$')),
          'domain': 'ente.io',
          'label': 'carol@example.com',
        },
        {
          'id': matches(RegExp(r'^[0-9a-f]{64}$')),
          'domain': 'github.com',
          'label': 'alice@example.com',
        },
        {
          'id': matches(RegExp(r'^[0-9a-f]{64}$')),
          'domain': 'github.com',
          'label': 'bob@example.com',
        },
      ]);
    },
  );

  test('clears vault when provider is disabled', () async {
    enabled = false;
    AutoFillService.loadCodesOverride = () async => [
      totpCode(id: 7, issuer: 'github.com', account: 'alice@example.com'),
    ];

    final cleared = nextClear = Completer<void>();
    AutoFillService.initialize();
    AutoFillService.appLockChanged(false);
    await cleared.future;

    expect(calls.where((c) => c.method == 'publish'), isEmpty);
    expect(calls.where((c) => c.method == 'clear'), isNotEmpty);
  });

  test(
    'clearBeforeLogout prevents an in-flight sync from republishing',
    () async {
      final enteredLoad = Completer<void>();
      final gate = Completer<List<Code>>();
      AutoFillService.loadCodesOverride = () {
        if (!enteredLoad.isCompleted) enteredLoad.complete();
        return gate.future;
      };

      AutoFillService.initialize();
      AutoFillService.appLockChanged(false);
      await enteredLoad.future;

      final clearFuture = AutoFillService.clearBeforeLogout();
      gate.complete([
        totpCode(id: 7, issuer: 'github.com', account: 'alice@example.com'),
      ]);
      await clearFuture;

      expect(calls.where((c) => c.method == 'publish'), isEmpty);
      expect(calls.last.method, 'clear');
    },
  );

  test(
    'switching to Safari during a Mac refresh still publishes codes',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final reading = Completer<void>();
      final codes = Completer<List<Code>>();
      AutoFillService.loadCodesOverride = () {
        reading.complete();
        return codes.future;
      };

      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      );
      AutoFillService.initialize();
      AutoFillService.appLockChanged(false);
      await reading.future;
      TestWidgetsFlutterBinding.instance.handleAppLifecycleStateChanged(
        AppLifecycleState.inactive,
      );
      final published = nextPublish = Completer<void>();
      codes.complete([totpCode(id: 1, issuer: 'GitHub', account: 'alice')]);
      await published.future.timeout(const Duration(seconds: 2));
    },
  );

  test('keeps AutoFill unavailable without a native provider', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(AutoFillService.channel, null);
    expect(await AutoFillService.lockKeychainGroups(), isNull);
    expect(AutoFillService.isSupported, isFalse);
    expect(await AutoFillService.isEnabled(), isFalse);
    expect(await AutoFillService.openSettings(), isFalse);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    test(
      'exposes support, enabled status, and settings on ${platform.name}',
      () async {
        debugDefaultTargetPlatformOverride = platform;
        expect(AutoFillService.isSupported, isFalse);
        final groups = await AutoFillService.lockKeychainGroups();
        expect(groups, (
          shared: 'TEAM.io.ente.auth.lock',
          unshared: 'TEAM.io.ente.auth',
        ));
        expect(AutoFillService.isSupported, isTrue);
        expect(await AutoFillService.isEnabled(), isTrue);
        expect(await AutoFillService.openSettings(), isTrue);
        expect(calls.last.method, 'openSettings');
      },
    );
  }

  test(
    'ignores debounced refreshes during logout until SignedOutEvent and refreshes on SignedInEvent',
    () async {
      AutoFillService.loadCodesOverride = () async => [
        totpCode(id: 7, issuer: 'github.com', account: 'alice@example.com'),
      ];

      AutoFillService.initialize();
      AutoFillService.appLockChanged(false);
      await (nextPublish = Completer<void>()).future;
      calls.clear();

      await AutoFillService.clearBeforeLogout();
      Bus.instance.fire(CodesUpdatedEvent());
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(calls.where((c) => c.method == 'publish'), isEmpty);

      Bus.instance.fire(SignedOutEvent());
      await (nextPublish = Completer<void>()).future;
      expect(calls.where((c) => c.method == 'publish'), hasLength(1));

      calls.clear();
      Bus.instance.fire(SignedInEvent());
      await (nextPublish = Completer<void>()).future;
      expect(calls.where((c) => c.method == 'publish'), hasLength(1));
    },
  );
}

class _FakeCrypto extends Fake implements CryptoApi {
  @override
  Uint8List base642bin(String value) => base64Decode(value);
}
