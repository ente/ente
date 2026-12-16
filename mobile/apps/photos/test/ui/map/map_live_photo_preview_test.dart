import "dart:async";

import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:photo_manager/photo_manager.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_type.dart";
import "package:photos/ui/map/map_live_photo_preview.dart";

class _UnavailableLivePhoto extends EnteFile {
  int lookups = 0;
  final Completer<AssetEntity?>? pending;

  _UnavailableLivePhoto([this.pending]) {
    fileType = FileType.livePhoto;
  }

  @override
  Future<AssetEntity?> get getAsset async {
    lookups++;
    if (pending != null) return pending!.future;
    return null;
  }
}

void main() {
  testWidgets("only the still-focused pin loads after a pending lookup", (
    tester,
  ) async {
    final pending = Completer<AssetEntity?>();
    addTearDown(() {
      if (!pending.isCompleted) pending.complete(null);
    });
    final first = _UnavailableLivePhoto(pending)..localID = "first";
    final skipped = _UnavailableLivePhoto()..localID = "skipped";
    final last = _UnavailableLivePhoto()
      ..localID = "last"
      ..pubMmdEncodedJson = "{";
    Future<void> focus(EnteFile file) async {
      await tester.pumpWidget(MapLivePhotoPreview(file, key: ObjectKey(file)));
      await tester.pump(const Duration(seconds: 1));
    }

    await focus(first);
    await focus(skipped);
    await focus(last);
    expect(first.lookups, 1);
    expect(last.lookups, 0);
    pending.complete(null);
    await tester.pump();
    expect(skipped.lookups, 0);
    expect(last.lookups, 1);
  });
}
