import 'dart:io';

import 'package:ente_frb/accounts.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/user_details.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/accounts.dart';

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
        if (request.headers.value('X-Auth-Token') != 'token') {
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
      final client = createAccountsClient(
        config: AccountsClientConfig(
          origin: 'http://127.0.0.1:${server.port}',
          clientPackage: 'io.ente.photos',
        ),
      );
      addTearDown(client.dispose);
      final details = UserDetails.fromJson(
        await client.accountDetailsJson(token: 'token'),
      );
      expect(details.fileCount, 9);
      expect(details.referralStorageCap, 10);
      expect(details.subscription.period, 'year');
      expect(details.profileData!.isEmailMFAEnabled, isTrue);
      expect(details.profileData!.isTwoFactorEnabled, isFalse);
      await expectLater(
        client.accountDetailsJson(token: 'invalid'),
        throwsA(const AccountsError.sessionInvalid()),
      );
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
