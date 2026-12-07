import 'dart:io';

import 'package:ente_frb/accounts.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/recovery.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'derives verification words through the generated Dart bindings',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));

      expect(
        verificationId(
          publicKey: 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=',
        ),
        'glide hover engage snow drip rebuild dust enhance emerge talk nothing '
        'paper donkey false impact grant ready earn vacant idle like twist '
        'drop planet',
      );
      expect(
        () => verificationId(publicKey: 'not base64'),
        throwsA(isA<AccountsError>()),
      );
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
