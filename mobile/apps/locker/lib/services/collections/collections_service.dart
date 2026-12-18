import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import "package:ente_accounts/services/user_service.dart";
import 'package:ente_events/event_bus.dart';
import 'package:ente_events/models/signed_in_event.dart';
import "package:ente_events/models/trigger_logout_event.dart";
import "package:ente_sharing/models/user.dart";
import 'package:ente_strings/ente_strings.dart';
import "package:ente_ui/utils/toast_util.dart";
import "package:fast_base58/fast_base58.dart";
import "package:flutter/foundation.dart";
import 'package:locker/core/errors.dart';
import 'package:locker/events/collections_updated_event.dart';
import 'package:locker/events/user_details_refresh_event.dart';
import "package:locker/services/authenticated_session.dart";
import "package:locker/services/collections/collections_api_client.dart";
import 'package:locker/services/collections/models/collection.dart';
import 'package:locker/services/collections/models/collection_magic.dart';
import "package:locker/services/collections/models/files_split.dart";
import "package:locker/services/collections/models/public_url.dart";
import 'package:locker/services/configuration.dart';
import "package:locker/services/db/locker_db.dart";
import 'package:locker/services/files/offline/offline_files_service.dart';
import 'package:locker/services/files/sync/models/file.dart';
import 'package:locker/services/trash/models/trash_item_request.dart';
import "package:locker/services/trash/trash_service.dart";
import "package:locker/src/rust/third_party/ente_frb_lib/collections.dart";
import "package:locker/utils/collection_list_util.dart";
import "package:locker/utils/crypto_helper.dart";
import 'package:logging/logging.dart';
import "package:material_ui/material_ui.dart";
import 'package:shared_preferences/shared_preferences.dart';

class CollectionService {
  static final CollectionService instance =
      CollectionService._privateConstructor();

  final _logger = Logger("CollectionService");

  late CollectionApiClient _apiClient;
  late LockerDB _db;

  final _collectionIDToCollections = <int, Collection>{};

  static const String _firstSyncCompletedPrefKey = 'first_sync_completed';
  late SharedPreferences _prefs;
  Future<void>? _defaultSetupInFlight;

  CollectionService._privateConstructor();

  Future<void> init(SharedPreferences preferences) async {
    _db = LockerDB.instance;
    _apiClient = CollectionApiClient.instance;
    _prefs = preferences;

    Bus.instance.on<SignedInEvent>().listen((event) async {
      _logger.info("User signed in, starting initial sync.");
      await _init();
    });

    if (Configuration.instance.hasConfiguredAccount()) {
      await _init();
    }
  }

