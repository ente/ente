import 'package:flutter_test/flutter_test.dart';
import 'package:locker/services/collections/models/collection_magic.dart';
import 'package:locker/services/files/sync/models/file.dart';
import 'package:locker/utils/file_sort_util.dart';

void main() {
  test('sorts names naturally in both directions with ID tie-breaks', () {
    final names = {
      5: 'File 10',
      4: 'Zebra',
      3: 'éclair',
      2: 'File 2',
      7: 'Eclipse',
      6: 'apple',
      1: 'apple',
    };
    final files = [
      for (final MapEntry(key: id, value: name) in names.entries)
        EnteFile()
          ..uploadedFileID = id
          ..title = name,
    ];
    List<int?> ids() => files.map((file) => file.uploadedFileID).toList();

    sortFilesByName(files, ascending: true);
    expect(ids(), [1, 6, 3, 7, 2, 5, 4]);

    sortFilesByName(files, ascending: false);
    expect(ids(), [4, 5, 2, 7, 3, 1, 6]);
  });

  test('only a saved descending name sort is Z-A', () {
    for (final (sortBy, asc, expected) in [
      (null, null, true),
      (null, false, true),
      (null, true, true),
      ('date', null, true),
      ('date', false, true),
      ('date', true, true),
      ('fileName', null, false),
      ('fileName', false, false),
      ('fileName', true, true),
    ]) {
      final metadata = CollectionPubMagicMetadata(sortBy: sortBy, asc: asc);
      expect(metadata.isNameAscending, expected, reason: '$sortBy, $asc');
    }
  });
}
