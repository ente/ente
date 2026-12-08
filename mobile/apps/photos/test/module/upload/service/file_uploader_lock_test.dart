import "dart:io";

import "package:flutter_secure_storage/flutter_secure_storage.dart";
import "package:flutter_test/flutter_test.dart";
import "package:logging/logging.dart";
import "package:path/path.dart" as p;
import "package:path_provider_platform_interface/path_provider_platform_interface.dart";
import "package:photos/core/configuration.dart";
import "package:photos/core/errors.dart";
import "package:photos/db/upload_locks_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/upload/model/media_upload_data.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late PathProviderPlatform previousPathProvider;
  late _TestUploadLocksDB locksDB;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp("file_uploader_lock_");
    previousPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TestPaths(directory.path);
    FlutterSecureStorage.setMockInitialValues({});
    SharedPreferences.setMockInitialValues({});
    await Configuration.instance.init(await SharedPreferences.getInstance());
    locksDB = _TestUploadLocksDB(UploadLocksDB.instance);
  });

  setUp(() async {
    locksDB.reset();
    await UploadLocksDB.instance.clearTable();
  });

  tearDownAll(() async {
    PathProviderPlatform.instance = previousPathProvider;
    await (await UploadLocksDB.instance.database).close();
    if (await directory.exists()) {
      await directory.delete(recursive: true);
    }
  });

  test("releases lock when sourceFile vanishes before length()", () async {
    final missingFile = File(p.join(directory.path, "missing_source.jpg"));
    final uploader = _uploader(
      locksDB,
      getUploadData: (_) async => _mediaData(missingFile),
    );
    final file = _enteFile("local-missing-source");

    await expectLater(
      uploader.tryToUploadForTesting(file, 1),
      throwsA(isA<PathNotFoundException>()),
    );

    expect(await _isStillLocked("local-missing-source"), isFalse);
  });

  test("releases lock when getEncryptedFileName throws", () async {
    final sourceFile = File(p.join(directory.path, "source_ok.jpg"))
      ..writeAsStringSync("ok");
    locksDB.throwOnGetEncryptedFileName = true;
    final uploader = _uploader(
      locksDB,
      getUploadData: (_) async => _mediaData(sourceFile),
    );
    final file = _enteFile("local-encrypted-name-error");

    await expectLater(
      uploader.tryToUploadForTesting(file, 1),
      throwsStateError,
    );

    expect(await _isStillLocked("local-encrypted-name-error"), isFalse);
  });

  test("releases lock even when _onUploadDone cleanup fails", () async {
    final sourceFile = File(p.join(directory.path, "cleanup_fail_source.jpg"))
      ..writeAsStringSync("ok");
    final tempDir = Configuration.instance.getTempDirectory();
    const blockingDirName = "non_empty_encrypted_dir";
    final blockingDir = Directory(p.join(tempDir, blockingDirName))
      ..createSync(recursive: true);
    File(p.join(blockingDir.path, "child.bin")).writeAsStringSync("keep");

    locksDB.encryptedFileName = blockingDirName;
    final uploader = _uploader(
      locksDB,
      getUploadData: (_) async => _mediaData(sourceFile),
    );
    final file = _enteFile("local-cleanup-fail");

    await expectLater(
      uploader.tryToUploadForTesting(file, 1),
      throwsA(isA<FileSystemException>()),
    );

    expect(await _isStillLocked("local-cleanup-fail"), isFalse);
  });

  test("releases lock when getUploadData throws", () async {
    final uploader = _uploader(
      locksDB,
      getUploadData: (_) => Future<MediaUploadData>.error(StateError("prep")),
    );
    final file = _enteFile("local-prep-error");

    await expectLater(
      uploader.tryToUploadForTesting(file, 1),
      throwsStateError,
    );

    expect(await _isStillLocked("local-prep-error"), isFalse);
  });

  test(
    "handles InvalidFileError from getUploadData once and releases lock",
    () async {
      final logs = <String>[];
      final subscription = Logger(
        "FileUploader",
      ).onRecord.listen((record) => logs.add(record.message));
      addTearDown(subscription.cancel);

      final uploader = _uploader(
        locksDB,
        getUploadData: (_) => Future<MediaUploadData>.error(
          InvalidFileError("invalid", InvalidReason.tooLargeFile),
        ),
      );
      final file = _enteFile("local-prep-invalid")..uploadedFileID = 123;

      await expectLater(
        uploader.tryToUploadForTesting(file, 1),
        throwsA(isA<InvalidFileError>()),
      );

      expect(
        logs.where((msg) => msg.contains("File upload ignored for")).length,
        1,
      );
      expect(
        logs.where((msg) => msg.contains("File upload failed for")),
        isEmpty,
      );
      expect(await _isStillLocked("local-prep-invalid"), isFalse);
    },
  );
}

Future<bool> _isStillLocked(String localID) async {
  final owner = ProcessType.foreground.toString();
  if (await UploadLocksDB.instance.isLocked(localID, owner)) {
    return true;
  }
  final reacquired = await UploadLocksDB.instance.tryAcquireLock(
    localID,
    owner,
    DateTime.now().microsecondsSinceEpoch,
  );
  if (reacquired) {
    await UploadLocksDB.instance.releaseLock(localID, owner);
  }
  return !reacquired;
}

FileUploader _uploader(
  UploadLocksDB uploadLocks, {
  required Future<MediaUploadData> Function(EnteFile) getUploadData,
}) => FileUploader.forTesting(
  uploadLocks: uploadLocks,
  getUploadData: getUploadData,
  allowUpload: (_) => true,
);

EnteFile _enteFile(String localID) => EnteFile()
  ..generatedID = 1
  ..localID = localID
  ..fileType = FileType.image
  ..title = "test.jpg";

MediaUploadData _mediaData(File sourceFile) => MediaUploadData(
  sourceFile: sourceFile,
  thumbnail: null,
  isDeleted: false,
  fileHash: "hash",
  derivedMetadata: const DerivedMediaMetadata(),
);

class _TestUploadLocksDB extends Fake implements UploadLocksDB {
  _TestUploadLocksDB(this._real);

  final UploadLocksDB _real;
  bool throwOnGetEncryptedFileName = false;
  String? encryptedFileName;

  void reset() {
    throwOnGetEncryptedFileName = false;
    encryptedFileName = null;
  }

  @override
  Future<bool> tryAcquireLock(String id, String owner, int time) =>
      _real.tryAcquireLock(id, owner, time);

  @override
  Future<int> releaseLock(String id, String owner) =>
      _real.releaseLock(id, owner);

  @override
  Future<String> getLockData(String id) => _real.getLockData(id);

  @override
  Future<String?> getEncryptedFileName(
    String localId,
    String fileHash,
    int collectionID,
  ) async {
    if (throwOnGetEncryptedFileName) {
      throw StateError("db failure");
    }
    return encryptedFileName;
  }
}

class _TestPaths extends PathProviderPlatform {
  _TestPaths(this.path);

  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;

  @override
  Future<String?> getTemporaryPath() async => path;
}
