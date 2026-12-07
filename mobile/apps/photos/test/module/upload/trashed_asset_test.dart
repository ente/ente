import "package:flutter_test/flutter_test.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/core/errors.dart";
import "package:photos/core/exceptions.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/module/download/file.dart";
import "package:photos/module/upload/upload_data.dart";

class _FakeAssetEnteFile extends EnteFile {
  _FakeAssetEnteFile(this._asset, {String localID = "1"}) {
    this.localID = localID;
    fileType = FileType.image;
  }

  final AssetEntity? _asset;

  @override
  Future<AssetEntity?> get getAsset async => _asset;
}

AssetEntity _trashedAsset() {
  return AssetEntity(
    id: "1",
    typeInt: 1,
    width: 100,
    height: 100,
    isTrashed: true,
  );
}

void main() {
  test(
    "getUploadDataFromEnteFile throws InvalidReason.assetTrashed when asset is trashed",
    () async {
      final file = _FakeAssetEnteFile(_trashedAsset());

      await expectLater(
        () => getUploadDataFromEnteFile(file),
        throwsA(
          isA<InvalidFileError>()
              .having((e) => e.reason, "reason", InvalidReason.assetTrashed)
              .having((e) => e, "locallyHandled", isA<LocallyHandledError>()),
        ),
      );
    },
  );

  test(
    "getFileContentIdentity throws InvalidReason.assetTrashed when asset is trashed",
    () async {
      final file = _FakeAssetEnteFile(_trashedAsset());

      await expectLater(
        () => getFileContentIdentity(file),
        throwsA(
          isA<InvalidFileError>().having(
            (e) => e.reason,
            "reason",
            InvalidReason.assetTrashed,
          ),
        ),
      );
    },
  );

  test(
    "doesLocalFileExist and getFile return false and null when asset is trashed",
    () async {
      final file = _FakeAssetEnteFile(_trashedAsset());

      expect(await doesLocalFileExist(file), isFalse);
      expect(await getFile(file, isOrigin: true), isNull);
    },
  );
}
