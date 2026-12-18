import 'dart:io';
import 'dart:typed_data';

import 'package:ente_frb/accounts.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/core/error-reporting/super_logging.dart';
import 'package:photos/src/rust/api/ml_db_api.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/contacts.dart'
    as contacts;

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'preserves and filters Rust network errors through the generated bridge',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));

      final closedSocket = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final closedPort = closedSocket.port;
      await closedSocket.close();
      final closedSession = openTestSession(closedPort);
      addTearDown(closedSession.dispose);

      var statusCode = HttpStatus.internalServerError;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.statusCode = statusCode;
        await request.response.close();
      });
      final httpSession = openTestSession(server.port);
      addTearDown(httpSession.dispose);

      final tempDir = Directory.systemTemp.createTempSync('ml_db_bridge_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));
      final mlStore = await MlStore.open(
        path: '${tempDir.path}/ml.db',
        precision: VectorPrecision.int8,
      );
      addTearDown(mlStore.dispose);

      Future<Object> expectThrowsError(Future<Object?> future) async {
        try {
          await future;
        } catch (error) {
          return error;
        }
        fail('Expected future to throw');
      }

      final hydrateFiles = [
        HydrationRequest(
          fileId: 1,
          key: Uint8List(32),
          faces: true,
          clip: false,
        ),
      ];

      final accountNetworkError = await expectThrowsError(
        closedSession.accountDetailsJson(),
      );
      expect(accountNetworkError, isA<AccountsError_Network>());
      expect(SuperLogging.shouldSkipSentry(accountNetworkError), isTrue);

      final contactsNetworkError = await expectThrowsError(
        contacts.getDiff(session: closedSession, sinceTime: 0, limit: 10),
      );
      expect(contactsNetworkError, isA<contacts.ContactsError_Network>());
      expect(SuperLogging.shouldSkipSentry(contactsNetworkError), isTrue);

      final mlNetworkError = await expectThrowsError(
        mlStore.hydrate(session: closedSession, files: hydrateFiles),
      );
      expect(mlNetworkError, isA<MlDbError_Network>());
      expect(SuperLogging.shouldSkipSentry(mlNetworkError), isTrue);

      final accountHttpError = await expectThrowsError(
        httpSession.accountDetailsJson(),
      );
      expect(accountHttpError, isA<AccountsError_Other>());
      expect(SuperLogging.shouldSkipSentry(accountHttpError), isFalse);

      final contactsHttpError = await expectThrowsError(
        contacts.getDiff(session: httpSession, sinceTime: 0, limit: 10),
      );
      expect(contactsHttpError, isA<contacts.ContactsError_Other>());
      expect(SuperLogging.shouldSkipSentry(contactsHttpError), isFalse);

      final mlHttpError = await expectThrowsError(
        mlStore.hydrate(session: httpSession, files: hydrateFiles),
      );
      expect(mlHttpError, isA<MlDbError_Other>());
      expect(SuperLogging.shouldSkipSentry(mlHttpError), isFalse);

      statusCode = HttpStatus.forbidden;
      final mlForbiddenError = await expectThrowsError(
        mlStore.hydrate(session: httpSession, files: hydrateFiles),
      );
      expect(mlForbiddenError, isA<MlDbError_Forbidden>());
      expect(SuperLogging.shouldSkipSentry(mlForbiddenError), isFalse);
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
