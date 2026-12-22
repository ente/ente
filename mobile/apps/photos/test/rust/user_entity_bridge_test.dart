import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/services/entity_service.dart';
import 'package:photos/services/library_sharing_store.dart';
import 'package:photos/src/rust/api/user_entity_api.dart'
    show UserEntityError_Network;
import 'package:photos/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite_async/sqlite_async.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  group(
    'user entities through Rust',
    () {
      late HttpServer server;
      late FakeUserEntityServer backend;
      late Directory tempDir;
      late SqliteDatabase db;
      late SharedPreferences prefs;
      late EntityService service;

      setUpAll(
        () =>
            EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library)),
      );
      setUp(() async {
        backend = FakeUserEntityServer();
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen(backend.handle);
        addTearDown(() => server.close(force: true));

        tempDir = await Directory.systemTemp.createTemp('user_entity_bridge_');
        addTearDown(() => tempDir.delete(recursive: true));
        db = SqliteDatabase(path: '${tempDir.path}/entities.db');
        await db.execute('''
          CREATE TABLE IF NOT EXISTS entities (
            id TEXT PRIMARY KEY NOT NULL,
            type TEXT NOT NULL,
            ownerID INTEGER NOT NULL,
            data TEXT NOT NULL DEFAULT '{}',
            updatedAt INTEGER NOT NULL
          );
        ''');
        addTearDown(db.close);

        SharedPreferences.setMockInitialValues({});
        prefs = await SharedPreferences.getInstance();
        final session = openTestSession(server.port);
        addTearDown(session.dispose);
        service = EntityService(
          prefs,
          sessionProvider: () => session,
          db: _FakeFilesDB(db),
        );
      });

      test(
        'caches keys, round-trips plain and gzipped entities, and syncs deletions',
        () async {
          final savedLoc = await service.addOrUpdate(EntityType.location, {
            'aPlace': 'Home',
          });
          expect(savedLoc.ownerID, 1);
          expect(jsonDecode(savedLoc.data), {'aPlace': 'Home'});
          expect(prefs.getString('entity_key_location'), isNotNull);
          expect(prefs.getString('entity_key_header_location'), isNotNull);
          expect(backend.keyEnsures, 1);

          // Second write reuses cached key without hitting /user-entity/key/ensure again.
          await service.addOrUpdate(EntityType.location, {
            'aPlace': 'Work',
          }, id: savedLoc.id);
          expect(backend.keyEnsures, 1);

          await service.syncEntity(EntityType.location);
          final localLoc = await service.getEntity(
            EntityType.location,
            savedLoc.id,
          );
          expect(localLoc, isNotNull);
          expect(jsonDecode(localLoc!.data), {'aPlace': 'Work'});

          // Gzipped entity with custom ID.
          final savedShare = await service.addOrUpdate(
            EntityType.libraryShare,
            const LibrarySharingConfig(
              recipientUserID: 2,
              enabled: false,
              defaultRole: CollectionParticipantRole.viewer,
              unsharedBefore: {1},
            ).toJson(),
            id: 'ls_1_2',
            addWithCustomID: true,
          );
          expect(savedShare.id, 'ls_1_2');

          await service.deleteEntry(savedLoc.id);
          await db.execute(
            'INSERT OR REPLACE INTO entities (id, type, ownerID, data, updatedAt) VALUES (?, ?, ?, ?, ?)',
            [savedLoc.id, 'location', 1, '{}', savedLoc.updatedAt],
          );
          await prefs.setInt(
            'entity_last_sync_time_location',
            savedLoc.updatedAt,
          );
          await service.syncEntity(EntityType.location);
          expect(
            await service.getEntity(EntityType.location, savedLoc.id),
            isNull,
          );
        },
      );

      test(
        'LibrarySharingEntityStore retries and merges after 409 conflict',
        () async {
          final store = LibrarySharingEntityStore(service);
          final created = await store.write(
            1,
            const LibrarySharingConfig(
              recipientUserID: 2,
              enabled: false,
              defaultRole: CollectionParticipantRole.viewer,
              unsharedBefore: {1},
            ),
          );
          expect(created.updatedAt, isNotNull);

          // Simulate a concurrent remote write by bumping updatedAt via direct update.
          final remoteUpdate = created.copyWith(
            enabled: true,
            defaultRole: CollectionParticipantRole.admin,
            addedAutomatically: {4},
            unsharedBefore: {1, 2},
          );
          final remoteSaved = await service.addOrUpdate(
            EntityType.libraryShare,
            remoteUpdate.toJson(),
            id: 'ls_1_2',
            expectedUpdatedAt: created.updatedAt,
          );
          expect(remoteSaved.updatedAt, greaterThan(created.updatedAt!));

          // Reset local cache back to the stale version so the next write hits 409.
          await db.execute(
            'UPDATE entities SET data = ?, updatedAt = ? WHERE id = ?',
            [jsonEncode(created.toJson()), created.updatedAt, 'ls_1_2'],
          );
          await prefs.setInt('entity_last_sync_time_library_share', 0);

          final merged = await store.write(
            1,
            created.copyWith(unsharedBefore: {}, hidden: {3}),
          );
          expect(backend.conflicts, 1);
          expect(merged.enabled, isTrue);
          expect(merged.defaultRole, CollectionParticipantRole.admin);
          expect(merged.addedAutomatically, {4});
          expect(merged.unsharedBefore, {2});
          expect(merged.hidden, {3});
          expect(merged.updatedAt, greaterThan(remoteSaved.updatedAt));
        },
      );

      test('reports an unreachable server as a network error', () async {
        await server.close(force: true);
        await expectLater(
          service.syncEntity(EntityType.location),
          throwsA(isA<UserEntityError_Network>()),
        );
      });
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}

class _FakeFilesDB extends Fake implements FilesDB {
  _FakeFilesDB(this._db);

  final SqliteDatabase _db;

  @override
  Future<SqliteDatabase> get sqliteAsyncDB async => _db;
}
