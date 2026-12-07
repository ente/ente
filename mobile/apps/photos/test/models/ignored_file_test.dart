import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/file/trash_file.dart';
import 'package:photos/models/ignored_file.dart';

void main() {
  group('IgnoredFile.fromTrashItem', () {
    test('returns null when trashFile is null', () {
      expect(IgnoredFile.fromTrashItem(null), isNull);
    });

    test('returns null when localID is null or empty', () {
      final nullLocalID = EnteTrashFile()
        ..localID = null
        ..title = 'photo.jpg'
        ..deviceFolder = 'Camera';
      expect(IgnoredFile.fromTrashItem(nullLocalID), isNull);

      final emptyLocalID = EnteTrashFile()
        ..localID = ''
        ..title = 'photo.jpg'
        ..deviceFolder = 'Camera';
      expect(IgnoredFile.fromTrashItem(emptyLocalID), isNull);
    });

    test('returns null when title is null or empty', () {
      final nullTitle = EnteTrashFile()
        ..localID = '10004745'
        ..title = null
        ..deviceFolder = 'Camera';
      expect(IgnoredFile.fromTrashItem(nullTitle), isNull);

      final emptyTitle = EnteTrashFile()
        ..localID = '10004745'
        ..title = ''
        ..deviceFolder = 'Camera';
      expect(IgnoredFile.fromTrashItem(emptyTitle), isNull);
    });

    test('returns null when deviceFolder is null', () {
      final nullFolder = EnteTrashFile()
        ..localID = '10004745'
        ..title = 'photo.jpg'
        ..deviceFolder = null;
      expect(IgnoredFile.fromTrashItem(nullFolder), isNull);
    });

    test('creates IgnoredFile when deviceFolder is empty string', () {
      final emptyFolder = EnteTrashFile()
        ..localID = '10004745'
        ..title = 'photo.jpg'
        ..deviceFolder = '';

      final ignored = IgnoredFile.fromTrashItem(emptyFolder);
      expect(ignored, isNotNull);
      expect(ignored!.localID, '10004745');
      expect(ignored.title, 'photo.jpg');
      expect(ignored.deviceFolder, '');
      expect(ignored.reason, kIgnoreReasonTrash);
    });

    test('creates IgnoredFile when all fields are non-empty', () {
      final trashFile = EnteTrashFile()
        ..localID = '10004745'
        ..title = 'photo.jpg'
        ..deviceFolder = 'Camera';

      final ignored = IgnoredFile.fromTrashItem(trashFile);
      expect(ignored, isNotNull);
      expect(ignored!.localID, '10004745');
      expect(ignored.title, 'photo.jpg');
      expect(ignored.deviceFolder, 'Camera');
      expect(ignored.reason, kIgnoreReasonTrash);
    });
  });
}
