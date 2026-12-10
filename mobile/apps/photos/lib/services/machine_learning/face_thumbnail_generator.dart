import 'dart:typed_data' show Uint8List;

import "package:logging/logging.dart";
import "package:photos/models/ml/face/box.dart";
import "package:photos/src/rust/api/image_processing_api.dart"
    as rust_image_processing;
import "package:synchronized/synchronized.dart";

final _unsupportedImageFormatError = RegExp(
  r'^decode error: (The file extension .+ was not recognized as an image format|The image format .+ is not supported)$',
);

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
    List<FaceBox> faceBoxes,
  ) async {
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
      _logger.severe("Failed to generate face thumbnails", e, s);

      if (e is String && _unsupportedImageFormatError.hasMatch(e)) {
        Error.throwWithStackTrace(UnsupportedFaceThumbnailException(e), s);
      }
      rethrow;
    }
  }
}
