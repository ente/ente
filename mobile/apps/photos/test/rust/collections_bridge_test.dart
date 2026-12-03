import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/collections.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'opens and seals album keys through the generated Dart bindings',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final session = openTestSession(0);
      final collectionKey = Uint8List.fromList(List.generate(32, (i) => i));

      expect(
        openCollectionKey(
          session: session,
          ownerId: 1,
          encryptedKey:
              'athNZeE8XsBzeJhl09UB+cKjHezWr/00EMraC4CKM5MfV0dR5h+himVxyhDsAe4e',
          keyDecryptionNonce: 'BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH',
        ),
        collectionKey,
      );

      final sealed = sealCollectionKey(
        collectionKey: collectionKey,
        recipientPublicKey: 'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
      );
      expect(
        openCollectionKey(session: session, ownerId: 2, encryptedKey: sealed),
        collectionKey,
      );
      expect(
        () => openCollectionKey(
          session: session,
          ownerId: 1,
          encryptedKey: sealed,
        ),
        throwsA(isA<CollectionsError>()),
      );
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
