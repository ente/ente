import 'dart:convert';
import 'dart:io';

import 'package:ente_frb/accounts.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/family.dart' as family;

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'manages family through the generated Dart bindings',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final requests = <List<Object?>>[];
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final body = await utf8.decoder.bind(request).join();
        requests.add([
          request.method,
          request.uri.path,
          body.isEmpty ? null : jsonDecode(body),
        ]);
        if (request.headers.value('X-Auth-Token') != 'test-token') {
          request.response.statusCode = HttpStatus.unauthorized;
        } else if (body.contains('missing@example.com')) {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      final session = openTestSession(server.port);
      addTearDown(session.dispose);
      const id = '12345678-1234-4234-8234-123456789abc';

      await family.create(session: session);
      await family.invite(session: session, email: 'member@example.com');
      await family.setStorageLimit(session: session, id: id, limit: 123);
      await family.setStorageLimit(session: session, id: id, limit: null);
      await family.revokeInvite(session: session, id: id);
      await family.removeMember(session: session, id: id);
      await family.leave(session: session);
      await expectLater(
        family.invite(session: session, email: 'missing@example.com'),
        throwsA(const AccountsError.notRegistered()),
      );
      expect(requests, [
        ['POST', '/family/create', null],
        [
          'POST',
          '/family/add-member',
          {'email': 'member@example.com'},
        ],
        [
          'POST',
          '/family/modify-storage',
          {'id': id, 'storageLimit': 123},
        ],
        [
          'POST',
          '/family/modify-storage',
          {'id': id, 'storageLimit': null},
        ],
        ['DELETE', '/family/revoke-invite/$id', null],
        ['DELETE', '/family/remove-member/$id', null],
        ['DELETE', '/family/leave', null],
        [
          'POST',
          '/family/add-member',
          {'email': 'missing@example.com'},
        ],
      ]);
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
