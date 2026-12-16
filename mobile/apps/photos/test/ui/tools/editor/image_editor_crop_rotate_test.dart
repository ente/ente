import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:photos/ui/tools/editor/image_editor/image_editor_crop_rotate.dart';
import 'package:pro_image_editor/pro_image_editor.dart';

void main() {
  testWidgets('image infos match the editor decode for the same size', (
    tester,
  ) async {
    final bytes = Uint8List.fromList(
      img.encodePng(img.Image(width: 400, height: 300)),
    );
    const screenSize = Size(390, 700);
    final rotatedCrop = TransformConfigs(
      angle: pi / 2,
      cropRect: const Rect.fromLTWH(10, 20, 150, 120),
      originalSize: const Size(300, 400),
      cropEditorScreenRatio: 1,
      scaleUser: 1.5,
      scaleRotation: 1,
      aspectRatio: -1,
      flipX: false,
      flipY: true,
      offset: const Offset(4, 8),
    );

    await tester.runAsync(() async {
      for (final configs in [TransformConfigs.empty(), rotatedCrop]) {
        final infos = imageEditorImageInfos(
          const Size(400, 300),
          screenSize,
          configs,
        );
        final decoded = await decodeImageInfos(
          bytes: bytes,
          screenSize: screenSize,
          configs: configs,
        );
        expect(infos, decoded);
        expect(infos.originalRenderedSize, decoded.originalRenderedSize);
      }
    });
  });
}
