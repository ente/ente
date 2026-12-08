import 'dart:convert';
import 'dart:typed_data';

import 'package:ente_auth/src/rust/api/watch_api.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/rust.dart';

void main() {
  final skipReason = rustTestSkipReason;
  if (skipReason != null) {
    test('watch bridge', () {}, skip: skipReason);
    return;
  }

  setUpAll(initializeTestRust);

  test(
    'publishes compatible accounts and identifies skipped accounts',
    () async {
      final publicKey = Uint8List(1216)..[1184] = 9;
      final statuses = [
        WatchSeenStatus(
          connected: true,
          data: Uint8List.fromList(
            utf8.encode(
              jsonEncode({
                'version': 2,
                'enrollment': {'publicKey': base64Encode(publicKey)},
              }),
            ),
          ),
        ),
      ];
      final initial = await watchRefresh(epoch: 'vault', statuses: statuses);
      final id = initial.requestId!;
      final approved = await watchApprove(
        epoch: 'vault',
        statuses: statuses,
        enrollmentId: id,
      );
      final published = await watchPublish(
        record: approved.record,
        epoch: 'vault',
        statuses: statuses,
        enrollmentId: id,
        vaultEpoch: 'vault',
        codes: [
          WatchCode(
            id: 'test',
            record: jsonEncode('otpauth://totp/test?secret=A'),
          ),
          WatchCode(
            id: 'counter',
            record: jsonEncode('otpauth://hotp/counter?secret=MY'),
          ),
          WatchCode(
            id: 'invalid',
            record: jsonEncode('otpauth://totp/invalid?secret=MZX'),
          ),
        ],
      );
      expect(published.update.envelope, isNotNull);
      expect(published.omitted, ['counter', 'invalid']);
    },
  );
}
