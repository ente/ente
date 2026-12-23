import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/events/trigger_logout_event.dart';
import 'package:ente_auth/services/authenticated_session.dart';
import 'package:ente_auth/services/authenticator_service.dart';
import 'package:ente_auth/services/autofill_service.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/sync_api.dart';
import 'package:ente_auth/src/rust/third_party/ente_frb_lib/session.dart';
import 'package:ente_auth/store/authenticator_db.dart';
import 'package:ente_base/models/key_attributes.dart';
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:ente_events/event_bus.dart';
import 'package:ente_network/network.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../helpers/rust.dart';

const _edgeId = '00000000-0000-0000-0000-000000005000';
const _secondPageId = '00000000-0000-0000-0000-000000005001';
const _createdId = '00000000-0000-0000-0000-000000009001';

String _testUuid(int index) =>
    '00000000-0000-0000-0000-${index.toRadixString(16).padLeft(12, '0')}';

void main() {
  final skipReason = rustTestSkipReason;
  if (skipReason != null) {
    test('Rust sync bridge tests', () {}, skip: skipReason);
    return;
  }

  TestWidgetsFlutterBinding.ensureInitialized();

  const paths = MethodChannel('plugins.flutter.io/path_provider');
  late Directory root;
  late AuthenticatorDB db;
  late Configuration config;
  late AuthenticatorService service;
  late SharedPreferences prefs;

  setUpAll(() async {
    await initializeTestRust();
    root = await Directory.systemTemp.createTemp('auth_sync_bridge_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) async => root.path);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
      appName: 'Ente Auth',
      packageName: 'io.ente.auth',
      version: '1',
      buildNumber: '1',
      buildSignature: '',
    );
    registerCryptoApi(_FakeCrypto());
    databaseFactory = databaseFactoryFfi;
    db = AuthenticatorDB.instance;
    config = Configuration.instance;
    await config.init([db]);
    await Network.instance.init(config);
    await PreferenceService.instance.init();
    service = AuthenticatorService.instance;
    await service.init();
    prefs = await SharedPreferences.getInstance();
  });

  setUp(() async {
    clearAuthenticatedSession();
    await db.clearTable();
    await prefs.clear();
    await config.setUserID(1);
    await config.setToken('test-token');
    await config.setKeyAttributes(
      KeyAttributes(
        '',
        '',
        '',
        'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
        '+X2V/HMj8w3AXsDR/40cCYKhGG+xIjoYEY1fhrVki/8lsbbYnoppV9livaNsC7WX',
        'AgICAgICAgICAgICAgICAgICAgICAgIC',
        0,
        0,
        '',
        '',
        'jok1oUB0jgsas9Ske6QuwF0e3qieBz+U7/ls4H+8IvoAiqgtr2AGgrqU4SSFwV4F',
        'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE',
      ),
    );
    await config.setKey(base64Encode(Uint8List(32)));
    await config.setAuthSecretKey(null);
  });

  tearDownAll(() async {
    clearAuthenticatedSession();
    await (await db.database).close();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, null);
    await root.delete(recursive: true);
  });

  test(
    'syncs past a full page with tombstones, preserves mid-sync edits on subsequent pages, pushes local changes, and deletes via FRB',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      await config.setHttpEndpoint('http://127.0.0.1:${server.port}');

      await db.insert('created-data', 'h-create');

      final requests = <String>[];
      final createdPayloads = <Map<String, dynamic>>[];
      final updatedPayloads = <Map<String, dynamic>>[];
      var diffCall = 0;
      final pqKeyRequested = Completer<void>();

      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        requests.add(
          '${request.method} ${request.uri.path}?${request.uri.query}',
        );
        request.response.headers.contentType = ContentType.json;

        if (request.method == 'GET' &&
            request.uri.path == '/authenticator/entity/diff') {
          diffCall++;
          if (diffCall == 1) {
            expect(request.uri.queryParameters['sinceTime'], '0');
            expect(request.uri.queryParameters['limit'], '5000');
            final diff = [
              for (var i = 1; i <= 4999; i++)
                {
                  'id': _testUuid(i),
                  'createdAt': 1,
                  'updatedAt': i,
                  'isDeleted': true,
                  'encryptedData': null,
                  'header': null,
                },
              {
                'id': _edgeId,
                'createdAt': 10,
                'updatedAt': 5000,
                'isDeleted': false,
                'encryptedData': 'remote-v1',
                'header': 'h1',
              },
            ];
            request.response.write(
              jsonEncode({'diff': diff, 'timestamp': 9999}),
            );
          } else if (diffCall == 2) {
            expect(request.uri.queryParameters['sinceTime'], '5000');
            final edgeRow = (await db.getAll()).firstWhere(
              (e) => e.id == _edgeId,
            );
            await db.updateEntry(edgeRow.generatedID, 'local-edit', 'h-local');
            request.response.write(
              jsonEncode({
                'diff': [
                  {
                    'id': _edgeId,
                    'createdAt': 10,
                    'updatedAt': 5001,
                    'isDeleted': false,
                    'encryptedData': 'remote-v1',
                    'header': 'h1',
                  },
                  {
                    'id': _secondPageId,
                    'createdAt': 20,
                    'updatedAt': 5001,
                    'isDeleted': false,
                    'encryptedData': 'second-data',
                    'header': 'h2',
                  },
                ],
                'timestamp': 10000,
              }),
            );
          } else {
            expect(request.uri.queryParameters['sinceTime'], '5001');
            request.response.write(
              jsonEncode({
                'diff': [
                  {
                    'id': _createdId,
                    'createdAt': 30,
                    'updatedAt': 5002,
                    'isDeleted': false,
                    'encryptedData': 'created-data',
                    'header': 'h-create',
                  },
                  {
                    'id': _edgeId,
                    'createdAt': 10,
                    'updatedAt': 5003,
                    'isDeleted': false,
                    'encryptedData': 'local-edit',
                    'header': 'h-local',
                  },
                ],
                'timestamp': 10001,
              }),
            );
          }
        } else if (request.method == 'POST' &&
            request.uri.path == '/authenticator/entity') {
          createdPayloads.add(jsonDecode(body) as Map<String, dynamic>);
          request.response.write(jsonEncode({'id': _createdId}));
        } else if (request.method == 'PUT' &&
            request.uri.path == '/authenticator/entity') {
          updatedPayloads.add(jsonDecode(body) as Map<String, dynamic>);
          request.response.write('{}');
        } else if (request.method == 'DELETE' &&
            request.uri.path == '/authenticator/entity') {
          expect(request.uri.queryParameters['id'], _secondPageId);
          request.response.write('{}');
        } else if (request.uri.path == '/users/pq-key') {
          if (request.method == 'GET') pqKeyRequested.complete();
          request.response.write(
            request.method == 'GET'
                ? '{"encryptedChallenge": "vNdW+s1fcz+1MHZrZqMh3pFfBURyqL382UFy6npCSSpdd5gMS/E4ydLnU75odVRLcCUT9Vv6zrBC9RS0HQ=="}'
                : body,
          );
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });

      expect(await service.onlineSync(), isTrue);
      await pqKeyRequested.future;
      expect(acceptsPq(session: await authenticatedSessionWithPqKey()), isTrue);

      expect(createdPayloads, [
        {'encryptedData': 'created-data', 'header': 'h-create'},
      ]);
      expect(updatedPayloads, [
        {'id': _edgeId, 'encryptedData': 'local-edit', 'header': 'h-local'},
      ]);

      final rows = {for (final row in await db.getAll()) row.id!: row};
      expect(rows.keys, {_edgeId, _secondPageId, _createdId});
      expect(rows[_secondPageId]!.encryptedData, 'second-data');
      expect(rows[_edgeId]!.encryptedData, 'local-edit');
      expect(rows[_edgeId]!.shouldSync, isFalse);
      expect(rows[_createdId]!.shouldSync, isFalse);
      expect(prefs.getInt('lastEntitySyncTime'), 5003);

      await service.deleteEntry(
        rows[_secondPageId]!.generatedID,
        AccountMode.online,
      );
      expect(
        (await db.getAll()).map((row) => row.id),
        unorderedEquals([_edgeId, _createdId]),
      );
      expect(requests, [
        'GET /authenticator/entity/diff?sinceTime=0&limit=5000',
        'GET /authenticator/entity/diff?sinceTime=5000&limit=5000',
        'POST /authenticator/entity?',
        'PUT /authenticator/entity?',
        'GET /authenticator/entity/diff?sinceTime=5001&limit=5000',
        'GET /users/pq-key?',
        'PUT /users/pq-key?',
        'DELETE /authenticator/entity?id=$_secondPageId',
      ]);
    },
  );

  test('creates and fetches the authenticator key through FRB', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    await config.setHttpEndpoint('http://127.0.0.1:${server.port}');

    Map<String, dynamic>? storedKey;
    final calls = <String>[];
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      calls.add('${request.method} ${request.uri.path}');
      request.response.headers.contentType = ContentType.json;
      if (request.method == 'GET' && request.uri.path == '/authenticator/key') {
        if (storedKey == null) {
          request.response.statusCode = HttpStatus.notFound;
        } else {
          request.response.write(jsonEncode(storedKey));
        }
      } else if (request.method == 'POST' &&
          request.uri.path == '/authenticator/key') {
        storedKey = jsonDecode(body) as Map<String, dynamic>;
        request.response.write('{}');
      }
      await request.response.close();
    });

    final created = await service.getOrCreateAuthDataKey(AccountMode.online);
    expect(created, Uint8List.fromList(List.filled(32, 7)));

    await config.setAuthSecretKey(null);
    final fetched = await service.getOrCreateAuthDataKey(AccountMode.online);
    expect(fetched, created);
    expect(calls, [
      'GET /authenticator/key',
      'POST /authenticator/key',
      'GET /authenticator/key',
    ]);
  });

  test(
    'maps HTTP 401 from FRB diff to Unauthorized and triggers logout',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      await config.setHttpEndpoint('http://127.0.0.1:${server.port}');

      await db.insertOrReplace([
        const AuthEntity(
          id: _edgeId,
          encryptedData: 'remote-v1',
          header: 'h1',
          createdAt: 10,
          updatedAt: 10,
        ),
      ]);

      server.listen((request) async {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
      });

      final logoutCompleter = Completer<void>();
      final sub = Bus.instance.on<TriggerLogoutEvent>().listen((_) {
        if (!logoutCompleter.isCompleted) {
          logoutCompleter.complete();
        }
      });
      addTearDown(sub.cancel);

      expect(await service.onlineSync(), isFalse);
      await logoutCompleter.future.timeout(const Duration(seconds: 2));
      expect(await db.getAll(), isEmpty);
    },
  );

  test(
    'clears AutoFill before firing logout when 401 arrives while app lock is active',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      await config.setHttpEndpoint('http://127.0.0.1:${server.port}');
      server.listen((request) async {
        request.response.statusCode = HttpStatus.unauthorized;
        await request.response.close();
      });

      final events = <String>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      messenger.setMockMethodCallHandler(AutoFillService.channel, (call) async {
        events.add('autofill.${call.method}');
        return call.method == 'isEnabled' ? true : null;
      });
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        AutoFillService.resetForTest();
        messenger.setMockMethodCallHandler(AutoFillService.channel, null);
      });

      AutoFillService.initialize();
      final logoutCompleter = Completer<void>();
      final sub = Bus.instance.on<TriggerLogoutEvent>().listen((_) {
        events.add('triggerLogout');
        if (!logoutCompleter.isCompleted) {
          logoutCompleter.complete();
        }
      });
      addTearDown(sub.cancel);

      expect(await service.onlineSync(), isFalse);
      await logoutCompleter.future.timeout(const Duration(seconds: 2));
      expect(events, containsAllInOrder(['autofill.clear', 'triggerLogout']));

      AutoFillService.appLockChanged(false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(events, isNot(contains('autofill.publish')));
    },
  );
}

class _FakeCrypto extends Fake implements CryptoApi {
  @override
  Uint8List base642bin(String value) => base64Decode(value);

  @override
  String bin2base64(Uint8List bin, {bool urlSafe = false}) =>
      urlSafe ? base64UrlEncode(bin) : base64Encode(bin);

  @override
  Uint8List generateKey() => Uint8List.fromList(List.filled(32, 7));

  @override
  EncryptionResult encryptSync(Uint8List source, Uint8List key) =>
      EncryptionResult(
        encryptedData: source,
        nonce: Uint8List.fromList(List.filled(24, 9)),
      );

  @override
  Uint8List decryptSync(Uint8List cipher, Uint8List key, Uint8List nonce) =>
      cipher;
}
