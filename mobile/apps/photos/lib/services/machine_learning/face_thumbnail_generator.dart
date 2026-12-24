import 'dart:typed_data' show Uint8List;

import "package:logging/logging.dart";
import "package:photos/models/ml/face/box.dart";
import "package:photos/src/rust/api/image_processing_api.dart"
    as rust_image_processing;
import "package:synchronized/synchronized.dart";

class UnsupportedFaceThumbnailException implements Exception {
  final Object cause;

  const UnsupportedFaceThumbnailException(this.cause);

  @override
  String toString() => "UnsupportedFaceThumbnailException: $cause";
}

class FaceThumbnailGenerator {
  final _logger = Logger('FaceThumbnailGenerator');
  final _lock = Lock();

  FaceThumbnailGenerator._privateConstructor();
  static final FaceThumbnailGenerator instance =
      FaceThumbnailGenerator._privateConstructor();
  factory FaceThumbnailGenerator() => instance;

  Future<List<Uint8List>> generateFaceThumbnails(
    String imagePath,
    List<FaceBox> faceBoxes, {
    String? fileTag,
  }) async {
    try {
      _logger.info(
        "Generating face thumbnails for ${faceBoxes.length} face boxes in $imagePath",
      );
      final faces = await _lock.synchronized(
        () => rust_image_processing.generateFaceThumbnails(
          imagePath: imagePath,
          faceBoxes: [
            for (final box in faceBoxes)
              rust_image_processing.RustFaceBox(
                x: box.x,
                y: box.y,
                width: box.width,
                height: box.height,
              ),
          ],
        ),
      );
      _logger.info("Generated face thumbnails");
      return faces;
    } catch (e, s) {
      final fileContext = fileTag == null ? "" : " for $fileTag";
      if (e
          case rust_image_processing.FaceThumbnailError_Unsupported(
                :final message,
              ) ||
              rust_image_processing.FaceThumbnailError_TooLarge(
                :final message,
              )) {
        _logger.info(
          "Skipping face thumbnails for unsupported or oversized image$fileContext: $message",
        );
        Error.throwWithStackTrace(UnsupportedFaceThumbnailException(e), s);
      }
      _logger.severe("Failed to generate face thumbnails$fileContext", e, s);
      rethrow;
    }
  }
}
