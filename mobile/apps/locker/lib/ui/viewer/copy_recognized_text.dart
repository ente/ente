import "dart:math" show min;

import "package:ente_components/ente_components.dart";
import "package:ente_strings/ente_strings.dart";
import "package:ente_ui/ocr/text_detection.dart";
import "package:ente_ui/ocr/text_reading_order.dart";
import "package:ente_ui/utils/toast_util.dart";
import "package:flutter/services.dart";
import "package:locker/services/ocr/document_ocr.dart";
import "package:logging/logging.dart";
import "package:material_ui/material_ui.dart";

final _logger = Logger("DocumentOcr");

Future<void> copyRecognizedText(
  BuildContext context,
  Future<TextDetectionResult> Function() recognize,
) async {
  final l10n = context.strings;
  final progress = showLoadingComponent(
    context,
    l10n.ocrRecognizingText,
    isDismissible: true,
  );
  String? text;
  bool needsNetwork = false;
  try {
    final result = await recognize();
    text = _fullTextInReadingOrder(result.blocks).trim();
  } catch (error, stackTrace) {
    needsNetwork = isOcrModelNetworkError(error);
    _logger.warning("Could not recognize text", error.runtimeType, stackTrace);
  }
  if (!progress.isShowing()) return;
  await progress.hide();
  if (!context.mounted || ModalRoute.isCurrentOf(context) == false) return;
  if (needsNetwork || (text?.isEmpty ?? false)) {
    final retry = await showBottomSheetComponent<bool>(
      context: context,
      builder: (sheetContext) => BottomSheetComponent(
        message: needsNetwork
            ? l10n.ocrModelsNetworkRequiredError
            : l10n.ocrNoTextDetected,
        actions: [
          if (needsNetwork)
            ButtonComponent(
              label: l10n.retry,
              onTap: () => Navigator.of(sheetContext).pop(true),
            ),
        ],
      ),
    );
    if (retry == true &&
        context.mounted &&
        ModalRoute.isCurrentOf(context) != false) {
      await copyRecognizedText(context, recognize);
    }
    return;
  }
  if (text == null) {
    showShortToast(context, l10n.somethingWentWrongPleaseTryAgain);
    return;
  }
  try {
    await Clipboard.setData(ClipboardData(text: text));
    if (context.mounted) showShortToast(context, l10n.copiedToClipboard);
  } on PlatformException catch (error, stackTrace) {
    _logger.warning("Could not copy recognized text", error.code, stackTrace);
    if (context.mounted) {
      showShortToast(context, l10n.somethingWentWrongPleaseTryAgain);
    }
  }
}

String _fullTextInReadingOrder(List<TextBlock> blocks) {
  final items = [
    for (final (index, block) in blocks.indexed)
      TextReadingOrderBlock(
        index: index,
        bounds: block.boundingBox,
        text: block.text,
      ),
  ];
  final buffer = StringBuffer();
  Rect? previous;
  for (final index in orderTextBlocksForReading(items)) {
    final block = items[index];
    if (previous != null) {
      final next = block.bounds;
      final sameLine =
          (next.top - previous.top).abs() <
          min(previous.height, next.height) * 0.6;
      buffer.write(sameLine ? " " : "\n");
    }
    buffer.write(block.text);
    previous = block.bounds;
  }
  return buffer.toString();
}
