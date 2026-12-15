import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:logging/logging.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/models/file/extensions/file_props.dart";
import "package:photos/models/ml/ml_versions.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/ml_run_control.dart";
import "package:photos/src/rust/api/ml_db_api.dart" as rust;
import "package:photos/utils/file_key.dart";
import "package:photos/utils/ml_util.dart";

final _logger = Logger("LocalGalleryMLCarryOver");

Future<List<FileMLInstruction>> getLocalGalleryCarryOverCandidates(
  List<FileMLInstruction> instructions,
) async {
  try {
    final localIntIDs = await _localIntIDsForCarryOver(instructions);
    if (localIntIDs.isEmpty) return [];
    final carriable = instructions
        .where(
          (instruction) =>
              _canCarryOver(instruction) &&
              instruction.shouldRunFaces &&
              instruction.shouldRunClip &&
              localIntIDs.containsKey(instruction.file.localID),
        )
        .toList();
    final candidates = <FileMLInstruction>[];
    for (final chunk in carriable.chunks(embeddingFetchLimit)) {
      final coverage = {
        for (final covered
            in await MLDataDB.localGalleryInstance.localGalleryCoverage(
              chunk
                  .map((instruction) => localIntIDs[instruction.file.localID]!)
                  .toSet()
                  .toList(),
            ))
          covered.localId: covered,
      };
      candidates.addAll(
        chunk.where((instruction) {
          final covered = coverage[localIntIDs[instruction.file.localID]!];
          return covered != null && covered.faces && covered.clip;
        }),
      );
    }
    return candidates;
  } catch (e, s) {
    _logger.warning("Could not find local gallery ML carry-over files", e, s);
    return [];
  }
}

Future<List<FileMLInstruction>> carryOverLocalGalleryMLData(
  List<FileMLInstruction> instructions, {
  required String client,
  MlRunControl? control,
}) async {
  Set<FileMLInstruction> failedUploads = {};
  try {
    failedUploads = await _carryOver(
      instructions,
      client: client,
      control: control,
    );
  } catch (e, s) {
    _logger.warning("Could not carry over local gallery ML data", e, s);
  }
  return instructions
      .where(
        (instruction) =>
            instruction.pendingML && !failedUploads.contains(instruction),
      )
      .toList();
}

Future<Set<FileMLInstruction>> _carryOver(
  List<FileMLInstruction> instructions, {
  required String client,
  MlRunControl? control,
}) async {
  final carriable = instructions
      .where((instruction) => instruction.remoteMLStateKnown)
      .toList();
  final localIntIDs = await _localIntIDsForCarryOver(carriable);
  if (localIntIDs.isEmpty) return {};
  final coverage = {
    for (final covered
        in await MLDataDB.localGalleryInstance.localGalleryCoverage(
          localIntIDs.values.toSet().toList(),
        ))
      covered.localId: covered,
  };

  final failedUploads = <FileMLInstruction>{};
  int carriedFileCount = 0;
  bool carriedClip = false;
  for (final instruction in carriable) {
    if (control?.stopRequested ?? false) break;
    final localIntID = localIntIDs[instruction.file.localID];
    if (localIntID == null || !_canCarryOver(instruction)) continue;
    final covered = coverage[localIntID];
    if (covered == null ||
        (instruction.shouldRunFaces && !covered.faces) ||
        (instruction.shouldRunClip && !covered.clip)) {
      continue;
    }
    final fileID = instruction.file.uploadedFileID!;
    final rust.CarriedOver carried;
    try {
      carried = await MLDataDB.instance.carryOverLocalGallery(
        rust.CarryOverRequest(
          localId: localIntID,
          fileId: fileID,
          key: getFileKey(instruction.file),
          faces: instruction.shouldRunFaces,
          clip: instruction.shouldRunClip,
          remoteJson: instruction.existingRemoteMLJson,
        ),
        client: client,
      );
    } catch (e, s) {
      _logger.warning("Could not carry over ML for $fileID", e, s);
      failedUploads.add(instruction);
      continue;
    }
    switch (carried) {
      case rust.CarriedOver_Stored(:final faces, :final clip):
        if (faces) instruction.shouldRunFaces = false;
        if (clip) {
          instruction.shouldRunClip = false;
          carriedClip = true;
        }
        carriedFileCount++;
      case rust.CarriedOver_Incomplete():
        break;
      case rust.CarriedOver_Unusable(:final message):
        _logger.warning("Local gallery ML for $fileID is unusable: $message");
      case rust.CarriedOver_Failed(:final message):
        _logger.warning(
          "Could not upload carried-over ML for $fileID: $message",
        );
        failedUploads.add(instruction);
    }
  }

  if (carriedFileCount > 0) {
    if (carriedClip) magicCacheService.queueUpdate("ML carried over");
    _logger.info(
      "Carried over local gallery ML results for $carriedFileCount files",
    );
  }
  return failedUploads;
}

bool _canCarryOver(FileMLInstruction instruction) =>
    instruction.file.isOwner &&
    (instruction.file.localID ?? '').isNotEmpty &&
    (instruction.shouldRunFaces || instruction.shouldRunClip);

Future<Map<String, int>> _localIntIDsForCarryOver(
  List<FileMLInstruction> instructions,
) async {
  final localIDs = {
    for (final instruction in instructions)
      if (_canCarryOver(instruction)) instruction.file.localID!,
  };
  if (localIDs.isEmpty || !await MLDataDB.hasLocalGalleryDatabase()) {
    return {};
  }
  return OfflineFilesDB.instance.getLocalIntIdsForLocalIds(localIDs);
}
