import "dart:ui" as ui;

import "package:ente_components/ente_components.dart";
import "package:flutter/rendering.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/ui/components/progress_button.dart";

void main() {
  testWidgets("the straight progress bar reaches both rounded edges", (
    tester,
  ) async {
    const boundaryKey = ValueKey("progress button");
    for (final (theme, direction) in [
      (lightThemeData, TextDirection.ltr),
      (darkThemeData, TextDirection.rtl),
    ]) {
      for (final value in [0.0, 0.01, 1.0]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Directionality(
              textDirection: direction,
              child: Center(
                child: SizedBox(
                  width: 280,
                  child: RepaintBoundary(
                    key: boundaryKey,
                    child: ProgressButton(
                      label: "Add",
                      progressLabel: "Please wait…",
                      progress: value,
                      onTap: () async {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final indicator = tester.widget<LinearProgressIndicator>(
          find.byType(LinearProgressIndicator),
        );
        final fill = indicator.color!;
        final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(boundaryKey),
        );
        final filled = await tester.runAsync(() async {
          const scale = 2.0;
          final image = await boundary.toImage(pixelRatio: scale);
          addTearDown(image.dispose);
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          bool isFilled(int x, int y) {
            final rgb = data.getUint32((y * image.width + x) * 4) >> 8;
            final pixel = Color(0xff000000 | rgb);
            const tolerance = 4 / 255;
            return (pixel.r - fill.r).abs() <= tolerance &&
                (pixel.g - fill.g).abs() <= tolerance &&
                (pixel.b - fill.b).abs() <= tolerance;
          }

          final bandTop = image.height - (Spacing.xs * scale).toInt();
          const left = 20;
          final right = image.width - left - 1;
          final (start, end) = direction == TextDirection.ltr
              ? (left, right)
              : (right, left);
          return (
            start: isFilled(start, bandTop + 1),
            end: isFilled(end, bandTop + 1),
            middle: isFilled(image.width ~/ 2, image.height - 2),
            above: isFilled(left, bandTop - 2) || isFilled(right, bandTop - 2),
          );
        });
        expect(filled, (
          start: value > 0,
          end: value == 1,
          middle: value == 1,
          above: false,
        ), reason: "$direction at $value");
      }
    }
  });
}