  Future<void> sync() async {
    final previousSyncTime = _db.getSyncTime();
    final shouldCheckFirstSyncCompletion = previousSyncTime == 0;

    final updatedCollections = await CollectionApiClient.instance
        .getCollections(previousSyncTime);
    if (updatedCollections.isEmpty) {
      if (shouldCheckFirstSyncCompletion) {
        final didMarkFirstSync = await _setFirstSyncCompleted();
        if (didMarkFirstSync) {
          Bus.instance.fire(
            CollectionsUpdatedEvent('first_sync_complete_empty'),
          );
        }
      }
      _logger.info("No collections to sync.");
      return;
    }
    final userID = Configuration.instance.getUserID();
    final collections = <Collection>[];
    for (var collection in updatedCollections) {
      if (collection.isDeleted &&
          collection.owner.id != userID &&
          (collection.encryptedKey?.isEmpty ?? true)) {
        final held = await getCollectionByID(collection.id);
        if (held == null) {
          continue;
        }
        collection = collection.copyWith(
          encryptedKey: held.encryptedKey,
          pqEncryptedKey: held.pqEncryptedKey,
          pqWrappedEncryptedKey: held.pqWrappedEncryptedKey,
        );
      }
      collections.add(collection);
    }
    await _db.updateCollections(collections);
    for (final collection in collections) {
      _collectionIDToCollections[collection.id] = collection;
    }
    final List<Future<bool>> fileFutures = [];
    for (final collection in updatedCollections) {
      if (collection.isDeleted) {
        continue;
      }
      final syncTime = _db.getCollectionSyncTime(collection.id);
      fileFutures.add(
        _apiClient
            .getFiles(collection, syncTime)
            .then((diff) async {
              if (diff.updatedFiles.isNotEmpty) {
                await _db.addFilesToCollection(collection, diff.updatedFiles);
              }
              if (diff.deletedFiles.isNotEmpty) {
                await _db.deleteFilesFromCollection(
                  collection,
                  diff.deletedFiles,
                );
              }
              await _db.setCollectionSyncTime(
                collection.id,
                diff.latestUpdatedAtTime,
              );
              return true;
            })
            .catchError((e) {
              _logger.severe(
                "Failed to fetch files for collection ${collection.id}: $e",
              );
              return false;
            }),
      );
    }
    final fileSyncResults = await Future.wait(fileFutures);
    if (fileSyncResults.every((didSync) => didSync)) {
      await _db.setSyncTime(
        updatedCollections
            .map((collection) => collection.updationTime)
            .reduce(max),
      );
      if (shouldCheckFirstSyncCompletion) {
        await _setFirstSyncCompleted();
      }
      await OfflineFilesService.instance.cleanupInactiveOfflineFiles();
    } else {
      _logger.warning(
        "Skipping offline stale cleanup because one or more collection syncs failed",
      );
    }
    if (updatedCollections.isNotEmpty) {
      Bus.instance.fire(CollectionsUpdatedEvent('sync'));
    }
  }

  bool hasCompletedFirstSync() {
    if (!Configuration.instance.hasConfiguredAccount()) {
      return false;
    }
    if (_db.getSyncTime() > 0) {
      return true;
    }
    return _hasCompletedFirstSyncInPrefs();
  }

  Future<bool> _setFirstSyncCompleted() async {
    if (_hasCompletedFirstSyncInPrefs()) {
      return false;
    }
    await _prefs.setBool(_firstSyncCompletedPrefKey, true);
    return true;
  }

  bool _hasCompletedFirstSyncInPrefs() {
    return _prefs.getBool(_firstSyncCompletedPrefKey) ?? false;
  }

  Future<Collection> createCollection(
    String name, {
    CollectionType type = CollectionType.folder,
  }) async {
    try {
      final collection = await _apiClient.create(name, type);
      _logger.info("Created collection: ${collection.id}");

      _collectionIDToCollections[collection.id] = collection;

      await _db.updateCollections([collection]);

      Bus.instance.fire(CollectionsUpdatedEvent('collection_created'));

      await sync();

      return collection;
    } catch (e) {
      _logger.severe("Failed to create collection: $e");
      rethrow;
    }
  }

  Future<List<Collection>> getCollections({bool includeDeleted = false}) async {
    final collections = await _db.getCollections();
    if (includeDeleted) {
      return collections;
    }
    return collections.where((collection) => !collection.isDeleted).toList();
  }

  Future<List<Collection>> getCollectionsForUI({
    bool includeViewerCollections = false,
    bool includeUncategorized = false,
  }) async {
    final collections = await getCollections();
    final int userID = Configuration.instance.getUserID()!;

    return collections.where((c) {
      if (!includeUncategorized &&
          c.type == CollectionType.uncategorized &&
          c.isOwner(userID)) {
        return false;
      }

      if (includeViewerCollections) {
        return true;
      }

      return c.canAdd(userID);
    }).toList();
  }

  Future<Collection?> getCollectionByID(int collectionID) async {
    if (_collectionIDToCollections.containsKey(collectionID)) {
      return _collectionIDToCollections[collectionID];
    }

    final collections = await _db.getCollections();
    for (final collection in collections) {
      if (collection.id == collectionID) {
        _collectionIDToCollections[collectionID] = collection;
        return collection;
      }
    }
    return null;
  }

