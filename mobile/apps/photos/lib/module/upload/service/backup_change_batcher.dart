import 'dart:async';

import 'package:photos/models/backup/backup_item.dart';
import 'package:photos/models/backup/backup_items_change.dart';

class BackupChangeBatcher {
  BackupChangeBatcher(this._onChange);

  final void Function(BackupItemsChange change) _onChange;
  final _upserts = <String, BackupItem>{};
  final _removedLocalIDs = <String>{};

  bool get _isEmpty => _upserts.isEmpty && _removedLocalIDs.isEmpty;

  void add(BackupItemsChange change) {
    if (change.removedLocalIDs.any(_upserts.containsKey) ||
        change.upserts.keys.any(_removedLocalIDs.contains)) {
      _flush();
    }
    if (_isEmpty) {
      scheduleMicrotask(_flush);
    }
    _upserts.addAll(change.upserts);
    _removedLocalIDs.addAll(change.removedLocalIDs);
  }

  void _flush() {
    if (_isEmpty) {
      return;
    }
    final change = BackupItemsChange(
      upserts: _upserts,
      removedLocalIDs: _removedLocalIDs,
    );
    _upserts.clear();
    _removedLocalIDs.clear();
    _onChange(change);
  }
}
