import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/services/pending_uploads_service.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/session.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  group(
    'pending uploads through Rust',
    () {
      late HttpServer server;
      late PendingUploadsService service;

      setUpAll(
        () =>
            EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library)),
      );
      setUp(() async {
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final session = openTestSession(server.port);
        addTearDown(session.dispose);
        service = PendingUploadsService(() => session, (_) => Uint8List(32));
      });

      test(
        'keeps a guest photo with corrupt private metadata and skips a bad key',
        () async {
          server.listen((request) async {
            expect(request.uri.path, '/collections/v2/diff');
            expect(request.uri.queryParameters['includePending'], 'true');
            request.response
              ..headers.contentType = ContentType.json
              ..write(
                jsonEncode({
                  'diff': [
                    {
                      ..._photo,
                      'magicMetadata': {'header': 'broken', 'data': 'broken'},
                    },
                    {
                      ..._photo,
                      'id': 9,
                      'collectionAddedAt': 20,
                      'magicMetadata': {'data': 'broken'},
                    },
                    {..._photo, 'id': 8, 'encryptedKey': 'invalid'},
                  ],
                  'hasMore': false,
                }),
              );
            await request.response.close();
          });

          final uploads = await service.load(42);
          expect(uploads.map((upload) => upload.file.uploadedFileID), [7, 9]);
          final upload = uploads.first;
          expect(upload.createdAt, 30);
          final file = upload.file;
          expect(file.localID, isNull);
          expect(file.title, 'sample.jpg');
          expect(file.caption, 'guest caption');
          expect(file.pubMmdVersion, 2);
          expect(file.fileSize, 123);
          expect(file.encryptedKey, _photo['encryptedKey']);
          expect(file.thumbnailDecryptionHeader, 'thumb');
          expect(file.fileDecryptionHeader, 'original');
        },
      );

      test('retries only the outstanding approval before rejecting', () async {
        final requests = <(String, List<int>)>[];
        server.listen((request) async {
          final body =
              jsonDecode(await utf8.decodeStream(request))
                  as Map<String, dynamic>;
          expect(body['collectionID'], 42);
          requests.add((
            request.uri.path,
            List<int>.from(body['fileIDs'] as List),
          ));
          if (requests.length == 2) {
            request.response.statusCode = HttpStatus.forbidden;
          }
          await request.response.close();
        });

        final queue = ReviewQueue();
        final ids = List.generate(1001, (i) => i + 1);
        for (final id in ids) {
          queue.choose(id, ReviewChoice.approve);
        }
        queue.choose(1002, ReviewChoice.reject);

        Future<void> send() async {
          for (final choice in ReviewChoice.values) {
            final selected = queue.choices.entries
                .where((entry) => entry.value == choice)
                .map((entry) => entry.key)
                .toList();
            await for (final batch in service.submit(42, choice, selected)) {
              queue.remove(batch);
            }
          }
        }

        await expectLater(send(), throwsA(isA<SessionError>()));
        expect(queue.choices, {
          1001: ReviewChoice.approve,
          1002: ReviewChoice.reject,
        });
        await send();
        expect(queue.choices, isEmpty);
        expect(requests.map((r) => r.$1), [
          '/collections/pending-files/approve',
          '/collections/pending-files/approve',
          '/collections/pending-files/approve',
          '/collections/pending-files/reject',
        ]);
        expect(requests.map((r) => r.$2), [
          ids.take(1000),
          [1001],
          [1001],
          [1002],
        ]);
      });
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}

const _photo = {
  'id': 7,
  'collectionID': 42,
  'ownerID': 1,
  'isDeleted': false,
  'moderationStatus': 'PENDING',
  'collectionAddedAt': 30,
  'updationTime': 35,
  'encryptedKey':
      'YVDkW9fsFfsA2Giv/i4jrsc/uv7/hM8t6t/23UP1lVZsBLzWuCjqsUTzppL2QSZ8',
  'keyDecryptionNonce': 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
  'file': {'decryptionHeader': 'original'},
  'thumbnail': {'decryptionHeader': 'thumb'},
  'info': {'fileSize': 123},
  'metadata': {
    'decryptionHeader': '8IqAGIAxeqX08RcczwlrkmrHXzm5VrCy',
    'encryptedData':
        'erzoaIQnDakXJcSqNs8WfoCzkvYjdSig/gcpRQ4e5TIKLPzIBKLJDnFVH7DZrBHzQlM7vybH7lFZ9rmZeg4kaokR1Flj8Q==',
  },
  'pubMagicMetadata': {
    'version': 2,
    'header': 'lWUOkBcSbIZOkZ9bK/GjFcmun97h7JYk',
    'data': 'UW6rppKWBbVhFlRTd7t6m01xtqeJZnMaVETNh5defIUqxjBXjvZICvTbrQE=',
  },
};
