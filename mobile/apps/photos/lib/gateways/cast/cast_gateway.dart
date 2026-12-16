import "package:photos/service_locator.dart";
import "package:photos/services/authenticated_session.dart";
import "package:photos/src/rust/api/cast_api.dart";

class CastGateway {
  const CastGateway();

  Future<String?> pair(String code, int collectionID) async {
    final collection = collectionsService.getCollectionByID(collectionID);
    return pairCast(
      session: authenticatedSession(),
      code: code,
      collectionId: collectionID,
      collectionKey: collectionsService.getCollectionKey(collectionID),
      encryptedName: collection?.encryptedName,
      nameDecryptionNonce: collection?.nameDecryptionNonce,
    );
  }

  Future<List<CastSession>> getAllCastSessions() async =>
      listCastSessions(session: authenticatedSession());

  Future<void> revokeAllTokens() async =>
      revokeAllCastSessions(session: authenticatedSession());

  Future<void> revokeSessionByID(String deviceID) async =>
      revokeCastSession(session: authenticatedSession(), deviceId: deviceID);
}
