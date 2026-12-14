import 'dart:convert';
import 'dart:typed_data' show Uint8List;

import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:logging/logging.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/metadata/file_magic.dart';
import 'package:photos/services/authenticated_session.dart';
import 'package:photos/services/collections_service.dart';
import 'package:photos/src/rust/api/pending_uploads_api.dart' as rust;
import 'package:photos/src/rust/third_party/ente_frb_lib/session.dart';

class PendingUpload {
  PendingUpload(this.file, this.createdAt);

  final EnteFile file;
  final int createdAt;
}

class PendingUploadsService {
  PendingUploadsService(this._session, this._collectionKey);

  static final instance = PendingUploadsService(
    authenticatedSession,
    CollectionsService.instance.getCollectionKey,
  );

  final _logger = Logger('PendingUploadsService');
  final Session Function() _session;
  final Uint8List Function(int) _collectionKey;

  Future<List<PendingUpload>> load(int collectionID) async {
    final pending = await rust.pendingUploads(
      session: _session(),
      collectionId: collectionID,
      collectionKey: _collectionKey(collectionID),
    );
    for (final id in pending.unreadableIds.inner) {
      _logger.warning('Could not read pending upload $id');
    }
    final result = <PendingUpload>[];
    for (final row in pending.files) {
      try {
        final file = EnteFile()
          ..uploadedFileID = row.id
          ..collectionID = collectionID
          ..ownerID = row.ownerId
          ..encryptedKey = row.encryptedKey
          ..keyDecryptionNonce = row.keyDecryptionNonce
          ..fileDecryptionHeader = row.fileHeader
          ..thumbnailDecryptionHeader = row.thumbnailHeader!
          ..metadataDecryptionHeader = row.metadataHeader
          ..fileSize = row.fileSize
          ..applyMetadata(
            jsonDecode(utf8.decode(row.metadata)) as Map<String, dynamic>,
          )
          ..localID = null;
        if (row.publicMetadata case final metadata?) {
          file.pubMmdEncodedJson = utf8.decode(metadata);
          file.pubMmdVersion = row.publicMetadataVersion!;
          file.pubMagicMetadata = PubMagicMetadata.fromEncodedJson(
            file.pubMmdEncodedJson!,
          );
        }
        result.add(PendingUpload(file, row.addedAt ?? 0));
      } catch (error, stack) {
        _logger.warning(
          'Could not read pending upload ${row.id}',
          error,
          stack,
        );
      }
    }
    return result;
  }

  Stream<List<int>> submit(
    int collectionID,
    ReviewChoice choice,
    List<int> ids,
  ) async* {
    final events = rust.reviewPendingUploads(
      session: _session(),
      collectionId: collectionID,
      review: choice,
      fileIds: Int64List.fromList(ids),
    );
    await for (final event in events) {
      switch (event) {
        case rust.ReviewEvent_Reviewed(:final ids):
          yield ids.inner;
        case rust.ReviewEvent_Failed(:final error):
          throw error;
      }
    }
  }
}

typedef ReviewChoice = rust.Review;

class ReviewQueue {
  final Map<int, ReviewChoice> choices = {};
  final List<(int, ReviewChoice?)> _history = [];

  int get approveCount =>
      choices.values.where((choice) => choice == ReviewChoice.approve).length;
  int get rejectCount =>
      choices.values.where((choice) => choice == ReviewChoice.reject).length;

  void choose(int id, ReviewChoice choice) {
    _history.add((id, choices[id]));
    choices[id] = choice;
  }

  void undo() {
    if (_history.isEmpty) return;
    final (id, previous) = _history.removeLast();
    if (previous == null) {
      choices.remove(id);
    } else {
      choices[id] = previous;
    }
  }

  void remove(Iterable<int> ids) {
    for (final id in ids) {
      choices.remove(id);
    }
    _history.removeWhere((entry) => !choices.containsKey(entry.$1));
  }

  void retain(Iterable<int> liveIDs) {
    final live = liveIDs.toSet();
    choices.removeWhere((id, _) => !live.contains(id));
    _history.removeWhere((entry) => !live.contains(entry.$1));
  }
}
