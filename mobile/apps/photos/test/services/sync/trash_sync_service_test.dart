import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:path_provider_platform_interface/path_provider_platform_interface.dart";
import "package:photos/core/event_bus.dart";
import "package:photos/db/files_db.dart";
import "package:photos/db/ignored_files_db.dart";
import "package:photos/db/trash_db.dart";
import "package:photos/events/collection_updated_event.dart";
import "package:photos/events/files_updated_event.dart";
import "package:photos/events/local_photos_updated_event.dart";
import "package:photos/gateways/trash/trash_gateway.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/models/ignored_file.dart";
import "package:photos/services/ignored_files_service.dart";
import "package:photos/services/sync/trash_sync_service.dart";
import "package:photos/src/rust/frb_generated.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late PathProviderPlatform previousPathProvider;

  setUpAll(() async {
    EntePhotosRust.initMock(api: _PhotosRustApi());
    directory = await Directory.systemTemp.createTemp("trash_sync_test_");
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _PathProvider(directory.path);
  });

  tearDownAll(() async {
    await (await FilesDB.instance.sqliteAsyncDB).close();
    await (await TrashDB.instance.database).close();
    await (await IgnoredFilesDB.instance.database).close();
    PathProviderPlatform.instance = previousPathProvider;
    await directory.delete(recursive: true);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await FilesDB.instance.clearTable();
    await TrashDB.instance.clearTable();
    await IgnoredFilesService.instance.reset();
  });

  test("IgnoredFile.fromTrashItem enforces platform key fields", () {
    final withoutFolder = EnteFile()
      ..localID = "ios-local-1"
      ..title = "photo.jpg"
      ..deviceFolder = "";
    final androidFile = EnteFile()
      ..localID = "android-local-1"
      ..title = "photo.jpg"
      ..deviceFolder = "Camera";

    expect(IgnoredFile.fromTrashItem(withoutFolder, isAndroid: true), isNull);
    final iosIgnored = IgnoredFile.fromTrashItem(
      withoutFolder,
      isAndroid: false,
    );
    expect(iosIgnored?.localID, "ios-local-1");
    expect(iosIgnored?.title, "photo.jpg");
    expect(iosIgnored?.deviceFolder, "");
    expect(iosIgnored?.reason, kIgnoreReasonTrash);

    final androidIgnored = IgnoredFile.fromTrashItem(
      androidFile,
      isAndroid: true,
    );
    expect(androidIgnored?.localID, "android-local-1");
    expect(androidIgnored?.deviceFolder, "Camera");
  });

  test(
    "syncTrash prunes all collection copies, ignores once, and stays monotonic",
    () async {
      final prefs = await SharedPreferences.getInstance();
      final gateway = _FakeTrashGateway([
        {
          "diff": [
            {
              "createdAt": 100,
              "updatedAt": 250,
              "isDeleted": true,
              "file": {"id": 42},
            },
          ],
          "hasMore": false,
        },
        {
          "diff": [
            {
              "createdAt": 90,
              "updatedAt": 200,
              "isDeleted": true,
              "file": {"id": 42},
            },
          ],
          "hasMore": true,
        },
      ]);
      final service = TrashSyncService(prefs, gateway);
      await FilesDB.instance.insertMultiple([
        _storedFile(collectionID: 10),
        _storedFile(collectionID: 20),
      ]);

      final collectionEvents = <CollectionUpdatedEvent>[];
      final localEvents = <LocalPhotosUpdatedEvent>[];
      final collectionSub = Bus.instance.on<CollectionUpdatedEvent>().listen(
        collectionEvents.add,
      );
      final localSub = Bus.instance.on<LocalPhotosUpdatedEvent>().listen(
        localEvents.add,
      );
      try {
        await service.syncTrash();
        await Future<void>.delayed(Duration.zero);

        final remaining = await FilesDB.instance.getAllRowsForUploadedFileIDs([
          42,
        ]);
        expect(remaining, isEmpty);

        final ignored = await IgnoredFilesDB.instance.getAll();
        expect(ignored, hasLength(1));
        expect(ignored.single.localID, "local-42");
        expect(ignored.single.reason, kIgnoreReasonTrash);

        final deletedCollectionIDs = collectionEvents
            .where((e) => e.type == EventType.deletedFromRemote)
            .map((e) => e.collectionID)
            .toSet();
        expect(deletedCollectionIDs, {10, 20});
        expect(
          localEvents.any(
            (e) =>
                e.type == EventType.deletedFromRemote &&
                e.updatedFiles.length == 2,
          ),
          isTrue,
        );
        expect(prefs.getInt(TrashSyncService.kLastTrashSyncTime), 250);

        await service.syncTrash();
        expect(gateway.requestedSinceTimes, [0, 250]);
        expect(prefs.getInt(TrashSyncService.kLastTrashSyncTime), 250);
      } finally {
        await collectionSub.cancel();
        await localSub.cancel();
      }
    },
  );
}

EnteFile _storedFile({required int collectionID}) => EnteFile()
  ..uploadedFileID = 42
  ..ownerID = 7
  ..collectionID = collectionID
  ..localID = "local-42"
  ..title = "photo.jpg"
  ..deviceFolder = "Camera"
  ..fileType = FileType.image
  ..creationTime = 100
  ..modificationTime = 100;

class _FakeTrashGateway extends Fake implements TrashGateway {
  _FakeTrashGateway(this._responses);

  final List<Map<String, dynamic>> _responses;
  final List<int> requestedSinceTimes = [];

  @override
  Future<Map<String, dynamic>> getDiff(int sinceTime) async {
    requestedSinceTimes.add(sinceTime);
    return _responses.removeAt(0);
  }
}

class _PhotosRustApi extends Fake implements EntePhotosRustApi {
  @override
  int crateApiMetadataApiPhotoLocalTime({
    required int creationTime,
    String? localDateTime,
    required int utcOffsetSeconds,
  }) => creationTime;
}

class _PathProvider extends PathProviderPlatform {
  _PathProvider(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}
