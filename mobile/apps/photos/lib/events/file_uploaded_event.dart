import "dart:typed_data";

import "package:photos/events/event.dart";
import "package:photos/models/file/file.dart";

class FileUploadedEvent extends Event {
  final EnteFile file;
  final Uint8List? thumbnail;
  final bool isReupload;

  FileUploadedEvent(this.file, {this.thumbnail, this.isReupload = false});
}
