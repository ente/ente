import "dart:async";

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/ocr/text_detection.dart";
import "package:flutter/services.dart";
import "package:flutter_test/flutter_test.dart";
import "package:locker/src/rust/third_party/ente_frb_lib/ocr.dart";
import "package:locker/ui/viewer/document_text_selection.dart";
import "package:material_ui/material_ui.dart";

void main() {
  const pageSize = Size(400, 800);
  const word = Offset(130, 200);
  const result = TextDetectionResult(
    imageSize: pageSize,
    blocks: [
      TextBlock(
        text: "alpha beta",
        confidence: 1,
        points: [
          Offset(100, 190),
          Offset(300, 190),
          Offset(300, 210),
          Offset(100, 210),
        ],
        characters: [],
      ),
    ],
  );

  Future<TransformationController> openPage(
    WidgetTester tester,
    Future<TextDetectionResult> Function() recognize,
  ) async {
    const viewport = Size.square(400);
    final transformation = TransformationController();
    addTearDown(transformation.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(viewport);
    await tester.pumpWidget(
      MaterialApp(
        theme: ComponentTheme.lightTheme(app: ComponentApp.locker),
        localizationsDelegates: StringsLocalizations.localizationsDelegates,
        home: InteractiveViewer(
          transformationController: transformation,
          constrained: false,
          child: SizedBox.fromSize(
            size: pageSize,
            child: DocumentTextSelection(
              transformation: transformation,
              viewport: viewport,
              panFirst: true,
              recognize: recognize,
              child: const ColoredBox(color: Colors.white),
            ),
          ),
        ),
      ),
    );
    return transformation;
  }

  testWidgets("long-press copies one word and a swipe scrolls the PDF", (
    tester,
  ) async {
    Object? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == "Clipboard.setData") clipboard = call.arguments;
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final view = await openPage(tester, () async => result);
    await tester.longPressAt(word);
    await tester.pumpAndSettle();
    await tester.tap(find.text("Copy"));
    await tester.pumpAndSettle();
    expect(clipboard, {"text": "alpha"});
    await tester.dragFrom(word, const Offset(0, -65));
    await tester.pumpAndSettle();
    expect(view.value.getTranslation().y, lessThan(0));
    expect(find.text("Copy"), findsNothing);

    view.value = Matrix4.translationValues(-160, -320, 0)
      ..scaleByDouble(2, 2, 1, 1);
    await tester.pumpAndSettle();
    await tester.longPressAt(const Offset(350, 80));
    await tester.pumpAndSettle();
    await tester.tap(find.text("Copy"));
    await tester.pumpAndSettle();
    expect(clipboard, {"text": "beta"});
  });

  testWidgets("OCR progress stays visible on a zoomed PDF", (tester) async {
    final pending = Completer<TextDetectionResult>();
    final view = await openPage(tester, () => pending.future);
    view.value = Matrix4.translationValues(-160, -320, 0)
      ..scaleByDouble(2, 2, 1, 1);
    await tester.pumpAndSettle();
    await tester.longPressAt(const Offset(350, 80));
    await tester.pump();
    final viewport = tester.getRect(find.byType(InteractiveViewer));
    expect(tester.getCenter(find.byType(LoadingComponent)), viewport.center);
    pending.complete(result);
    await tester.pumpAndSettle();
    expect(find.text("Copy"), findsOneWidget);
  });

  testWidgets("retrying offline OCR keeps an empty result visible", (
    tester,
  ) async {
    var online = false;
    await openPage(tester, () async {
      if (!online) {
        throw const RustOcrError.other(
          message:
              "ocr model download failed: Failed to download detector: network: offline",
        );
      }
      return const TextDetectionResult(imageSize: pageSize, blocks: []);
    });
    await tester.longPressAt(word);
    await tester.pumpAndSettle();
    expect(
      find.text(
        "Network connection required to download OCR models on first use",
      ),
      findsOneWidget,
    );
    online = true;
    await tester.tap(find.text("Retry"));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 10));
    expect(find.text("No text detected"), findsOneWidget);
    expect(find.text("Retry"), findsNothing);
  });
}
