import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/models/location/location.dart';
import 'package:photos/services/entity_service.dart';
import 'package:photos/services/location_service.dart';
import 'package:photos/src/rust/api/user_entity_api.dart'
    show UserEntityError_InvalidInput, UserEntityError_Network;
import 'package:photos/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite_async/sqlite_async.dart';

import 'rust_test_helpers.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';
  group(
    'location tags through Rust',
    () {
      late HttpServer server;
      late FakeUserEntityServer backend;
      late Directory tempDir;
      late SqliteDatabase db;
      late SharedPreferences prefs;
      late EntityService entityService;
      late LocationService locationService;

      setUpAll(
        () =>
            EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library)),
      );
      setUp(() async {
        backend = FakeUserEntityServer();
        server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen(backend.handle);
        addTearDown(() => server.close(force: true));

        tempDir = await Directory.systemTemp.createTemp('loc_tags_bridge_');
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
        entityService = EntityService(
          prefs,
          sessionProvider: () => session,
          db: _FakeFilesDB(db),
        );
        locationService = LocationService.forTesting(entityService);
      });

      test(
        'creates, decodes, updates, matches radius, and deletes location tags',
        () async {
          await locationService.addLocation(
            'Home',
            const Location(latitude: 37.7749, longitude: -122.4194),
            10,
          );
          expect(prefs.getString('entity_key_location'), isNotNull);

          final createdTags = (await locationService.getLocationTags())
              .toList();
          expect(createdTags.length, 1);
          final home = createdTags.single;
          expect(home.item.name, 'Home');
          expect(home.item.radius, 10);
          expect(home.item.centerPoint.latitude, closeTo(37.7749, 1e-6));
          expect(home.item.centerPoint.longitude, closeTo(-122.4194, 1e-6));

          // Verify stored raw JSON includes Mercator ellipse axes computed in Rust and real ownerID.
          final storedRows = await db.getAll(
            'SELECT ownerID, data FROM entities',
          );
          expect(storedRows.single['ownerID'], 1);
          final raw =
              jsonDecode(storedRows.single['data'] as String)
                  as Map<String, dynamic>;
          expect(raw['aSquare'], isA<double>());
          expect(raw['bSquare'], isA<double>());
          expect(
            (raw['aSquare'] as double) > (raw['bSquare'] as double),
            isTrue,
          );

          // Update name, center, and radius.
          await locationService.updateLocationTag(
            locationTagEntity: home,
            newName: 'Work',
            newRadius: 2.5,
            newCenterPoint: const Location(
              latitude: 37.7897,
              longitude: -122.3972,
            ),
          );

          final updatedRow = await db.get(
            'SELECT ownerID FROM entities WHERE id = ?',
            [home.id],
          );
          expect(updatedRow['ownerID'], 1);

          final updatedTags = (await locationService.getLocationTags())
              .toList();
          expect(updatedTags.single.item.name, 'Work');
          expect(updatedTags.single.item.radius, 2.5);

          final inside = await locationService.enclosingLocationTags(
            const Location(latitude: 37.79, longitude: -122.397),
          );
          expect(inside.map((e) => e.id).toList(), [home.id]);

          final outside = await locationService.enclosingLocationTags(
            const Location(latitude: 34.0522, longitude: -118.2437),
          );
          expect(outside, isEmpty);

          await locationService.deleteLocationTag(home.id);
          expect(await locationService.getLocationTags(), isEmpty);
          expect(backend.entities[home.id]?['isDeleted'], isTrue);
        },
      );

      test('rejects pole latitudes from addLocation', () async {
        for (final lat in [90.0, -90.0]) {
          await expectLater(
            locationService.addLocation(
              'Pole',
              Location(latitude: lat, longitude: 0),
              10,
            ),
            throwsA(isA<UserEntityError_InvalidInput>()),
          );
        }
        expect(backend.keyEnsures, 0);
        expect(backend.entities, isEmpty);
        expect(await locationService.getLocationTags(), isEmpty);
      });

      test('reports an unreachable server as a network error', () async {
        await server.close(force: true);
        await expectLater(
          locationService.addLocation(
            'Home',
            const Location(latitude: 37.7749, longitude: -122.4194),
            10,
          ),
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
