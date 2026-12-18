import 'package:flutter_test/flutter_test.dart';
import 'package:photos/models/file/file.dart';
import 'package:photos/models/selected_files.dart';
import 'package:photos/ui/viewer/gallery/swipe_to_select_helper.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final files = List.generate(9, (i) => EnteFile()..generatedID = 9 - i);
  late SelectedFiles selection;
  late SwipeToSelectHelper helper;

  Iterable<int?> selectedIDs() =>
      selection.files.map((file) => file.generatedID);

  setUp(() {
    selection = SelectedFiles();
    helper = SwipeToSelectHelper(allFiles: files, selectedFiles: selection);
    addTearDown(selection.dispose);
    addTearDown(helper.dispose);
  });

  test('backward drag across rows selects skipped photos in drag order', () {
    helper
      ..startSelection(files[8])
      ..updateSelection(files[7])
      ..updateSelection(files[1])
      ..updateSelection(files[0])
      ..endSelection();

    expect(selectedIDs(), [1, 2, 3, 4, 5, 6, 7, 8, 9]);
  });

  test('forward drag preserves the order of earlier individual taps', () {
    selection
      ..toggleSelection(files[8])
      ..toggleSelection(files[6]);
    helper
      ..startSelection(files[0])
      ..updateSelection(files[4])
      ..endSelection();

    expect(selectedIDs(), [1, 3, 9, 8, 7, 6, 5]);
  });

  test('reversing shrinks the range and then crosses the starting photo', () {
    helper
      ..startSelection(files[4])
      ..updateSelection(files[0])
      ..updateSelection(files[2]);
    expect(selectedIDs(), [5, 6, 7]);

    helper.updateSelection(files[8]);
    expect(selectedIDs(), [5, 4, 3, 2, 1]);

    helper.updateSelection(files[6]);
    expect(selectedIDs(), [5, 4, 3]);

    helper.updateSelection(files[0]);
    expect(selectedIDs(), [5, 6, 7, 8, 9]);
  });
}
