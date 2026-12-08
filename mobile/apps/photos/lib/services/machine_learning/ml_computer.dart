import "package:logging/logging.dart";
import "package:photos/core/errors.dart";
import "package:photos/service_locator.dart" show isLocalGalleryMode;
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/webgpu_execution_policy.dart";
import "package:photos/src/rust/api/ml_indexing_api.dart" as rust_ml;
import "package:photos/utils/network_util.dart";
import "package:synchronized/synchronized.dart";

class MLComputer {
  final _logger = Logger('MLComputer');
  final _clipTextLock = Lock();

  Future<void>? _clipTextWarmupFuture;

  MLComputer._privateConstructor();
  static final MLComputer instance = MLComputer._privateConstructor();
  factory MLComputer() => instance;

  Future<List<double>> runClipText(String query) async {
    try {
      final assetsDir = await MLModelDownloadService.instance
          .getAssetsDirectory();
      final hasModel = await rust_ml.isClipTextDownloaded(
        assetsDir: assetsDir,
        includeVocab: false,
      );
      if (!hasModel && !(isLocalGalleryMode || await canUseHighBandwidth())) {
        throw WiFiUnavailableError(
          "Could not download clip text model because high bandwidth "
          "connectivity is unavailable",
        );
      }
      final enableWebGpu = await webGpuExecutionPolicy.isEligible();
      return await _clipTextLock.synchronized(
        () => _encodeClipText(query, assetsDir, enableWebGpu),
      );
    } on WiFiUnavailableError catch (e, s) {
      _logger.warning(
        "Could not run clip text because model is unavailable",
        e,
        s,
      );
      rethrow;
    } on RustCorruptModelException catch (e) {
      _logger.severe("Rust ML reported a corrupt model at ${e.modelPath}");
      rethrow;
    } catch (e, s) {
      _logger.severe("Could not run clip text", e, s);
      rethrow;
    }
  }

  Future<List<double>> _encodeClipText(
    String text,
    String assetsDir,
    bool enableWebGpu,
  ) async {
    await rust_ml.setMlExecutionConfig(enableWebgpu: enableWebGpu);
    try {
      final result = await rust_ml.runClipTextRust(
        req: rust_ml.RunClipTextRequest(text: text, assetsDir: assetsDir),
      );
      return List<double>.from(result.embedding, growable: false);
    } on rust_ml.RustMlError_CorruptModel catch (e) {
      throw RustCorruptModelException(e.message);
    } on rust_ml.RustMlError_ModelDownloadNetwork catch (e) {
      throw ModelDownloadNetworkException(e.message);
    }
  }

  Future<void> warmUpClipTextEncoder() {
    _clipTextWarmupFuture ??= _warmUpClipTextEncoderInternal();
    return _clipTextWarmupFuture!;
  }

  Future<void> releaseClipTextEncoder() async {
    _clipTextWarmupFuture = null;
    try {
      await rust_ml.releaseClipTextModel();
      _logger.info("Released clip text model");
    } catch (e, s) {
      _logger.warning("Could not release clip text model", e, s);
    }
  }

  Future<void> _warmUpClipTextEncoderInternal() async {
    try {
      await runClipText("warm up text encoder");
    } catch (e, s) {
      _clipTextWarmupFuture = null;
      _logger.warning("Clip text warmup failed in MLComputer", e, s);
      rethrow;
    }
  }
}
