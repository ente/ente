import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:locker/services/collections/models/collection.dart';
import 'package:locker/services/files/sync/models/file.dart';
import 'package:locker/ui/mixins/search_mixin.dart';

void main() {
  testWidgets('search finds readable item details and skips passwords', (
    tester,
  ) async {
    EnteFile item(String title, Map<String, String> data) => EnteFile()
      ..title = title
      ..pubMmdEncodedJson = jsonEncode({
        'info': {'data': data},
      });

    final state = GlobalKey<_SearchState>();
    await tester.pumpWidget(
      _Search(
        key: state,
        files: [
          item('Library', {
            'username': 'Casey',
            'password': 'Garden gate',
            'notes': 'City branch',
          }),
          item('Directions', {'content': 'Meet at the Garden gate'}),
          item('Passport', {'location': 'Top shelf'}),
          item('Help desk', {'contactDetails': '555-0101'}),
          EnteFile()..title = 'Itinerary.pdf',
        ],
      ),
    );

    List<String?> results(String query) {
      state.currentState!.updateSearchQuery(query);
      return state.currentState!.results.map((f) => f.title).toList();
    }

    expect(results(' GARDEN '), ['Directions']);
    expect(results('asey'), ['Library']);
    expect(results('branch'), ['Library']);
    expect(results('shelf'), ['Passport']);
    expect(results('0101'), ['Help desk']);
    expect(results('itinerary'), ['Itinerary.pdf']);
  });
}

class _Search extends StatefulWidget {
  final List<EnteFile> files;
  const _Search({required super.key, required this.files});

  @override
  State<_Search> createState() => _SearchState();
}

class _SearchState extends State<_Search> with SearchMixin<_Search> {
  List<EnteFile> results = [];

  @override
  List<Collection> get allCollections => const [];

  @override
  List<EnteFile> get allFiles => widget.files;

  @override
  void onSearchResultsChanged(
    List<Collection> collections,
    List<EnteFile> files,
  ) {
    results = files;
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
