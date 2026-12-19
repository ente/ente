import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:image/image.dart" as img;
import "package:intl/date_symbol_data_local.dart";
import "package:material_ui/material_ui.dart";
import "package:native_video_editor/native_video_editor.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/services/memories/memory_video_opening.dart";

void main() {
  setUpAll(() => initializeDateFormatting("en"));

  testWidgets("renders the viewer title and date as staggered layers", (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(360, 638),
            padding: EdgeInsets.only(bottom: 28),
          ),
          child: SizedBox(key: ValueKey("viewer")),
        ),
      ),
    );
    final opening = MemoryVideoOpening.fromViewer(
      tester.element(find.byKey(const ValueKey("viewer"))),
      title: "Weekend",
      memories: [
        for (final day in [4, 5])
          Memory(
            EnteFile()
              ..localDateTime = DateTime.utc(
                2026,
                7,
                day,
              ).microsecondsSinceEpoch,
            -1,
          ),
      ],
    );

    await tester.runAsync(() async {
      final directory = await Directory.systemTemp.createTemp(
        "memory-opening-",
      );
      try {
        final scratch = <File>[];
        Future<SlideshowOpening> render([Duration? clip, Duration? total]) =>
            opening.render(
              directory,
              size: const Size(360, 640),
              frameRate: 30,
              scratchFiles: scratch,
              checkCancellation: () {},
              firstVideoDuration: clip,
              availableDuration: total,
            );
        final result = await render();

        expect(scratch.map((file) => file.path), [
          result.path,
          result.subtitlePath,
        ]);
        expect(result.hold, const Duration(seconds: 2));
        expect(result.fade, const Duration(milliseconds: 880));
        expect(result.arrivalOffsetY, closeTo(12 / 638, 1e-6));

        final title = result.titleOpacity!;
        final date = result.subtitleOpacity!;
        expect(title.first, 0);
        expect(title[4], greaterThan(0));
        expect(date[4], 0);
        expect(date[7], greaterThan(0));
        expect(title[21], 1);
        expect(date[21], 1);
        expect(title[70], inExclusiveRange(0, 1));
        expect(title[70], date[70]);
        expect(title.last, 0);
        expect(date.last, 0);

        final titleRow = await _firstBrightRow(
          scratch.first,
          bottomAlpha: 0x6B,
        );
        final dateRow = await _firstBrightRow(scratch.last, bottomAlpha: 0);
        expect(titleRow, greaterThan(380));
        expect(dateRow, greaterThan(titleRow + 25));

        const clip = Duration(milliseconds: 1200);
        final shortOpening = await render(clip);
        expect(shortOpening.hold, clip);
        expect(shortOpening.titleOpacity![36], 1);
        expect(shortOpening.titleOpacity![44], inExclusiveRange(0, 1));
        expect(shortOpening.titleOpacity!.last, 0);

        final brief = await render(const Duration(milliseconds: 100));
        expect(brief.subtitleOpacity![21], greaterThan(0.99));
        expect(brief.subtitleOpacity!.last, 0);

        final solo = await render(clip, clip);
        expect(solo.subtitleOpacity![15], 1);
        expect(solo.titleOpacity![25], inExclusiveRange(0, 1));
        expect(solo.subtitleOpacity!.last, 0);
        expect(solo.hold + solo.fade, lessThan(clip));
      } finally {
        await directory.delete(recursive: true);
      }
    });
  });
}

Future<int> _firstBrightRow(File file, {required int bottomAlpha}) async {
  final image = img.decodePng(await file.readAsBytes())!;
  expect((image.width, image.height), (360, 640));
  expect(image.getPixel(12, 320).a, 0);
  expect(image.getPixel(12, 639).a, closeTo(bottomAlpha, 1));
  return image.firstWhere((pixel) => pixel.a > 128 && pixel.r > 128).y;
}
