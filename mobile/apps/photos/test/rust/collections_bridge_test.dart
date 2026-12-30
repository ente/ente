import 'dart:convert';
import 'dart:io';

import 'package:ente_frb/session.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/api/collection/user.dart';
import 'package:photos/services/collections_service.dart';
import 'package:photos/src/rust/api/share_api.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/accounts.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/collections.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/recovery.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/session.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  if (library.isNotEmpty) {
    setUpAll(
      () => EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library)),
    );
  }

  test(
    'responds to one album and only sends the preference on approval',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final session = openTestSession(server.port);
      addTearDown(session.dispose);
      var status = HttpStatus.ok;
      late String path;
      late Object? body;
      server.listen((request) async {
        expect(request.method, 'POST');
        path = request.uri.path;
        body = jsonDecode(await utf8.decodeStream(request));
        request.response.statusCode = status;
        await request.response.close();
      });

      final service = CollectionsService.instance;
      final original = service.shareRequestSession;
      service.shareRequestSession = () => session;
      addTearDown(() => service.shareRequestSession = original);
      final invitation = (
        inviter: User(id: 2, email: 'ivy@example.com'),
        collectionID: 10,
        albumName: 'Camping',
      );
      const album = {
        'inviterUserID': 2,
        'collectionIDs': [10],
      };
      for (final future in [false, true]) {
        await service.respondToCollectionShareRequest(
          invitation,
          accept: true,
          autoAcceptFuture: future,
        );
        expect(path, '/collections/share-requests/accept');
        expect(body, {...album, 'autoAcceptFuture': future});
      }
      await service.respondToCollectionShareRequest(
        invitation,
        accept: false,
        autoAcceptFuture: true,
      );
      expect(path, '/collections/share-requests/decline');
      expect(body, album);

      status = HttpStatus.forbidden;
      await expectLater(
        service.respondToCollectionShareRequest(
          invitation,
          accept: false,
          autoAcceptFuture: false,
        ),
        throwsA(isA<SessionError>()),
      );
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );

  test(
    'opens, checks and seals album keys through the generated Dart bindings',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          request.method == 'GET'
              ? '{"encryptedChallenge": "vNdW+s1fcz+1MHZrZqMh3pFfBURyqL382UFy6npCSSpdd5gMS/E4ydLnU75odVRLcCUT9Vv6zrBC9RS0HQ=="}'
              : await utf8.decodeStream(request),
        );
        await request.response.close();
      });
      final session = openTestSession(server.port);
      final collectionKey = Uint8List.fromList(List.generate(32, (i) => i));
      Uint8List open(Session session, int ownerId, SealedCollectionKey key) =>
          openCollectionKey(
            session: session,
            stored: StoredCollectionKey(
              collectionId: 9,
              ownerId: ownerId,
              encryptedKey: key.encryptedKey,
              pqEncryptedKey: key.pqEncryptedKey,
            ),
          );

      expect(
        openCollectionKey(
          session: session,
          stored: const StoredCollectionKey(
            collectionId: 9,
            ownerId: 1,
            encryptedKey:
                'athNZeE8XsBzeJhl09UB+cKjHezWr/00EMraC4CKM5MfV0dR5h+himVxyhDsAe4e',
            keyDecryptionNonce: 'BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH',
          ),
        ),
        collectionKey,
      );
      final locked = lockCollectionKey(
        session: session,
        collectionKey: collectionKey,
      );
      expect(
        openCollectionKey(
          session: session,
          stored: StoredCollectionKey(
            collectionId: 9,
            ownerId: 1,
            encryptedKey: locked.encryptedKey,
            keyDecryptionNonce: locked.keyDecryptionNonce,
            kekEncryptedKey: locked.kekEncryptedKey,
            kekKeyDecryptionNonce: locked.kekKeyDecryptionNonce,
          ),
        ),
        collectionKey,
      );

      const encryptedName = '9ElTTtvvrRTmpNo24jd02ybjLuo=';
      const nameDecryptionNonce = 'mkU0QljroBxLehLNbk79eXQ0YCZvf8Tj';
      final sealed = sealCollectionKey(
        session: session,
        collectionId: 9,
        collectionKey: collectionKey,
        encryptedName: encryptedName,
        nameDecryptionNonce: nameDecryptionNonce,
        recipientPublicKey: 'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
      );
      expect(sealed.pqEncryptedKey, isNull);
      expect(open(session, 2, sealed), collectionKey);
      final service = CollectionsService.instance;
      final original = service.shareRequestSession;
      var sessionLookups = 0;
      service.shareRequestSession = () {
        sessionLookups++;
        return session;
      };
      addTearDown(() => service.shareRequestSession = original);
      expect(service.decryptPendingShares(const []), isEmpty);
      final invitation = service.decryptPendingShares([
        <String, dynamic>{},
        {
          'id': 9,
          'type': 'album',
          'owner': {'id': 2, 'email': 'owner@example.org'},
          'invitedBy': {'id': 3, 'email': 'admin@example.org'},
          'updationTime': 60,
          'encryptedName': encryptedName,
          'nameDecryptionNonce': nameDecryptionNonce,
          'encryptedKey': sealed.encryptedKey,
        },
      ]).single;
      expect(sessionLookups, 1);
      expect(invitation.albumName, 'Trip');
      expect(invitation.ownerId, 2);
      expect(invitation.inviterEmail, 'admin@example.org');
      expect(
        () => decryptPendingShare(session: session, shareJson: '{}'),
        throwsA(isA<SessionError>()),
      );
      expect(
        open(
          session,
          2,
          sealCollectionKeyForSelf(
            session: session,
            collectionId: 9,
            collectionKey: collectionKey,
          ),
        ),
        collectionKey,
      );
      ensureCollectionKeyShareable(
        session: session,
        collectionId: 9,
        collectionKey: collectionKey,
        encryptedName: encryptedName,
        nameDecryptionNonce: nameDecryptionNonce,
      );
      expect(
        () => ensureCollectionKeyShareable(
          session: session,
          collectionId: 9,
          collectionKey: collectionKey,
        ),
        throwsA(isA<CollectionsError_KeyNotShareable>()),
      );
      expect(
        () => sealCollectionKey(
          session: session,
          collectionId: 9,
          collectionKey: Uint8List(32),
          encryptedName: encryptedName,
          nameDecryptionNonce: nameDecryptionNonce,
          recipientPublicKey: 'pOCSkrZRwni5dyxWn1+puxPZBrRqtoyd+dwrRAn4ogk=',
        ),
        throwsA(isA<CollectionsError_KeyNotShareable>()),
      );
      expect(() => open(session, 1, sealed), throwsA(isA<CollectionsError>()));

      final classicalID = ownVerificationId(session: session);
      final saved = (await requestPqKey(session: session))!;
      final relaunched = openTestSession(server.port, pqKeyAttributes: saved);
      expect(acceptsPq(session: relaunched), isTrue);
      expect(ownVerificationId(session: relaunched), isNot(classicalID));
      final pqCopy = SealedCollectionKey(
        pqEncryptedKey: sealCollectionKeyForSelf(
          session: relaunched,
          collectionId: 9,
          collectionKey: collectionKey,
        ).pqEncryptedKey!,
      );
      expect(() => open(session, 2, pqCopy), throwsA(isA<CollectionsError>()));
      expect(open(relaunched, 2, pqCopy), collectionKey);
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
