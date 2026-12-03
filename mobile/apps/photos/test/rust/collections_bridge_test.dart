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
    'opens, checks and seals album keys through the generated Dart bindings',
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

      const encryptedName = '9ElTTtvvrRTmpNo24jd02ybjLuo=';
      const nameDecryptionNonce = 'mkU0QljroBxLehLNbk79eXQ0YCZvf8Tj';
      final sealed = sealCollectionKey(
        session: session,
        collectionKey: collectionKey,
        encryptedName: encryptedName,
        nameDecryptionNonce: nameDecryptionNonce,
        recipientPublicKey: 'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
      );
      expect(
        openCollectionKey(session: session, ownerId: 2, encryptedKey: sealed),
        collectionKey,
      );
      expect(
        openCollectionKey(
          session: session,
          ownerId: 2,
          encryptedKey: sealCollectionKeyForSelf(
            session: session,
            collectionKey: collectionKey,
          ),
        ),
        collectionKey,
      );
      ensureCollectionKeyShareable(
        session: session,
        collectionKey: collectionKey,
        encryptedName: encryptedName,
        nameDecryptionNonce: nameDecryptionNonce,
      );
      expect(
        () => ensureCollectionKeyShareable(
          session: session,
          collectionKey: collectionKey,
        ),
        throwsA(isA<CollectionsError_KeyNotShareable>()),
      );
      expect(
        () => sealCollectionKey(
          session: session,
          collectionKey: Uint8List(32),
          encryptedName: encryptedName,
          nameDecryptionNonce: nameDecryptionNonce,
          recipientPublicKey: 'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
        ),
        throwsA(isA<CollectionsError_KeyNotShareable>()),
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
