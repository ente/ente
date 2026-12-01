import "dart:math" as math;
import "dart:typed_data";

import "package:ente_pure_utils/ente_pure_utils.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/file/file_sort_order.dart";

int _compareFileIDs(EnteFile first, EnteFile second) {
  return (first.uploadedFileID ?? first.generatedID ?? 0).compareTo(
    second.uploadedFileID ?? second.generatedID ?? 0,
  );
}

void sortFilesByName(List<EnteFile> files, FileSortOrder order) {
  assert(order.isFilename);
  if (files.length < 2) return;
  // Folding inside the comparator is ~10x slower on accented names.
  final keyed = [
    for (final file in files)
      (file: file, name: file.displayName, key: nameSortKey(file.displayName)),
  ];
  keyed.sort((first, second) {
    final result = compareNames(
      first.name,
      second.name,
      aKey: first.key,
      bKey: second.key,
    );
    if (result != 0) return order.ascending ? result : -result;
    return _compareFileIDs(first.file, second.file);
  });
  for (var i = 0; i < files.length; i++) {
    files[i] = keyed[i].file;
  }
}

int compareByCaptureTime(
  EnteFile first,
  EnteFile second, {
  required bool ascending,
}) {
  var result = first.localCaptureTime.compareTo(second.localCaptureTime);
  if (result == 0) {
    result = (first.modificationTime ?? 0).compareTo(
      second.modificationTime ?? 0,
    );
  }
  return ascending ? result : -result;
}

const captureTimeChunkSize = 2500;

List<EnteFile> sortedByCaptureTime(
  List<EnteFile> files, {
  required bool ascending,
}) {
  final keys = _CaptureTimeSortKeys(files, ascending: ascending)
    ..read(0, files.length);
  return keys.sortedFiles();
}

Future<List<EnteFile>> sortedByCaptureTimeInChunks(
  List<EnteFile> files, {
  required bool ascending,
}) async {
  final snapshot = List<EnteFile>.of(files);
  final keys = _CaptureTimeSortKeys(snapshot, ascending: ascending);
  await _inCaptureTimeChunks(snapshot.length, keys.read);
  return keys.sortedFiles();
}

Future<void> cacheCaptureTimesInChunks(List<EnteFile> files) async {
  final snapshot = List<EnteFile>.of(files);
  await _inCaptureTimeChunks(snapshot.length, (start, end) {
    for (var i = start; i < end; i++) {
      snapshot[i].cacheLocalCaptureTime();
    }
  });
}

Future<void> _inCaptureTimeChunks(
  int length,
  void Function(int start, int end) visit,
) async {
  for (var start = 0; start < length; start += captureTimeChunkSize) {
    if (start > 0) await Future<void>.delayed(Duration.zero);
    visit(start, math.min(start + captureTimeChunkSize, length));
  }
}

class _CaptureTimeSortKeys {
  _CaptureTimeSortKeys(this.files, {required bool ascending})
    : _direction = ascending ? 1 : -1,
      _captureTimes = Int64List(files.length),
      _modificationTimes = Int64List(files.length);

  final List<EnteFile> files;
  final int _direction;
  final Int64List _captureTimes;
  final Int64List _modificationTimes;

  void read(int start, int end) {
    for (var i = start; i < end; i++) {
      _captureTimes[i] = _direction * files[i].localCaptureTime;
      _modificationTimes[i] = _direction * (files[i].modificationTime ?? 0);
    }
  }

  List<EnteFile> sortedFiles() {
    final order = _stableOrder(_captureTimes, _modificationTimes);
    return [for (final index in order) files[index]];
  }
}

Int32List _stableOrder(Int64List primary, Int64List secondary) {
  final count = primary.length;
  var source = Int32List(count);
  var target = Int32List(count);
  for (var i = 0; i < count; i++) {
    source[i] = i;
  }
  for (var width = 1; width < count; width *= 2) {
    for (var start = 0; start < count; start += 2 * width) {
      final middle = math.min(start + width, count);
      final end = math.min(start + 2 * width, count);
      var left = start;
      var right = middle;
      var next = start;
      while (left < middle && right < end) {
        final leftIndex = source[left];
        final rightIndex = source[right];
        final rightFirst =
            primary[rightIndex] < primary[leftIndex] ||
            (primary[rightIndex] == primary[leftIndex] &&
                secondary[rightIndex] < secondary[leftIndex]);
        if (rightFirst) {
          target[next++] = rightIndex;
          right++;
        } else {
          target[next++] = leftIndex;
          left++;
        }
      }
      while (left < middle) {
        target[next++] = source[left++];
      }
      while (right < end) {
        target[next++] = source[right++];
      }
    }
    final merged = target;
    target = source;
    source = merged;
  }
  return source;
}
