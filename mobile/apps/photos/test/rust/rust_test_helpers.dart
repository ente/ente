import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ente_frb/session.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/accounts/types.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/session.dart';

Session openTestSession(
  int port, {
  PqKeyAttributes? pqKeyAttributes,
}) => openSession(
  input: OpenSessionInput(
    baseUrl: 'http://127.0.0.1:$port',
    authToken: 'test-token',
    userId: 1,
    masterKey: Uint8List(32),
    keyAttributes: SessionKeyAttributes(
      publicKey: 'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
      encryptedSecretKey:
          '+X2V/HMj8w3AXsDR/40cCYKhGG+xIjoYEY1fhrVki/8lsbbYnoppV9livaNsC7WX',
      secretKeyDecryptionNonce: 'AgICAgICAgICAgICAgICAgICAgICAgIC',
      recoveryKeyEncryptedWithMasterKey:
          'jok1oUB0jgsas9Ske6QuwF0e3qieBz+U7/ls4H+8IvoAiqgtr2AGgrqU4SSFwV4F',
      recoveryKeyDecryptionNonce: 'BAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE',
      pqKeyAttributes: pqKeyAttributes,
    ),
  ),
);

class FakeUserEntityServer {
  final Map<String, Map<String, dynamic>> keys = {};
  final Map<String, Map<String, dynamic>> entities = {};
  int _nextClock = 1;
  int _nextId = 1;
  int keyGets = 0;
  int keyEnsures = 0;
  int conflicts = 0;

  Future<void> handle(HttpRequest request) async {
    final path = request.uri.path;
    final method = request.method;
    if (path == '/user-entity/key' && method == 'GET') {
      keyGets++;
      final type = request.uri.queryParameters['type']!;
      final key = keys[type];
      if (key == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        _writeJson(request.response, key);
      }
    } else if (path == '/user-entity/key/ensure' && method == 'POST') {
      keyEnsures++;
      final body = await _readJson(request);
      final type = body['type'] as String;
      final key = keys.putIfAbsent(
        type,
        () => {
          'userID': 1,
          'type': type,
          'encryptedKey': body['encryptedKey'],
          'header': body['header'],
          'createdAt': _nextClock++,
        },
      );
      _writeJson(request.response, key);
    } else if (path == '/user-entity/entity' && method == 'POST') {
      final body = await _readJson(request);
      final id = (body['id'] as String?) ?? 'e_${_nextId++}';
      final existing = entities[id];
      if (existing != null && existing['isDeleted'] != true) {
        conflicts++;
        request.response.statusCode = HttpStatus.conflict;
      } else {
        final now = _nextClock++;
        final entity = {
          'id': id,
          'userID': 1,
          'type': body['type'],
          'encryptedData': body['encryptedData'],
          'header': body['header'],
          'isDeleted': false,
          'createdAt': existing?['createdAt'] ?? now,
          'updatedAt': now,
        };
        entities[id] = entity;
        _writeJson(request.response, entity);
      }
    } else if (path == '/user-entity/entity' && method == 'PUT') {
      final body = await _readJson(request);
      final id = body['id'] as String;
      final existing = entities[id];
      final expected = body['expectedUpdatedAt'] as int?;
      if (existing == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else if (existing['isDeleted'] == true) {
        request.response.statusCode = HttpStatus.badRequest;
        _writeJson(request.response, {
          'code': 'BAD_REQUEST',
          'message': 'entity is already deleted',
        });
      } else if (expected != null && existing['updatedAt'] != expected) {
        conflicts++;
        request.response.statusCode = HttpStatus.conflict;
      } else {
        final updated = {
          ...existing,
          'encryptedData': body['encryptedData'],
          'header': body['header'],
          'isDeleted': false,
          'updatedAt': _nextClock++,
        };
        entities[id] = updated;
        _writeJson(request.response, updated);
      }
    } else if (path == '/user-entity/entity' && method == 'DELETE') {
      final id = request.uri.queryParameters['id']!;
      final existing = entities[id];
      if (existing == null) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        entities[id] = {
          ...existing,
          'encryptedData': null,
          'header': null,
          'isDeleted': true,
          'updatedAt': _nextClock++,
        };
        request.response.statusCode = HttpStatus.ok;
      }
    } else if (path == '/user-entity/entity/diff' && method == 'GET') {
      final type = request.uri.queryParameters['type']!;
      final since = int.parse(request.uri.queryParameters['sinceTime']!);
      final limit = int.parse(request.uri.queryParameters['limit']!);
      final rows =
          entities.values
              .where(
                (e) => e['type'] == type && (e['updatedAt'] as int) > since,
              )
              .toList()
            ..sort(
              (a, b) =>
                  (a['updatedAt'] as int).compareTo(b['updatedAt'] as int),
            );
      var page = rows.take(limit).toList();
      if (page.length == limit && rows.length > limit) {
        final cutoff = page.last['updatedAt'] as int;
        page = rows.where((e) => (e['updatedAt'] as int) <= cutoff).toList();
      }
      _writeJson(request.response, {'diff': page});
    } else {
      request.response.statusCode = HttpStatus.notFound;
    }
    await request.response.close();
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async =>
      jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;

  void _writeJson(HttpResponse response, Map<String, dynamic> body) {
    response
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
  }
}
