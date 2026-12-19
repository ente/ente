import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/src/rust/api/ml_db_api.dart';
import 'package:photos/src/rust/frb_generated.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'distinguishes a per-file error from a legacy server rejecting the batch',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final directory = await Directory.systemTemp.createTemp('ml-hydration-');
      addTearDown(() => directory.delete(recursive: true));
      final store = await MlStore.open(
        path: '${directory.path}/ml.db',
        precision: VectorPrecision.int8,
      );
      addTearDown(store.dispose);
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final session = openTestSession(server.port);
      addTearDown(session.dispose);
      final requests = <Object?>[];
      server.listen((request) async {
        requests.add(jsonDecode(await utf8.decoder.bind(request).join()));
        request.response.headers.contentType = ContentType.json;
        if (requests.length == 1) {
          request.response.write(
            '{"data":[],"errFileIDs":[2],"pendingIndexFileIDs":[1]}',
          );
        } else {
          request.response.statusCode = HttpStatus.forbidden;
          request.response.write('{}');
        }
        await request.response.close();
      });

      Future<List<HydratedFile>> fetch() => store.hydrate(
        session: session,
        files: [
          for (final id in [1, 2])
            HydrationRequest(
              fileId: id,
              key: Uint8List(32),
              faces: true,
              clip: true,
            ),
        ],
      );
      expect(await fetch(), const [
        HydratedFile(fileId: 1, hydration: Hydration.absent()),
        HydratedFile(fileId: 2, hydration: Hydration.unavailable()),
      ]);
      await expectLater(fetch(), throwsA(isA<MlDbError_Forbidden>()));
      const batch = {
        'type': 'mldata',
        'fileIDs': [1, 2],
        'allowPartial': true,
      };
      expect(requests, [batch, batch]);
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
