import 'dart:async';

import "package:logging/logging.dart";
import "package:photos/core/errors.dart";
import "package:photos/service_locator.dart" show isLocalGalleryMode;
import "package:photos/services/machine_learning/ml_exceptions.dart";
import "package:photos/services/machine_learning/ml_model_download_service.dart";
import "package:photos/services/machine_learning/webgpu_execution_policy.dart";
import "package:photos/src/rust/api/ml_indexing_api.dart" as rust_ml;
import "package:photos/utils/isolate/isolate_operations.dart";
import "package:photos/utils/isolate/super_isolate.dart";
import "package:photos/utils/network_util.dart";

@pragma('vm:entry-point')
class MLComputer extends SuperIsolate {
  @override
  Logger get logger => _logger;
  final _logger = Logger('MLComputer');

  Future<void>? _clipTextWarmupFuture;

  @override
  String get isolateName => "MLComputerIsolate";

  @override
  bool get shouldAutomaticDispose => false;

  MLComputer._privateConstructor();
  static final MLComputer instance = MLComputer._privateConstructor();
  factory MLComputer() => instance;

  Future<Map<int, List<(int, double)>>> bulkVectorSearchWithKeys(
    List<int> fileIDs, {
    required double maxDistance,
    required bool exact,
  }) async {
    try {
      final result = await runInIsolate(
        IsolateOperation.bulkVectorSearchWithKeys,
        {"fileIDs": fileIDs, "maxDistance": maxDistance, "exact": exact},
      );
      return result;
    } catch (e, s) {
      _logger.severe("Could not run bulk vector search in MLComputer", e, s);
      rethrow;
    }
  }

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
      final isolateResult = await runInIsolate(IsolateOperation.runClipText, {
        "text": query,
        "assetsDir": assetsDir,
        "enableWebGpu": enableWebGpu,
      });
      if (isolateResult is RustCorruptModelException) {
        throw isolateResult;
      }
      if (isolateResult is ModelDownloadNetworkException) {
        throw isolateResult;
      }
      final textEmbedding = isolateResult as List<double>;
      return textEmbedding;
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
      _logger.severe("Could not run clip text in isolate", e, s);
      rethrow;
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
