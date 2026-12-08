import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/services/remote_icon_service.dart';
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
        'My Service',
        'alice@example.com',
        'https://user@example.com',
        'https://example.com:8443',
        '127.0.0.1',
        '[::1]',
        'service.local',
        'db.internal',
        'host.123',
        'icons.ente.com',
        'icons.ente.io',
        'icons.ente-dev.com',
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
    late Directory tempDir;
    late Directory cacheDir;
    late HttpServer server;
    late String endpoint;
    late List<String> requests;
    late List<bool> seenAuth;
    late List<bool> seenCookie;
    late Uint8List activeKey;
    late int keyDeleteCalls;

    void configure({FutureOr<Uint8List?> Function()? keyOverride}) {
      RemoteIconService.instance.configureForTesting(
        cacheDirProvider: () async => tempDir,
        cacheKeyProvider: () async =>
            keyOverride != null ? await keyOverride() : activeKey,
        cacheKeyDeleter: () async {
          keyDeleteCalls++;
        },
        endpoint: endpoint,
      );
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('auth_remote_icon_');
      cacheDir = Directory('${tempDir.path}/remote_icons');
      requests = <String>[];
      seenAuth = <bool>[];
      seenCookie = <bool>[];
      activeKey = _keyA;
      keyDeleteCalls = 0;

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
        } else {
          req.response.statusCode = 404;
        }
        await req.response.close();
      });

      configure();
    });

    tearDown(() async {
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
        expect(results[0], _validPng);
        expect(results[1], _validPng);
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
          _validPng,
        );
        expect(requests, ['/v1/ente.io']);
      },
      skip: rustTestSkipReason,
    );

    test(
      'serves from memory without writing to disk when cache key is missing',
      () async {
        configure(keyOverride: () => null);
        expect(
          await RemoteIconService.instance.fetchIcon('ente.io'),
          _validPng,
        );
        expect(await cacheDir.exists(), isFalse);
      },
      skip: rustTestSkipReason,
    );

    test(
      'clearAllCache and disabling PreferenceService flag wipe disk cache and key',
      () async {
        expect(
          await RemoteIconService.instance.fetchIcon('ente.io'),
          _validPng,
        );
        expect(await cacheDir.exists(), isTrue);

        await RemoteIconService.instance.clearAllCache(clearKey: true);
        expect(await cacheDir.exists(), isFalse);
        expect(keyDeleteCalls, 1);

        expect(
          await RemoteIconService.instance.fetchIcon('host2.example'),
          _validPng,
        );
        expect(await cacheDir.exists(), isTrue);

        SharedPreferences.setMockInitialValues({});
        await PreferenceService.instance.init();
        await PreferenceService.instance.setShouldFetchRemoteIcons(false);
        expect(await cacheDir.exists(), isFalse);
        expect(keyDeleteCalls, 2);
      },
      skip: rustTestSkipReason,
    );

    test(
      'clearAllCache invalidates an in-flight cache initialization',
      () async {
        final keyCompleter = Completer<Uint8List?>();
        configure(keyOverride: () => keyCompleter.future);

        final pendingFetch = RemoteIconService.instance.fetchIcon('ente.io');
        await Future<void>.delayed(Duration.zero);

        await RemoteIconService.instance.clearAllCache(clearKey: true);
        keyCompleter.complete(activeKey);

        expect(await pendingFetch, isNull);
        expect(requests, isEmpty);
        expect(await cacheDir.exists(), isFalse);
      },
      skip: rustTestSkipReason,
    );
  });
}
