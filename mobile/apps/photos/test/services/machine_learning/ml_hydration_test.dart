import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photos/db/files_db.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/src/rust/api/ml_db_api.dart';
import 'package:photos/utils/ml_util.dart';

UploadedFileRow row(int fileID, int? collectionID) => (
  generatedID: fileID * 10 + (collectionID ?? 0),
  uploadedFileID: fileID,
  collectionID: collectionID,
  ownerID: 1,
  fileType: FileType.image,
);

void main() {
  test(
    'filters stale memberships before deduplication and keeps hidden files hidden',
    () {
      final rows = selectIndexableFileRows(
        [row(1, 1), row(1, 2), row(2, 1), row(3, 2), row(3, 3), row(4, null)],
        activeCollectionIDs: {2, 3},
        hiddenCollectionIDs: {3},
      );
      expect(rows.visible, [row(1, 2)]);
      expect(rows.hidden, [row(3, 3)]);
    },
  );

  test(
    'a skipped file can be indexed when a later batch supplies its key',
    () async {
      final files = [
        for (var id = 1; id <= 3; id++)
          FileMLInstruction(
            file: EnteFile()..uploadedFileID = id,
            mode: MLMode.enteGallery,
            shouldRunFaces: true,
            shouldRunClip: true,
          ),
      ];
      final skipped = await hydrateRemoteMLDataForInstructions(
        [files.last],
        fileKey: (_) => throw StateError('missing key'),
        hydrate: (_) => fail('Nothing to fetch'),
      );
      expect(skipped, isEmpty);

      final pending = await hydrateRemoteMLDataForInstructions(
        files,
        fileKey: (file) {
          if (file.uploadedFileID == 1) throw StateError('missing key');
          return Uint8List(32);
        },
        hydrate: (requests) async {
          expect(requests.map((r) => r.fileId), [2, 3]);
          return const [
            HydratedFile(fileId: 3, hydration: Hydration.absent()),
            HydratedFile(fileId: 2, hydration: Hydration.unavailable()),
          ];
        },
      );
      expect(pending, [files.last]);
      expect(files.where((i) => i.remoteMLStateKnown), [files.last]);
    },
  );
}
