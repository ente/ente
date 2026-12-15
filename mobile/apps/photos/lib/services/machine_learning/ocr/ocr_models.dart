export "package:ente_ui/ocr/text_detection.dart";

enum OcrModelComponent { detector, recognizer }

class ModelPreparationStatus {
  final bool isReady;
  final String? version;
  final String? modelPath;

  const ModelPreparationStatus({
    required this.isReady,
    this.version,
    this.modelPath,
  });
}

class OcrException implements Exception {
  final String code;
  final String message;
  final Object? details;

  const OcrException({required this.code, required this.message, this.details});

  @override
  String toString() => "OcrException($code, $message)";
}