  Future<Map<int, Set<int>>> getCollectionIDsByFileID() =>
      _db.getCollectionIDsByFileID();

  Future<List<Collection>> getCollectionsForFile(EnteFile file) async {
    return _db.getCollectionsForFile(file);
  }

  Future<List<EnteFile>> getFilesInCollection(Collection collection) async {
    try {
      final files = await _db.getFilesInCollection(collection);
      return files;
    } catch (e) {
      _logger.severe(
        "Failed to fetch files for collection ${collection.id}: $e",
      );
      rethrow;
    }
  }

  Future<int> getFileCount(Collection collection) async =>
      _db.getFileCount(collection);

  Future<int> getFileSize(EnteFile file) async {
    int fileSize;
    if (file.fileSize != null) {
      fileSize = file.fileSize!;
    } else {
      // TODO: Need to write the code to getFile from server
      // fileSize = await getFile(file).then((f) => f!.length());
      fileSize = 0;
    }
    return fileSize;
  }

  Future<List<EnteFile>> getAllFiles() async {
    try {
      final allFiles = await _db.getAllFiles();
      return allFiles;
    } catch (e) {
      _logger.severe("Failed to fetch all files: $e");
      rethrow;
    }
  }

  Future<void> cleanupOrphanedFiles() async {
    try {
      await _db.cleanupOrphanedFiles();
      _logger.info("Cleaned up orphaned files from database");
    } catch (e) {
      _logger.severe("Failed to cleanup orphaned files: $e");
      rethrow;
    }
  }

  Future<void> addToCollection(
    Collection collection,
    EnteFile file, {
    bool runSync = true,
  }) async {
    try {
      await _apiClient.addToCollection(collection, [file]);
      _logger.info(
        "Added file (ID: ${file.uploadedFileID}) to collection ${collection.id}",
      );

      await _db.addFilesToCollection(collection, [file]);

      Bus.instance.fire(CollectionsUpdatedEvent('add_to_collection'));

      if (runSync) {
        await sync();
      }
    } catch (e, stackTrace) {
      _logger.severe("Failed to add file to collection: $e", e, stackTrace);
      rethrow;
    }
  }

  Future<void> trashFile(
    EnteFile file,
    Collection collection, {
    bool runSync = true,
  }) async {
    try {
      final List<TrashRequest> requests = [];
      requests.add(TrashRequest(file.uploadedFileID!, collection.id));
      await _apiClient.trash(requests);

      await _db.deleteFilesFromCollection(collection, [file]);

      if (runSync) {
        await TrashService.instance.syncTrash();
        await sync();
        Bus.instance.fire(UserDetailsRefreshEvent());
      }
    } catch (e) {
      _logger.severe("Failed to remove file from collections: $e");
      rethrow;
    }
  }

  Future<void> rename(Collection collection, String newName) async {
    try {
      await _apiClient.rename(collection, newName);
      _logger.info("Renamed collection ${collection.id}");
      await sync();
    } catch (e, s) {
      _logger.severe("failed to rename collection", e, s);
      rethrow;
    }
  }

  Future<void> updateNameSort(
    Collection collection, {
    required bool ascending,
  }) async {
    try {
      await _apiClient.updatePublicMagicMetadata(
        collection,
        CollectionPubMagicMetadata.nameSortUpdate(ascending: ascending),
      );
      await sync();
    } catch (e, s) {
      _logger.severe("failed to update collection sort order", e, s);
      rethrow;
    }
  }

  Future<Collection> getOrCreateUncategorizedCollection() async {
    final collections = await getCollections();
    final userID = Configuration.instance.getUserID()!;
    final collection = findUserUncategorizedCollection(collections, userID);
    if (collection != null) {
      return collection;
    }
    _logger.info("No collections found, creating uncategorized collection.");
    return await createCollection(
      "Uncategorized",
      type: CollectionType.uncategorized,
    );
  }

