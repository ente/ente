import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/referrals.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  test(
    'reads, changes and claims referral codes through Rust',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      const earned = 15 << 30;
      var code = 'ORIGINAL';
      var applied = false;
      server.listen((request) async {
        final response = request.response;
        response.headers.contentType = ContentType.json;
        switch ((request.method, request.uri.path)) {
          case ('GET', '/storage-bonus/referral-view'):
            response.write(
              jsonEncode({
                'planInfo': {'isEnabled': true, 'storageInGB': 10},
                'code': code,
                'enableApplyCode': !applied,
                'isFamilyMember': false,
                'claimedStorage': earned,
              }),
            );
          case ('GET', '/storage-bonus/details'):
            response.write(
              jsonEncode({
                'refCount': 2,
                'refUpgradeCount': 1,
                'hasAppliedCode': applied,
              }),
            );
          case ('POST', '/storage-bonus/change-code'):
            final body = jsonDecode(await utf8.decoder.bind(request).join());
            code = body['code'] as String;
          case ('POST', '/storage-bonus/referral-claim'):
            if (request.uri.queryParameters['code'] == 'MISSING') {
              response.statusCode = HttpStatus.notFound;
              response.write(jsonEncode({'code': 'INVALID_CODE'}));
            } else {
              applied = request.uri.queryParameters['code'] == 'FRIEND';
            }
          default:
            response.statusCode = HttpStatus.notFound;
        }
        await response.close();
      });
      final session = openTestSession(server.port);
      addTearDown(session.dispose);
      await changeReferralCode(session: session, code: ' newcode ');
      final view = await getReferralView(session: session);
      expect(view.code, 'NEWCODE');
      expect(view.storageInGb, 10);
      await expectLater(
        claimReferralCode(session: session, code: 'missing'),
        throwsA(const ReferralCodeError.invalid()),
      );
      await claimReferralCode(session: session, code: ' friend ');
      for (final cap in [null, 0, 5 << 30]) {
        final details = await getReferralDetails(
          session: session,
          earnedStorage: view.claimedStorage,
          storageCap: cap,
        );
        expect(details.hasAppliedCode, isTrue);
        expect(details.earnedStorage, earned);
        expect(details.usableStorage, cap);
      }
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
