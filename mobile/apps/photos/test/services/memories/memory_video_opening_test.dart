import "dart:io";

import "package:flutter_test/flutter_test.dart";
import "package:image/image.dart" as img;
import "package:intl/date_symbol_data_local.dart";
import "package:material_ui/material_ui.dart";
import "package:native_video_editor/native_video_editor.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/memories/memory.dart";
import "package:photos/services/memories/memory_video_opening.dart";
import "package:photos/ui/home/memories/memory_viewer_cards.dart";

void main() {
  setUpAll(() => initializeDateFormatting("en"));

  testWidgets("the opening date uses the span of the memory", (tester) async {
    const viewer = ValueKey("viewer");
    await tester.pumpWidget(const MaterialApp(home: SizedBox(key: viewer)));
    final context = tester.element(find.byKey(viewer));

    for (final (start, end, expected) in [
      (DateTime.utc(2026, 1, 4, 8), DateTime.utc(2026, 1, 4, 20), "4 Jan 2026"),
      (DateTime.utc(2026, 1, 4), DateTime.utc(2026, 1, 10), "Jan 2026"),
      (DateTime.utc(2026, 1, 4), DateTime.utc(2026, 2, 12), "Jan – Feb 2026"),
      (DateTime.utc(2025, 12, 30), DateTime.utc(2026, 1, 4), "2025 – 2026"),
    ]) {
      final memories = [
        for (final date in [end, start])
          Memory(EnteFile()..localDateTime = date.microsecondsSinceEpoch, -1),
      ];
      expect(memoryDateRange(context, memories), expected);
    }
  });

  testWidgets("shows both opening layers from the first frame", (tester) async {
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

        for (final opacity in [result.titleOpacity!, result.subtitleOpacity!]) {
          expect(opacity.first, 1);
          expect(opacity[60], 1);
          expect(opacity[70], inExclusiveRange(0, 1));
          expect(opacity.last, 0);
        }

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
        expect(brief.subtitleOpacity!.first, 1);
        expect(brief.subtitleOpacity!.last, 0);

        final solo = await render(clip, clip);
        expect(solo.subtitleOpacity!.first, 1);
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
