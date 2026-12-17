import 'dart:io';

import 'package:ente_frb/accounts.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/user_details.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/accounts.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  test(
    'reads account details and rejects an invalid token through Rust',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final response = request.response;
        if (request.headers.value('X-Auth-Token') != 'test-token') {
          response.statusCode = HttpStatus.unauthorized;
        } else {
          response.headers.contentType = ContentType.json;
          response.write('''{
            "email": "user@example.org", "usage": 1, "fileCount": 9,
            "storageBonus": 0, "referralStorageCap": 10,
            "subscription": {
              "productID": "free", "storage": 100, "expiryTime": 1,
              "originalTransactionID": "", "paymentProvider": "",
              "attributes": {}, "price": "", "period": "year"
            },
            "profileData": {"isEmailMFAEnabled": true, "isTwoFactorEnabled": false}
          }''');
        }
        await response.close();
      });
      final session = openTestSession(server.port);
      addTearDown(session.dispose);
      final details = UserDetails.fromJson(
        await accountDetailsJson(session: session),
      );
      expect(details.fileCount, 9);
      expect(details.referralStorageCap, 10);
      expect(details.subscription.period, 'year');
      expect(details.profileData!.isEmailMFAEnabled, isTrue);
      expect(details.profileData!.isTwoFactorEnabled, isFalse);
      session.updateAuthToken(authToken: 'invalid');
      await expectLater(
        accountDetailsJson(session: session),
        throwsA(const AccountsError.sessionInvalid()),
      );
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