  Future<void> _init() async {
    // One-time cleanup of orphaned files from before the trash deletion fix
    unawaited(cleanupOrphanedFiles());

    unawaited(
      sync()
          .then((_) {
            ensureDefaultCollections();
          })
          .catchError((error) {
            if (error is UnauthorizedError) {
              _logger.info("Session expired, triggering logout");
              Bus.instance.fire(TriggerLogoutEvent());
            } else {
              _logger.severe("Failed to initialize collections: $error");
            }
          }),
    );
    final collections = await _db.getCollections();
    for (final collection in collections) {
      _collectionIDToCollections[collection.id] = collection;
    }
  }

  Future<Collection> getOrCreateImportantCollection() async {
    final collections = await getCollections();
    final userID = Configuration.instance.getUserID()!;
    final ownedCollection = findOwnedCollection(
      collections,
      ownerID: userID,
      type: CollectionType.favorites,
    );
    if (ownedCollection != null) {
      return ownedCollection;
    }
    _logger.info(
      "No favorites collection found, creating important collection.",
    );
    final collection = await createCollection(
      "Important",
      type: CollectionType.favorites,
    );
    return collection;
  }

  Future<void> removeFromCollection(
    int collectionId,
    List<EnteFile> files,
  ) async {
    if (files.isEmpty) {
      _logger.info("No files to remove");
      return;
    }

    try {
      await _apiClient.removeFromCollection(collectionId, files);

      Bus.instance.fire(CollectionsUpdatedEvent('files_removed'));

      await sync();
    } catch (e, stackTrace) {
      _logger.severe(
        "Failed to remove files from collection: $e",
        e,
        stackTrace,
      );
      rethrow;
    }
  }

  Future<void> move(
    List<EnteFile> files,
    Collection from,
    Collection to, {
    bool runSync = true,
  }) async {
    if (files.isEmpty) {
      _logger.info("No files to move");
      return;
    }

    try {
      await _apiClient.move(files, from, to);

      for (final file in files) {
        file.collectionID = to.id;
      }

      // Write the destination row first so local key material and offline state
      // stay attached to the moved file before the source mapping is removed.
      await _db.addFilesToCollection(to, files);
      await _db.deleteFilesFromCollection(from, files);

      if (runSync) {
        await sync();
      }
    } catch (e, stackTrace) {
      _logger.severe("Failed to move files: $e", e, stackTrace);
      rethrow;
    }
  }

  Future<void> trashCollection(
    BuildContext? context,
    Collection collection, {
    bool keepFiles = true,
  }) async {
    if (keepFiles) {
      await trashCollectionKeepingFiles(context, collection);
    } else {
      await trashCollectionWithFiles(collection);
    }
  }

  Future<void> trashCollectionKeepingFiles(
    BuildContext? context,
    Collection collection,
  ) async {
    try {
      final files = await _db.getFilesInCollection(collection);

      if (files.isNotEmpty) {
        await moveFilesFromCurrentCollection(
          context != null && context.mounted ? context : null,
          collection,
          files,
        );
      }

      await _apiClient.trashCollection(collection, keepFiles: true);
      await sync();
      await TrashService.instance.syncTrash();
    } catch (e) {
      _logger.severe("Failed to trash collection keeping files: $e");
      rethrow;
    }
  }

  Future<void> trashCollectionWithFiles(Collection collection) async {
    try {
      final files = await _db.getFilesInCollection(collection);

      if (files.isNotEmpty) {
        for (final file in files) {
          final fileCollections = await getCollectionsForFile(file);
          for (final fileCollection in fileCollections) {
            await trashFile(file, fileCollection, runSync: false);
          }
        }
      }

      await _apiClient.trashCollection(collection);

      await sync();
      await TrashService.instance.syncTrash();
      Bus.instance.fire(UserDetailsRefreshEvent());
    } catch (e) {
      _logger.severe("Failed to trash collection with files: $e");
      rethrow;
    }
  }

