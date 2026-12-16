import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/src/rust/api/cast_api.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/session.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  test(
    'Cast rejects invalid inputs and handles older Museum responses',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <(String, String)>[];
      server.listen((request) async {
        requests.add((request.method, request.uri.path));
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch (request.uri.path) {
          case '/cast/device-info/ABC403':
            response.statusCode = HttpStatus.forbidden;
          case '/cast/device-info/ABC123':
            response.write(
              '{"publicKey":"pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk="}',
            );
          case '/cast/cast-data':
            response.write('{}');
          default:
            response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      });
      final session = openTestSession(server.port);
      addTearDown(session.dispose);
      final key = Uint8List.fromList(List.generate(32, (i) => i));
      Future<String?> pair(String code, Uint8List collectionKey) => pairCast(
        session: session,
        code: code,
        collectionId: 9,
        collectionKey: collectionKey,
        encryptedName: '9ElTTtvvrRTmpNo24jd02ybjLuo=',
        nameDecryptionNonce: 'mkU0QljroBxLehLNbk79eXQ0YCZvf8Tj',
      );

      await expectLater(
        revokeCastSession(session: session, deviceId: 'invalid'),
        throwsA(isA<SessionError>()),
      );
      await expectLater(
        pair('', key),
        throwsA(isA<CastPairError_DeviceNotFound>()),
      );
      await expectLater(
        pair('ABC123', Uint8List(32)),
        throwsA(isA<CastPairError_Other>()),
      );
      expect(requests, isEmpty);
      await expectLater(
        pair('ABC403', key),
        throwsA(isA<CastPairError_IpMismatch>()),
      );
      expect(await pair('ABC123', key), isNull);
      expect(requests, [
        ('GET', '/cast/device-info/ABC403'),
        ('GET', '/cast/device-info/ABC123'),
        ('POST', '/cast/cast-data'),
      ]);
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
