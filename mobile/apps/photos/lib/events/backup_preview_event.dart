import "dart:typed_data";

import "package:photos/events/event.dart";
import "package:photos/models/file/file.dart";

class BackupPreviewEvent extends Event {
  final EnteFile file;
  final Uint8List? thumbnail;

  BackupPreviewEvent(this.file, {this.thumbnail});
}