  // The server rejects this path unless the collection is empty.
  Future<void> trashEmptyCollection(
    Collection collection, {
    bool isBulkDelete = false,
  }) async {
    try {
      await _apiClient.trashCollection(
        collection,
        keepFiles: true,
        skipEventFiring: isBulkDelete,
      );
      // Bulk deletion syncs once after the loop.
      if (!isBulkDelete) {
        await sync();
        await TrashService.instance.syncTrash();
      }
    } catch (e) {
      _logger.severe("Failed to trash empty collection: $e");
      rethrow;
    }
  }

  Future<void> moveFilesFromCurrentCollection(
    BuildContext? context,
    Collection collection,
    Iterable<EnteFile> files, {
    bool isHidden = false,
  }) async {
    final int currentUserID = Configuration.instance.getUserID()!;
    final isCollectionOwner = collection.owner.id == currentUserID;
    final FilesSplit split = FilesSplit.split(
      files,
      Configuration.instance.getUserID()!,
    );
    if (isCollectionOwner && split.ownedByOtherUsers.isNotEmpty) {
      await _apiClient.removeFromCollection(
        collection.id,
        split.ownedByOtherUsers,
      );
    } else if (!isCollectionOwner && split.ownedByCurrentUser.isNotEmpty) {
      await _apiClient.removeFromCollection(
        collection.id,
        split.ownedByCurrentUser,
      );
      return;
    }

    if (!isCollectionOwner && split.ownedByOtherUsers.isNotEmpty) {
      if (context != null && context.mounted) {
        showShortToast(context, context.strings.canOnlyRemoveFilesOwnedByYou);
      }
      return;
    }

    final Map<int, EnteFile> pendingAssignMap = {};
    final Map<int, List<EnteFile>> destCollectionToFilesMap = {};
    final List<int> uploadedIDs = [];
    for (EnteFile f in split.ownedByCurrentUser) {
      if (f.uploadedFileID != null) {
        pendingAssignMap[f.uploadedFileID!] = f;
        uploadedIDs.add(f.uploadedFileID!);
      }
    }

    final Map<int, List<EnteFile>> collectionToFilesMap = await _db
        .getAllFilesGroupByCollectionID(uploadedIDs);

    // Preserve another album membership instead of moving to Uncategorized.
    for (MapEntry<int, List<EnteFile>> entry in collectionToFilesMap.entries) {
      if (!await _isAutoMoveCandidate(
        collection.id,
        entry.key,
        currentUserID,
      )) {
        continue;
      }
      final Collection? targetCollection = await getCollectionByID(entry.key);
      if (targetCollection != null) {
        for (EnteFile file in entry.value) {
          if (pendingAssignMap.containsKey(file.uploadedFileID)) {
            if (!destCollectionToFilesMap.containsKey(targetCollection.id)) {
              destCollectionToFilesMap[targetCollection.id] = <EnteFile>[];
            }
            destCollectionToFilesMap[targetCollection.id]!.add(
              pendingAssignMap[file.uploadedFileID!]!,
            );
            pendingAssignMap.remove(file.uploadedFileID);
          }
        }
      }
    }
    if (pendingAssignMap.isNotEmpty) {
      late final int toCollectionID;

      final Collection uncategorizedCollection =
          await getOrCreateUncategorizedCollection();
      toCollectionID = uncategorizedCollection.id;

      for (MapEntry<int, EnteFile> entry in pendingAssignMap.entries) {
        final file = entry.value;
        if (pendingAssignMap.containsKey(file.uploadedFileID)) {
          if (!destCollectionToFilesMap.containsKey(toCollectionID)) {
            destCollectionToFilesMap[toCollectionID] = <EnteFile>[];
          }
          destCollectionToFilesMap[toCollectionID]!.add(
            pendingAssignMap[file.uploadedFileID!]!,
          );
        }
      }
    }

    int mappedFilesCount = 0;
    destCollectionToFilesMap.forEach((key, value) {
      mappedFilesCount += value.length;
    });
    if (mappedFilesCount != uploadedIDs.length) {
      throw AssertionError(
        "Failed to map all files toMap: ${uploadedIDs.length} and mapped "
        "$mappedFilesCount",
      );
    }

    for (MapEntry<int, List<EnteFile>> entry
        in destCollectionToFilesMap.entries) {
      if (collection.type == CollectionType.uncategorized &&
          entry.key == collection.id) {
        _logger.info(
          'skipping moving ${entry.value.length} files to uncategorized collection',
        );
      } else {
        final toCollection = await getCollection(entry.key);
        await move(entry.value, collection, toCollection, runSync: false);
      }
    }
  }

