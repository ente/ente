import "dart:io";

import "package:ente_crypto/ente_crypto.dart";
import "package:flutter_test/flutter_test.dart";
import "package:logging/logging.dart";
import "package:path/path.dart" as p;
import "package:photos/core/errors.dart";
import "package:photos/db/upload_locks_db.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/upload/model/media_upload_data.dart";
import "package:photos/module/upload/service/file_uploader.dart";
import "package:photos/module/upload/service/multipart.dart";

void main() {
  late Directory tempDir;
  late _InMemoryUploadLocksDB locksDB;
  late _FakeMultiPartUploader multiPartUploader;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp("file_uploader_lock_");
    locksDB = _InMemoryUploadLocksDB();
    multiPartUploader = _FakeMultiPartUploader();
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test("source disappears while a forced upload is starting", () async {
    final uploader = FileUploader.forTesting(uploadLocks: locksDB);
    final file = _enteFile("local");
    final result = uploader.forceUpload(file, 1);
    file.localID = null;

    await expectLater(result, throwsA(isA<InvalidFileError>()));
  });

  test("releases lock when sourceFile vanishes before length()", () async {
    final missingFile = File(p.join(tempDir.path, "missing_source.jpg"));
    final uploader = _uploader(
      locksDB,
      tempDir,
      multiPartUploader: multiPartUploader,
      getUploadData: (_) async => _mediaData(missingFile),
    );
    final file = _enteFile("local-missing-source");

    await expectLater(
      uploader.forceUpload(file, 1),
      throwsA(isA<PathNotFoundException>()),
    );

    expect(locksDB.isCurrentlyLocked("local-missing-source"), isFalse);
  });

  test("releases lock when getEncryptedFileName throws", () async {
    final sourceFile = File(p.join(tempDir.path, "source_ok.jpg"))
      ..writeAsStringSync("ok");
    locksDB.throwOnGetEncryptedFileName = true;
    final uploader = _uploader(
      locksDB,
      tempDir,
      multiPartUploader: multiPartUploader,
      getUploadData: (_) async => _mediaData(sourceFile),
    );
    final file = _enteFile("local-encrypted-name-error");

    await expectLater(uploader.forceUpload(file, 1), throwsStateError);

    expect(locksDB.isCurrentlyLocked("local-encrypted-name-error"), isFalse);
  });

  test("releases lock when getUploadData throws", () async {
    final uploader = _uploader(
      locksDB,
      tempDir,
      multiPartUploader: multiPartUploader,
      getUploadData: (_) => Future<MediaUploadData>.error(StateError("prep")),
    );
    final file = _enteFile("local-prep-error");

    await expectLater(uploader.forceUpload(file, 1), throwsStateError);

    expect(locksDB.isCurrentlyLocked("local-prep-error"), isFalse);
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
        tempDir,
        multiPartUploader: multiPartUploader,
        getUploadData: (_) => Future<MediaUploadData>.error(
          InvalidFileError("invalid", InvalidReason.tooLargeFile),
        ),
      );
      final file = _enteFile("local-prep-invalid")..uploadedFileID = 123;

      await expectLater(
        uploader.forceUpload(file, 1),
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
      expect(locksDB.isCurrentlyLocked("local-prep-invalid"), isFalse);
    },
  );

  test(
    "preserves primary error when artifact cleanup and lock release fail",
    () async {
      final sourceFile = File(p.join(tempDir.path, "cleanup_fail_source.jpg"))
        ..writeAsStringSync("ok");
      const blockingDirName = "non_empty_encrypted_dir";
      final blockingDir = Directory(p.join(tempDir.path, blockingDirName))
        ..createSync(recursive: true);
      File(p.join(blockingDir.path, "child.bin")).writeAsStringSync("keep");

      final primaryError = MultiPartError("corrupt multipart");
      locksDB.encryptedFileName = blockingDirName;
      locksDB.throwOnReleaseLock = true;
      multiPartUploader.getEncryptionResultError = primaryError;

      final uploader = _uploader(
        locksDB,
        tempDir,
        multiPartUploader: multiPartUploader,
        getUploadData: (_) async => _mediaData(sourceFile),
      );
      final file = _enteFile("local-cleanup-fail");

      await expectLater(
        uploader.forceUpload(file, 1),
        throwsA(same(primaryError)),
      );

      expect(locksDB.deletedMultipartTracks, ["local-cleanup-fail"]);
      expect(locksDB.releaseAttempts, 1);
    },
  );

  test(
    "preserves resumed multipart encrypted file on transient error and releases lock",
    () async {
      final sourceFile = File(p.join(tempDir.path, "resume_source.jpg"))
        ..writeAsStringSync("ok");
      const encFileName = "upload_file_existing.encrypted";
      final encFile = File(p.join(tempDir.path, encFileName))
        ..writeAsStringSync("ciphertext");

      final transientError = StateError("transient");
      locksDB.encryptedFileName = encFileName;
      multiPartUploader.getEncryptionResultError = transientError;

      final uploader = _uploader(
        locksDB,
        tempDir,
        multiPartUploader: multiPartUploader,
        getUploadData: (_) async => _mediaData(sourceFile),
      );
      final file = _enteFile("local-resume-transient");

      await expectLater(
        uploader.forceUpload(file, 1),
        throwsA(same(transientError)),
      );

      expect(encFile.existsSync(), isTrue);
      expect(locksDB.deletedMultipartTracks, isEmpty);
      expect(locksDB.isCurrentlyLocked("local-resume-transient"), isFalse);
    },
  );
}

FileUploader _uploader(
  UploadLocksDB uploadLocks,
  Directory tempDir, {
  required MultiPartUploader multiPartUploader,
  required Future<MediaUploadData> Function(EnteFile) getUploadData,
}) => FileUploader.forTesting(
  uploadLocks: uploadLocks,
  getUploadData: getUploadData,
  allowUpload: (_) => true,
  getTempDirectory: () => "${tempDir.path}/",
  multiPartUploader: multiPartUploader,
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

class _FakeMultiPartUploader extends Fake implements MultiPartUploader {
  Object? getEncryptionResultError;

  @override
  Future<FileEncryptResult> getEncryptionResult(
    String localId,
    String fileHash,
    int collectionID,
    String encFileName,
  ) {
    if (getEncryptionResultError != null) {
      return Future<FileEncryptResult>.error(getEncryptionResultError!);
    }
    throw UnimplementedError();
  }
}

class _InMemoryUploadLocksDB extends Fake implements UploadLocksDB {
  final Map<String, String> _locks = {};
  final List<String> deletedMultipartTracks = [];
  int releaseAttempts = 0;
  bool throwOnGetEncryptedFileName = false;
  bool throwOnReleaseLock = false;
  String? encryptedFileName;

  bool isCurrentlyLocked(String id) => _locks.containsKey(id);

  @override
  Future<bool> tryAcquireLock(String id, String owner, int time) async {
    if (_locks.containsKey(id)) {
      return false;
    }
    _locks[id] = owner;
    return true;
  }

  @override
  Future<int> releaseLock(String id, String owner) async {
    releaseAttempts++;
    if (throwOnReleaseLock) {
      throw StateError("release failure");
    }
    return _locks.remove(id) == owner ? 1 : 0;
  }

  @override
  Future<String> getLockData(String id) async =>
      _locks[id] ?? "No lock for $id";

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

  @override
  Future<void> deleteMultipartTrack(String localId) async {
    deletedMultipartTracks.add(localId);
  }
}
