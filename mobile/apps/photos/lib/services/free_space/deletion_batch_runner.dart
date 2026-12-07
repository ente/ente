import "dart:math";

import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:logging/logging.dart";

final _logger = Logger("DeletionBatchRunner");

enum LocalDeletionStatus { completed, cancelled, failed }

class DeletionBatchOutcome {
  final Set<String> removedIDs;
  final bool isCancelled;
  final bool isIncomplete;

  const DeletionBatchOutcome({
    required this.removedIDs,
    this.isCancelled = false,
    this.isIncomplete = false,
  });
}

class LocalDeletionResult {
  final LocalDeletionStatus status;
  final Set<String> deletedIDs;
  final bool shouldTryNextFallback;

  const LocalDeletionResult({
    required this.status,
    this.deletedIDs = const <String>{},
    this.shouldTryNextFallback = false,
  });

  bool get isCompleted => status == LocalDeletionStatus.completed;
  bool get isCancelled => status == LocalDeletionStatus.cancelled;
  bool get isFailed => status == LocalDeletionStatus.failed;
  bool get isTerminalFailure => isFailed && !shouldTryNextFallback;
}

Set<String> retainOriginalDeletionCandidates({
  required Iterable<String> refreshedLocalIDs,
  required Iterable<String> originalLocalIDs,
}) {
  return refreshedLocalIDs.toSet().intersection(originalLocalIDs.toSet());
}

DeletionBatchOutcome deletionOutcomeFromLocalMediaMutation({
  required LocalMediaMutationResult result,
  required bool canCheckpointMissingIDs,
}) {
  if (result.isCancelled) {
    return const DeletionBatchOutcome(
      removedIDs: <String>{},
      isCancelled: true,
    );
  }
  if (canCheckpointMissingIDs) {
    return DeletionBatchOutcome(
      removedIDs: {...result.affectedIDs, ...result.missingIDs},
    );
  }
  return DeletionBatchOutcome(
    removedIDs: result.affectedIDs.toSet(),
    isIncomplete: result.missingIDs.isNotEmpty,
  );
}

Future<LocalDeletionResult> executeDeletionBatches({
  required List<String> localIDs,
  required int batchSize,
  required Future<List<String>> Function(List<String>) deleteBatch,
  required Future<void> Function(Set<String>) checkpoint,
  bool emptyResultMeansCompleted = false,
  void Function(int completed, int total)? onProgress,
}) {
  return executeDeletionBatchesWithOutcome(
    localIDs: localIDs,
    batchSize: batchSize,
    deleteBatch: (batch) async {
      final returnedIDs = await deleteBatch(batch);
      final attemptedIDs = batch.toSet();
      final removedIDs = returnedIDs.toSet().intersection(attemptedIDs);
      final isCancelled =
          removedIDs.length != attemptedIDs.length &&
          !(removedIDs.isEmpty && emptyResultMeansCompleted);
      return DeletionBatchOutcome(
        removedIDs: removedIDs,
        isCancelled: isCancelled,
      );
    },
    checkpoint: checkpoint,
    onProgress: onProgress,
  );
}

Future<LocalDeletionResult> executeDeletionBatchesWithOutcome({
  required List<String> localIDs,
  required int batchSize,
  required Future<DeletionBatchOutcome> Function(List<String>) deleteBatch,
  required Future<void> Function(Set<String>) checkpoint,
  void Function(int completed, int total)? onProgress,
}) async {
  if (batchSize <= 0) {
    throw ArgumentError.value(batchSize, "batchSize", "Must be positive");
  }
  final uniqueLocalIDs = localIDs.toSet().toList();
  final deletedIDs = <String>{};
  if (uniqueLocalIDs.isEmpty) {
    return const LocalDeletionResult(status: LocalDeletionStatus.completed);
  }

  _logger.info("Batch size: $batchSize");
  for (var index = 0; index < uniqueLocalIDs.length; index += batchSize) {
    onProgress?.call(index, uniqueLocalIDs.length);
    final batch = uniqueLocalIDs
        .getRange(index, min(uniqueLocalIDs.length, index + batchSize))
        .toList();
    final attemptedIDs = batch.toSet();
    _logger.info("Trying to delete ${batch.length} files");

    late final DeletionBatchOutcome outcome;
    try {
      outcome = await deleteBatch(batch);
    } catch (e, s) {
      _logger.severe("Could not delete batch of ${batch.length} files", e, s);
      return LocalDeletionResult(
        status: LocalDeletionStatus.failed,
        deletedIDs: deletedIDs,
        shouldTryNextFallback: true,
      );
    }

    final removedIDs = outcome.removedIDs.intersection(attemptedIDs);
    if (removedIDs.isNotEmpty) {
      try {
        await checkpoint(removedIDs);
      } catch (e, s) {
        _logger.severe("Could not checkpoint deleted batch", e, s);
        return LocalDeletionResult(
          status: LocalDeletionStatus.failed,
          deletedIDs: deletedIDs..addAll(removedIDs),
        );
      }
      deletedIDs.addAll(removedIDs);
    }
    _logger.info("Deleted ${removedIDs.length} of ${batch.length} files");

    if (outcome.isCancelled) {
      _logger.info("Platform deletion was cancelled; stopping");
      return LocalDeletionResult(
        status: LocalDeletionStatus.cancelled,
        deletedIDs: deletedIDs,
      );
    }
    if (outcome.isIncomplete) {
      _logger.warning(
        "Platform deletion left unverified missing IDs; stopping without "
        "checkpointing them",
      );
      return LocalDeletionResult(
        status: LocalDeletionStatus.failed,
        deletedIDs: deletedIDs,
      );
    }
  }
  onProgress?.call(uniqueLocalIDs.length, uniqueLocalIDs.length);
  return LocalDeletionResult(
    status: LocalDeletionStatus.completed,
    deletedIDs: deletedIDs,
  );
}

LocalDeletionResult combineDeletionResults(
  LocalDeletionResult sharedMediaResult,
  LocalDeletionResult platformResult,
) {
  final deletedIDs = <String>{
    ...sharedMediaResult.deletedIDs,
    ...platformResult.deletedIDs,
  };
  if (platformResult.isCancelled) {
    return LocalDeletionResult(
      status: LocalDeletionStatus.cancelled,
      deletedIDs: deletedIDs,
    );
  }
  if (sharedMediaResult.isFailed || platformResult.isFailed) {
    final sharedFailureAllowsFallback =
        !sharedMediaResult.isFailed || sharedMediaResult.shouldTryNextFallback;
    final platformFailureAllowsFallback =
        !platformResult.isFailed || platformResult.shouldTryNextFallback;
    return LocalDeletionResult(
      status: LocalDeletionStatus.failed,
      deletedIDs: deletedIDs,
      shouldTryNextFallback:
          sharedFailureAllowsFallback && platformFailureAllowsFallback,
    );
  }
  return LocalDeletionResult(
    status: LocalDeletionStatus.completed,
    deletedIDs: deletedIDs,
  );
}
