import 'dart:io';

import 'package:photos/models/file/file.dart';

const kIgnoreReasonTrash = "trash";

class IgnoredFile {
  final String? localID;
  final String? title;
  final String? deviceFolder;
  String reason;

  IgnoredFile(this.localID, this.title, this.deviceFolder, this.reason);

  static IgnoredFile? fromTrashItem(EnteFile? file, {bool? isAndroid}) {
    final localID = file?.localID;
    if (localID == null || localID.isEmpty) {
      return null;
    }
    final title = file?.title ?? '';
    final deviceFolder = file?.deviceFolder ?? '';
    if ((isAndroid ?? Platform.isAndroid) &&
        (title.isEmpty || deviceFolder.isEmpty)) {
      return null;
    }
    return IgnoredFile(localID, title, deviceFolder, kIgnoreReasonTrash);
  }
}