  Future<bool> _isAutoMoveCandidate(
    int fromCollectionID,
    toCollectionID,
    int userID,
  ) async {
    if (fromCollectionID == toCollectionID) {
      return false;
    }
    final Collection? targetCollection = await getCollectionByID(
      toCollectionID,
    );
    if (targetCollection == null ||
        targetCollection.isDeleted ||
        (CollectionType.uncategorized == targetCollection.type ||
            targetCollection.type == CollectionType.favorites) ||
        targetCollection.owner.id != userID) {
      return false;
    }
    return true;
  }

  Future<void> setupDefaultCollections() async {
    try {
      if (Configuration.instance.getKey() == null) {
        _logger.warning(
          "Cannot setup default collections - master key not available",
        );
        return;
      }

      _logger.info("Setting up default collections...");

      await getOrCreateUncategorizedCollection();

      await getOrCreateImportantCollection();

      await _getOrCreateDocumentsCollection();

      _logger.info("Default collections setup completed.");
    } catch (e, s) {
      _logger.severe("Failed to setup default collections", e, s);
    }
  }

  Future<void> ensureDefaultCollections() async {
    if (!Configuration.instance.hasConfiguredAccount()) {
      _logger.warning(
        "Skipping default collections setup - account not configured",
      );
      return;
    }

    if (!hasCompletedFirstSync()) {
      _logger.info(
        "Skipping default collections setup - first sync not completed yet",
      );
      return;
    }

    final inFlight = _defaultSetupInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }

