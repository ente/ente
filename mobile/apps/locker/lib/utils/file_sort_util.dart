import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:locker/services/files/sync/models/file.dart";

void sortFilesByName(List<EnteFile> files, {required bool ascending}) {
  files.sort((a, b) {
    final result = compareNames(a.displayName, b.displayName);
    if (result != 0) return ascending ? result : -result;
    return a.uploadedFileID!.compareTo(b.uploadedFileID!);
  });
}
