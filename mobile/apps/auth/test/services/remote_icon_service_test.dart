import 'dart:convert';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_crypto_api/ente_crypto_api.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/rust.dart';

final Uint8List _validPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

final Uint8List _keyA = Uint8List.fromList(
  List<int>.generate(32, (i) => i + 1),
);

Future<List<File>> _cacheFiles(Directory cacheDir) =>
    cacheDir.list().where((e) => e is File).cast<File>().toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeTestRust);

  test(
    'extractRemoteIconHost normalizes domains and rejects non-public inputs via Rust',
    () {
      expect(extractRemoteIconHost('GitHub.com'), 'github.com');
      expect(
        extractRemoteIconHost('https://Accounts.Google.com/signin?x=1'),
        'accounts.google.com',
      );
      expect(extractRemoteIconHost('bücher.example'), 'xn--bcher-kva.example');

      for (final invalid in [
        '',
        '   ',
        'ente',
        'example.c',
        'foo://GitHub.com',
        'My Service',
        'alice@example.com',
        'https://user@example.com',
        'https://example.com:8443',
        '127.0.0.1',
        '[::1]',
        'service.local',
        'db.internal',
        'host.123',
      ]) {
        expect(
          extractRemoteIconHost(invalid),
          isNull,
          reason: 'Expected null for $invalid',
        );
      }
    },
  );

  group('RemoteIconService', () {
    const secureStorageChannel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );

    late Directory tempDir;
    late Directory cacheDir;
    late HttpServer server;
    late String endpoint;
    late List<String> requests;
    late List<bool> seenAuth;
    late List<bool> seenCookie;

    void openCache() {
      RemoteIconService.instance.openForTesting(
        cacheDir: cacheDir.path,
        key: _keyA,
        endpoint: endpoint,
      );
    }

    setUp(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, (_) async => null);
      tempDir = await Directory.systemTemp.createTemp('auth_remote_icon_');
      cacheDir = Directory('${tempDir.path}/remote_icons');
      requests = <String>[];
      seenAuth = <bool>[];
      seenCookie = <bool>[];

      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      endpoint = 'http://127.0.0.1:${server.port}';
      server.listen((req) async {
        requests.add(req.uri.path);
        seenAuth.add(req.headers['authorization'] != null);
        seenCookie.add(req.headers['cookie'] != null);

        if (req.uri.path == '/v1/ente.io' ||
            req.uri.path == '/v1/host2.example') {
          req.response.statusCode = 200;
          req.response.headers.contentType = ContentType('image', 'png');
          req.response.add(_validPng);
        } else if (req.uri.path == '/v1/down.example') {
          req.response.statusCode = 503;
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      openCache();
    });

    tearDown(() async {
      RemoteIconService.instance.resetForTesting();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(secureStorageChannel, null);
      await server.close(force: true);
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'deduplicates concurrent fetches, encrypts on disk with keyed filename, and decrypts across clearCache',
      () async {
        final results = await Future.wait([
          RemoteIconService.instance.fetchIcon('Ente.io'),
          RemoteIconService.instance.fetchIcon('https://ente.io/login'),
        ]);
        expect(
          results[0],
          isA<icons_api.IconFetchResult_Found>().having(
            (r) => r.bytes,
            'bytes',
            _validPng,
          ),
        );
        expect(
          results[1],
          isA<icons_api.IconFetchResult_Found>().having(
            (r) => r.bytes,
            'bytes',
            _validPng,
          ),
        );
        expect(requests, ['/v1/ente.io']);
        expect(seenAuth, [false]);
        expect(seenCookie, [false]);
        expect(RemoteIconService.instance.getCachedSync('ente.io'), _validPng);

        final files = await _cacheFiles(cacheDir);
        expect(files.length, 1);
        final cachedFile = files.single;
        final fileName = cachedFile.uri.pathSegments.last;
        expect(fileName, matches(RegExp(r'^[0-9a-f]{64}\.enc$')));
        expect(fileName.contains('ente.io'), isFalse);

        final onDiskBytes = await cachedFile.readAsBytes();
        expect(onDiskBytes.length, greaterThan(_validPng.length));
        expect(onDiskBytes.sublist(0, 4), isNot(_validPng.sublist(0, 4)));
        expect(String.fromCharCodes(onDiskBytes).contains('ente.io'), isFalse);

        RemoteIconService.instance.clearCache();
        expect(RemoteIconService.instance.getCachedSync('ente.io'), isNull);
        expect(
          await RemoteIconService.instance.fetchIcon('ente.io'),
          isA<icons_api.IconFetchResult_Found>().having(
            (r) => r.bytes,
            'bytes',
            _validPng,
          ),
        );
        expect(requests, ['/v1/ente.io']);
      },
      skip: rustTestSkipReason,
    );

    test(
      'returns Missing and Unavailable states with failure backoff',
      () async {
        expect(
          await RemoteIconService.instance.fetchIcon('missing.example'),
          isA<icons_api.IconFetchResult_Missing>(),
        );
        expect(
          await RemoteIconService.instance.fetchIcon('down.example'),
          isA<icons_api.IconFetchResult_Unavailable>(),
        );
        expect(
          await RemoteIconService.instance.fetchIcon('down.example'),
          isA<icons_api.IconFetchResult_Unavailable>(),
        );
        expect(requests, ['/v1/missing.example', '/v1/down.example']);

        expect(
          await RemoteIconService.instance.fetchIcon(
            'down.example',
            bypassBackoff: true,
          ),
          isA<icons_api.IconFetchResult_Unavailable>(),
        );
        expect(requests, [
          '/v1/missing.example',
          '/v1/down.example',
          '/v1/down.example',
        ]);
      },
      skip: rustTestSkipReason,
    );

    test(
      'closeAndClear and disabling PreferenceService flag wipe disk cache',
      () async {
        expect(
          await RemoteIconService.instance.fetchIcon('ente.io'),
          isA<icons_api.IconFetchResult_Found>(),
        );
        expect(await cacheDir.exists(), isTrue);

        await RemoteIconService.instance.closeAndClear();
        expect(await cacheDir.exists(), isFalse);
        expect(
          await RemoteIconService.instance.fetchIcon('ente.io'),
          isA<icons_api.IconFetchResult_Unavailable>(),
        );

        openCache();
        expect(
          await RemoteIconService.instance.fetchIcon('host2.example'),
          isA<icons_api.IconFetchResult_Found>(),
        );
        expect(await cacheDir.exists(), isTrue);

        SharedPreferences.setMockInitialValues({});
        await PreferenceService.instance.init();
        await PreferenceService.instance.setShouldFetchRemoteIcons(false);
        expect(await cacheDir.exists(), isFalse);
      },
      skip: rustTestSkipReason,
    );
  });

  group('RemoteIconService lifecycle', () {
    const secureStorageChannel = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    const pathsChannel = MethodChannel('plugins.flutter.io/path_provider');

    late Directory root;
    late Map<String, String> secureValues;
    late bool failKeyRead;

    setUp(() async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      registerCryptoApi(_TestCrypto());
      root = await Directory.systemTemp.createTemp('auth_remote_lifecycle_');
      secureValues = <String, String>{};
      failKeyRead = false;

      messenger.setMockMethodCallHandler(pathsChannel, (_) async => root.path);
      messenger.setMockMethodCallHandler(secureStorageChannel, (call) async {
        final arguments = call.arguments as Map;
        final key = arguments['key'] as String?;
        if (failKeyRead &&
            call.method == 'read' &&
            key == Configuration.remoteIconCacheKeyKey) {
          throw PlatformException(code: 'unavailable');
        }
        switch (call.method) {
          case 'read':
            return secureValues[key];
          case 'write':
            secureValues[key!] = arguments['value'] as String;
          case 'delete':
            secureValues.remove(key);
          case 'containsKey':
            return secureValues.containsKey(key);
        }
        return null;
      });

      SharedPreferences.setMockInitialValues({});
      await Configuration.instance.init([]);
      await PreferenceService.instance.init();
      RemoteIconService.instance.resetForTesting();
    });

    tearDown(() async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      RemoteIconService.instance.resetForTesting();
      messenger.setMockMethodCallHandler(secureStorageChannel, null);
      messenger.setMockMethodCallHandler(pathsChannel, null);
      if (await root.exists()) {
        await root.delete(recursive: true);
      }
    });

    test(
      'toggle on creates secure-storage key and toggle off wipes key and directory',
      () async {
        await PreferenceService.instance.setShouldFetchRemoteIcons(true);
        final storedKey = secureValues[Configuration.remoteIconCacheKeyKey];
        expect(storedKey, isNotNull);
        expect(base64Decode(storedKey!), hasLength(32));

        final cacheDir = Directory('${root.path}/remote_icons');
        await cacheDir.create(recursive: true);
        final sampleFile = File('${cacheDir.path}/sample.enc');
        await sampleFile.writeAsBytes([1, 2, 3]);

        await PreferenceService.instance.setShouldFetchRemoteIcons(false);
        expect(
          secureValues.containsKey(Configuration.remoteIconCacheKeyKey),
          isFalse,
        );
        expect(await cacheDir.exists(), isFalse);
      },
      skip: rustTestSkipReason,
    );

    test(
      'logout deletes secure-storage key and wipes cache directory',
      () async {
        await PreferenceService.instance.setShouldFetchRemoteIcons(true);
        expect(
          secureValues.containsKey(Configuration.remoteIconCacheKeyKey),
          isTrue,
        );

        final cacheDir = Directory('${root.path}/remote_icons');
        await cacheDir.create(recursive: true);
        await File('${cacheDir.path}/sample.enc').writeAsBytes([1, 2, 3]);

        await Configuration.instance.logout();
        expect(
          secureValues.containsKey(Configuration.remoteIconCacheKeyKey),
          isFalse,
        );
        expect(await cacheDir.exists(), isFalse);
      },
      skip: rustTestSkipReason,
    );

    test(
      'setAuthSecretKey and optForOfflineMode do not touch the icon cache',
      () async {
        SharedPreferences.setMockInitialValues({
          PreferenceService.kShouldFetchRemoteIconsKey: true,
        });
        await PreferenceService.instance.init();

        await Configuration.instance.setAuthSecretKey(base64Encode(_keyA));
        await Configuration.instance.optForOfflineMode();

        expect(
          secureValues.containsKey(Configuration.remoteIconCacheKeyKey),
          isFalse,
        );
        expect(
          await RemoteIconService.instance.fetchIcon('ente.io'),
          isA<icons_api.IconFetchResult_Unavailable>(),
        );
      },
      skip: rustTestSkipReason,
    );

    test(
      'init swallows open failures and leaves website icons unavailable',
      () async {
        SharedPreferences.setMockInitialValues({
          PreferenceService.kShouldFetchRemoteIconsKey: true,
        });
        await PreferenceService.instance.init();
        failKeyRead = true;

        await RemoteIconService.instance.init();

        expect(
          secureValues.containsKey(Configuration.remoteIconCacheKeyKey),
          isFalse,
        );
        expect(
          await RemoteIconService.instance.fetchIcon('ente.io'),
          isA<icons_api.IconFetchResult_Unavailable>(),
        );
      },
      skip: rustTestSkipReason,
    );
  });
}

class _TestCrypto extends Fake implements CryptoApi {
  @override
  Uint8List generateKey() => _keyA;

  @override
  String bin2base64(Uint8List data, {bool urlSafe = false}) =>
      urlSafe ? base64UrlEncode(data) : base64Encode(data);

  @override
  Uint8List base642bin(String value) => base64Decode(value);
}