    final setupFuture = Future<void>.sync(setupDefaultCollections);
    _defaultSetupInFlight = setupFuture.whenComplete(() {
      _defaultSetupInFlight = null;
    });
    await _defaultSetupInFlight;
  }

  Future<Collection> _getOrCreateDocumentsCollection() async {
    final collections = await getCollections();
    final userID = Configuration.instance.getUserID()!;
    final collection = findOwnedCollection(
      collections,
      ownerID: userID,
      type: CollectionType.folder,
      name: "Documents",
    );
    if (collection != null) {
      return collection;
    }
    _logger.info(
      "No Documents collection found, creating Documents collection.",
    );
    return createCollection("Documents", type: CollectionType.folder);
  }

  Future<Collection> getCollection(int collectionID) async {
    if (_collectionIDToCollections.containsKey(collectionID)) {
      return _collectionIDToCollections[collectionID]!;
    }
    final collection = await _db.getCollection(collectionID);
    _collectionIDToCollections[collectionID] = collection;
    return collection;
  }

  Uint8List getCollectionKey(int collectionID) {
    final collection = _collectionIDToCollections[collectionID];
    final collectionKey = CryptoHelper.instance.getCollectionKey(collection!);
    return collectionKey;
  }

  Future<SealedCollectionKey> sealCollectionKeyFor(
    int collectionID,
    PublicKeys recipient,
  ) async {
    final collection = await _apiClient.withEncryptedName(
      _collectionIDToCollections[collectionID]!,
    );
    return sealCollectionKey(
      session: authenticatedSession(),
      collectionId: collectionID,
      collectionKey: CryptoHelper.instance.getCollectionKey(collection),
      encryptedName: collection.encryptedName,
      nameDecryptionNonce: collection.nameDecryptionNonce,
      recipientPublicKey: recipient.publicKey,
      recipientPqPublicKey: recipient.pqPublicKey,
    );
  }

  Future<Uint8List> getFileKey(EnteFile file) async {
    try {
      final collection = await getCollection(file.collectionID!);
      final collectionKey = CryptoHelper.instance.getCollectionKey(collection);

      final fileKey = CryptoHelper.instance.getFileKey(
        file.encryptedKey!,
        file.keyDecryptionNonce!,
        collectionKey,
      );

      _logger.info(
        "Successfully decrypted file key for file (ID: ${file.uploadedFileID})",
      );
      return fileKey;
    } catch (e) {
      _logger.severe("Failed to get file key: $e");
      rethrow;
    }
  }

  List<Collection> getActiveCollections() {
    return _collectionIDToCollections.values
        .toList()
        .where((element) => !element.isDeleted)
        .toList();
  }

  List<UserSuggestion> getRelevantContacts() {
    final int ownerID = Configuration.instance.getUserID()!;
    final String ownerEmail = Configuration.instance.getEmail()!;
    final suggestions = <UserSuggestion>[];
    final existingEmails = <String>{ownerEmail};

    void add(String email, {int? userID}) {
      if (email.isNotEmpty && existingEmails.add(email)) {
        suggestions.add(UserSuggestion(email, userID: userID));
      }
    }

    for (final c in getActiveCollections()) {
      if (c.owner.id == ownerID) {
        for (final User u in c.sharees) {
          add(u.email, userID: u.id);
        }
      } else if (c.owner.email.isNotEmpty) {
        add(c.owner.email, userID: c.owner.id);
        final participates = c.sharees.any(
          (u) => u.email == ownerEmail && (u.isCollaborator || u.isViewer),
        );
        if (participates) {
          for (final User u in c.sharees) {
            if (u.isCollaborator) {
              add(u.email, userID: u.id);
            }
          }
        }
      }
    }

    final familyMembers =
        UserService.instance.getCachedUserDetails()?.familyData?.members ?? [];
    for (final member in familyMembers) {
      add(member.email, userID: member.userID);
    }
    return suggestions;
  }

  Future<Uint8List> shareableCollectionKey(int collectionID) async {
    final collection = await _apiClient.withEncryptedName(
      _collectionIDToCollections[collectionID]!,
    );
    final collectionKey = CryptoHelper.instance.getCollectionKey(collection);
    ensureCollectionKeyShareable(
      session: authenticatedSession(),
      collectionId: collectionID,
      collectionKey: collectionKey,
      encryptedName: collection.encryptedName,
      nameDecryptionNonce: collection.nameDecryptionNonce,
    );
    return collectionKey;
  }

  Future<String> getPublicUrl(Collection c) async {
    final PublicURL url = c.publicURLs.firstOrNull!;
    final Uri publicUrl = Uri.parse(url.url);

    final String collectionKey = Base58Encode(
      await shareableCollectionKey(c.id),
    );
    final String urlValue = "${publicUrl.toString()}#$collectionKey";
    return urlValue;
  }

  void clearCache() {
    _collectionIDToCollections.clear();
    _defaultSetupInFlight = null;
  }

  void updateCollectionCache(Collection collection) {
    _collectionIDToCollections[collection.id] = collection;
  }

  void removeFromCache(int collectionId) {
    _collectionIDToCollections.remove(collectionId);
  }

  Collection? getFromCache(int collectionId) {
    return _collectionIDToCollections[collectionId];
  }
}
