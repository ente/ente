import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:locker/services/files/sync/models/file.dart";

void sortFilesByName(List<EnteFile> files, {required bool ascending}) {
  final keyed = [
    for (final file in files)
      (file: file, name: file.displayName, key: nameSortKey(file.displayName)),
  ];
  keyed.sort((a, b) {
    final result = compareNames(a.name, b.name, aKey: a.key, bKey: b.key);
    if (result != 0) return ascending ? result : -result;
    return a.file.uploadedFileID!.compareTo(b.file.uploadedFileID!);
  });
  files.setAll(0, keyed.map((entry) => entry.file));
}
