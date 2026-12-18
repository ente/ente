import 'dart:convert';
import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:logging/logging.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/file/file_type.dart';
import 'package:photos/models/ml/face/box.dart';
import 'package:photos/services/machine_learning/face_thumbnail_generator.dart';
import 'package:photos/src/rust/api/image_processing_api.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/utils/face/face_thumbnail_cache.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'retries unsupported face-crop originals and reports corrupt inputs',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));
      final tempDir = Directory.systemTemp.createTempSync(
        'face_thumbnail_bridge_test_',
      );
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final records = <LogRecord>[];
      final subscription = Logger(
        'FaceThumbnailGenerator',
      ).onRecord.listen(records.add);
      addTearDown(subscription.cancel);

      const box = [FaceBox(x: 0.1, y: 0.1, width: 0.8, height: 0.8)];

      final pngFile = File('${tempDir.path}/sample.png')
        ..writeAsBytesSync(
          base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAEElEQVR4nGOod1CAIwbiOABwkw3xdO306gAAAABJRU5ErkJggg==',
          ),
        );
      final thumbnails = await FaceThumbnailGenerator.instance
          .generateFaceThumbnails(pngFile.path, box);
      expect(thumbnails, hasLength(1));
      expect(thumbnails.single.sublist(0, 2), [0xFF, 0xD8]);
      expect(records.where((r) => r.error != null), isEmpty);

      records.clear();
      final rawFile = File('${tempDir.path}/sample.rw2')
        ..writeAsBytesSync([0x49, 0x49, 0x55, 0x00]);
      await expectLater(
        FaceThumbnailGenerator.instance.generateFaceThumbnails(
          rawFile.path,
          box,
        ),
        throwsA(
          isA<UnsupportedFaceThumbnailException>().having(
            (e) => e.cause,
            'cause',
            isA<FaceThumbnailError_Unsupported>(),
          ),
        ),
      );
      expect(records.where((r) => r.error != null), isEmpty);

      records.clear();
      final cfaTiffFile = File('${tempDir.path}/cfa.tiff')
        ..writeAsBytesSync([
          0x49, 0x49, 0x2A, 0x00, 0x08, 0x00, 0x00, 0x00, //
          0x05, 0x00,
          0x00, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
          0x00,
          0x01, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
          0x00,
          0x02, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x08, 0x00, 0x00,
          0x00,
          0x03, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00,
          0x00,
          0x06, 0x01, 0x03, 0x00, 0x01, 0x00, 0x00, 0x00, 0x23, 0x80, 0x00,
          0x00,
          0x00, 0x00, 0x00, 0x00,
        ]);
      await expectLater(
        FaceThumbnailGenerator.instance.generateFaceThumbnails(
          cfaTiffFile.path,
          box,
        ),
        throwsA(
          isA<UnsupportedFaceThumbnailException>().having(
            (e) => e.cause,
            'cause',
            isA<FaceThumbnailError_Unsupported>(),
          ),
        ),
      );
      expect(records.where((r) => r.error != null), isEmpty);

      records.clear();
      final multibandJpeg = File('${tempDir.path}/two-component.jpg')
        ..writeAsBytesSync(
          base64Decode(
            '/9j/2wBDAAEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQH/wAAOCAAoACACAREAAhEA/8QAFAABAAAAAAAAAAAAAAAAAAAABP/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAKAgEAAgAAPwB4B4B4B4B4B4B4B4B4B4B4B4B4B4B4B4B4B4B4B4D/2Q==',
          ),
        );
      final thumbnail = File('${tempDir.path}/thumbnail.jpg')
        ..writeAsBytesSync(thumbnails.single);
      final uploaded = EnteFile()
        ..uploadedFileID = 42
        ..fileType = FileType.image;
      final loads = <String>[];
      final crops = await getFaceCrops(
        uploaded,
        {'face': box.single},
        loadOriginal: (_) async {
          loads.add('original');
          return multibandJpeg;
        },
        loadThumbnail: (_) async {
          loads.add('thumbnail');
          return thumbnail;
        },
      );
      expect(loads, ['original', 'thumbnail']);
      expect(crops!.keys, ['face']);
      expect(
        crops['face'],
        (await FaceThumbnailGenerator.instance.generateFaceThumbnails(
          thumbnail.path,
          box,
        )).single,
      );
      expect(records.where((r) => r.error != null), isEmpty);

      records.clear();
      final corruptJpeg = File('${tempDir.path}/broken.jpg')
        ..writeAsBytesSync([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02]);
      await expectLater(
        FaceThumbnailGenerator.instance.generateFaceThumbnails(
          corruptJpeg.path,
          box,
          fileTag: 'remote_42',
        ),
        throwsA(isA<FaceThumbnailError_Other>()),
      );
      final severeRecords = records
          .where((r) => r.level == Level.SEVERE && r.error != null)
          .toList();
      expect(severeRecords, hasLength(1));
      expect(severeRecords.single.message, contains('remote_42'));
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
