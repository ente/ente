import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photos/core/configuration.dart';
import 'package:photos/models/api/collection/user.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/models/metadata/collection_magic.dart';
import 'package:photos/models/metadata/common_keys.dart';
import 'package:photos/services/collections_service.dart';
import 'package:photos/services/hidden_service.dart';
import 'package:photos/src/rust/api/share_api.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform previousPathProvider;

  setUpAll(() async {
    tempDir = await Directory.systemTemp.createTemp('collections_service_');
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _FakePathProvider(tempDir.path);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({Configuration.userIDKey: _ownerId});
    await Configuration.instance.init(await SharedPreferences.getInstance());
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = previousPathProvider;
    await tempDir.delete(recursive: true);
  });

  setUp(() {
    CollectionsService.instance.clearCache();
  });

  tearDown(() {
    CollectionsService.instance.clearCache();
  });

  test('pending shares skip active albums and keep re-invitations', () {
    final service = CollectionsService.instance;
    final active = _collection(id: 1, ownerId: _otherOwnerId);
    final removed = _collection(id: 2, ownerId: _otherOwnerId, isDeleted: true);
    service.collectionIDToCollections[active.id] = active;
    service.collectionIDToCollections[removed.id] = removed;

    final invitations = service.pendingShareRequestsFromSync([
      _invitation(active.id),
      _invitation(removed.id),
      _invitation(3),
    ]).toList();

    expect(invitations.map((r) => r.albumName), ['Album 2', 'Album 3']);
    expect(service.getActiveCollections(), [active]);
    expect(service.getCollectionByID(removed.id), removed);
    expect(service.getCollectionByID(3), isNull);
  });

  test('shared Favorites use the owner name and keep the admin as inviter', () {
    final request = CollectionsService.instance.pendingShareRequestsFromSync([
      _invitation(4, isFavorites: true),
    ]).single;

    expect(request.albumName, "owner's favorites");
    expect(request.inviter.id, 3);
    expect(request.inviter.email, 'admin@example.com');
  });

  test('shared Favorites keep the album name without a usable owner email', () {
    final requests = CollectionsService.instance.pendingShareRequestsFromSync([
      _invitation(4, isFavorites: true, ownerEmail: null),
      _invitation(5, isFavorites: true, ownerEmail: '@example.org'),
    ]);
    expect(requests.map((r) => r.albumName), ['Album 4', 'Album 5']);
  });

  test(
    'archivedOrHiddenCollectionIds and hidden helpers exclude deleted collections',
    () async {
      final service = CollectionsService.instance;
      final activeDefaultHidden = _collection(
        id: 1,
        ownerId: _ownerId,
        subType: subTypeDefaultHidden,
      );
      final deletedDefaultHidden = _collection(
        id: 2,
        ownerId: _ownerId,
        subType: subTypeDefaultHidden,
        isDeleted: true,
      );
      final activeArchived = _collection(
        id: 3,
        ownerId: _ownerId,
        visibility: archiveVisibility,
      );
      final deletedArchived = _collection(
        id: 4,
        ownerId: _ownerId,
        visibility: archiveVisibility,
        isDeleted: true,
      );
      final activeHidden = _collection(
        id: 5,
        ownerId: _ownerId,
        visibility: hiddenVisibility,
      );
      final deletedHidden = _collection(
        id: 6,
        ownerId: _ownerId,
        visibility: hiddenVisibility,
        isDeleted: true,
      );
      final activeSharedArchived = _collection(
        id: 7,
        ownerId: _otherOwnerId,
        sharedVisibility: archiveVisibility,
      );
      final deletedSharedArchived = _collection(
        id: 8,
        ownerId: _otherOwnerId,
        sharedVisibility: archiveVisibility,
        isDeleted: true,
      );
      final activeSharedHidden = _collection(
        id: 9,
        ownerId: _otherOwnerId,
        sharedVisibility: hiddenVisibility,
      );
      final deletedSharedHidden = _collection(
        id: 10,
        ownerId: _otherOwnerId,
        sharedVisibility: hiddenVisibility,
        isDeleted: true,
      );
      final activeVisible = _collection(
        id: 11,
        ownerId: _ownerId,
        visibility: visibleVisibility,
      );

      for (final collection in [
        activeDefaultHidden,
        deletedDefaultHidden,
        activeArchived,
        deletedArchived,
        activeHidden,
        deletedHidden,
        activeSharedArchived,
        deletedSharedArchived,
        activeSharedHidden,
        deletedSharedHidden,
        activeVisible,
      ]) {
        service.collectionIDToCollections[collection.id] = collection;
      }

      expect(service.archivedOrHiddenCollectionIds(), {1, 3, 5, 7, 9});
      expect(service.getHiddenCollectionIds(), {1, 5, 9});
      expect(
        service
            .getHiddenCollections(includeDefaultHidden: true)
            .map((c) => c.id)
            .toSet(),
        {1, 5, 9},
      );

      service.cachedDefaultHiddenCollection = activeDefaultHidden;
      expect(
        service
            .getHiddenCollections(includeDefaultHidden: false)
            .map((c) => c.id)
            .toSet(),
        {5, 9},
      );
    },
  );

  test(
    'getDefaultHiddenCollection skips deleted default-hidden collections',
    () async {
      final service = CollectionsService.instance;
      final deletedDefaultHidden = _collection(
        id: 20,
        ownerId: _ownerId,
        subType: subTypeDefaultHidden,
        isDeleted: true,
      );
      final activeDefaultHidden = _collection(
        id: 21,
        ownerId: _ownerId,
        subType: subTypeDefaultHidden,
      );
      service.collectionIDToCollections[deletedDefaultHidden.id] =
          deletedDefaultHidden;
      service.collectionIDToCollections[activeDefaultHidden.id] =
          activeDefaultHidden;

      final resolved = await service.getDefaultHiddenCollection();
      expect(resolved.id, activeDefaultHidden.id);
    },
  );
}

const _ownerId = 1;
const _otherOwnerId = 2;

DecryptedPendingShare _invitation(
  int id, {
  bool isFavorites = false,
  String? ownerEmail = 'owner@example.com',
}) => DecryptedPendingShare(
  collectionId: id,
  albumName: 'Album $id',
  isFavorites: isFavorites,
  ownerId: _otherOwnerId,
  ownerEmail: ownerEmail,
  inviterId: 3,
  inviterEmail: 'admin@example.com',
);

Collection _collection({
  required int id,
  required int ownerId,
  int? visibility,
  int? subType,
  int? sharedVisibility,
  bool isDeleted = false,
}) {
  final collection = Collection(
    id,
    User(id: ownerId, email: 'user$ownerId@example.com'),
    'encrypted-key',
    'nonce',
    'Collection $id',
    null,
    null,
    CollectionType.album,
    CollectionAttributes(),
    const [],
    const [],
    1,
    isDeleted: isDeleted,
  );
  if (visibility != null || subType != null) {
    collection.mMdVersion = 1;
    collection.mMdEncodedJson = jsonEncode({
      magicKeyVisibility: ?visibility,
      subTypeKey: ?subType,
    });
  }
  if (sharedVisibility != null) {
    collection.sharedMmdVersion = 1;
    collection.sharedMmdJson = jsonEncode({
      magicKeyVisibility: sharedVisibility,
    });
  }
  return collection;
}

class _FakePathProvider extends PathProviderPlatform {
  _FakePathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}
