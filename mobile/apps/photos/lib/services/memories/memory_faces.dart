import "package:flutter/foundation.dart" show setEquals, visibleForTesting;
import "package:logging/logging.dart";
import "package:photos/db/ml/db.dart";
import "package:photos/db/offline_files_db.dart";
import "package:photos/models/memories/smart_memory.dart";
import "package:photos/service_locator.dart";
import "package:photos/services/machine_learning/face_ml/person/person_service.dart";
import "package:photos/src/rust/api/ml_db_api.dart" show ImageFaceBoxes;

typedef MemoryFaces = Map<Object, ImageFaceBoxes>;

final _logger = Logger("MemoryFaces");
MemoryFaces _faces = const {};
Set<Object>? _fileIDs;
late Future<void> _ready;

MemoryFaces get memoryFaces => hasGrantedMLConsent ? _faces : const {};

@visibleForTesting
set memoryFaces(MemoryFaces faces) => _faces = faces;

void invalidateMemoryFaces() => _fileIDs = null;

void clearMemoryFaces() {
  invalidateMemoryFaces();
  _faces = const {};
}

Future<void> warmMemoryFaces(Iterable<SmartMemory> memories) async {
  if (!hasGrantedMLConsent || memories.isEmpty) {
    clearMemoryFaces();
    return;
  }
  final files = memories
      .expand((memory) => memory.memories)
      .map((item) => item.file);
  final ids = isLocalGalleryMode
      ? files.map((file) => file.localID).nonNulls.toSet()
      : files.map((file) => file.uploadedFileID).nonNulls.toSet();
  if (!setEquals(ids, _fileIDs)) {
    _fileIDs = ids;
    _ready = _cacheFaces(ids);
  }
  return _ready;
}

Future<void> _cacheFaces(Set<Object> ids) async {
  try {
    final faces = await _load(ids);
    if (identical(ids, _fileIDs)) _faces = faces;
  } catch (e, s) {
    _logger.warning("Failed to load faces for memories", e, s);
    if (identical(ids, _fileIDs)) clearMemoryFaces();
  }
}

Future<MemoryFaces> _load(Set<Object> ids) async {
  if (ids.isEmpty) return const {};
  if (ids is Set<int>) {
    final people = await PersonService.instance.getPersons();
    return MLDataDB.instance.getFaceBoxesForFileIDs(
      ids,
      hiddenPeople: {
        for (final person in people)
          if (person.data.hideFromMemories) person.remoteID,
      },
    );
  }
  final localIDs = await OfflineFilesDB.instance.getLocalIntIdsForLocalIds(
    ids.cast<String>(),
  );
  final faces = await MLDataDB.localGalleryInstance.getFaceBoxesForFileIDs(
    localIDs.values,
  );
  return {
    for (final MapEntry(:key, :value) in localIDs.entries) key: ?faces[value],
  };
}
