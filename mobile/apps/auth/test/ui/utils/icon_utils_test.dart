import 'dart:convert';
import 'dart:io';

import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_auth/ui/utils/icon_utils.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/rust.dart';

void main() {
  setUpAll(() async {
    if (rustTestSkipReason == null) {
      await initializeTestRust();
    }
  });

  test(
    'Rust IconCatalog resolves all registry entries to valid SVG assets',
    () async {
      final simpleBytes = File(
        'assets/simple-icons/_data/simple-icons.json',
      ).readAsBytesSync();
      final customBytes = File(
        'assets/custom-icons/_data/custom-icons.json',
      ).readAsBytesSync();
      final catalog = await icons_api.loadIconCatalog(
        simpleIconsJson: simpleBytes,
        customIconsJson: customBytes,
      );

      final missingAssets = <String>[];
      final count = catalog.len();
      expect(count, greaterThan(3000));
      for (var i = 0; i < count; i++) {
        final icon = catalog.entryAt(index: i)!;
        _expectAssetExists(IconUtils.assetPath(icon), missingAssets);
        final resolved = catalog.resolve(
          provider: icon.title,
          preferWebsite: false,
        );
        if (resolved case icons_api.ResolvedIcon_Bundled(icon: final matched)) {
          if (matched != icon) {
            missingAssets.add(
              'picker mismatch for ${icon.title}: resolved to ${matched.title}',
            );
          }
        } else {
          missingAssets.add('picker entry did not resolve: ${icon.title}');
        }
      }

      final allTitles = [
        ...(json.decode(utf8.decode(simpleBytes)) as List<dynamic>).map(
          (raw) => (raw as Map<String, dynamic>)['title'].toString(),
        ),
        ...((json.decode(utf8.decode(customBytes))
                    as Map<String, dynamic>)['icons']
                as List<dynamic>)
            .map((raw) => (raw as Map)['title'].toString()),
      ];
      for (final title in allTitles) {
        final resolved = catalog.resolve(provider: title, preferWebsite: false);
        if (resolved case icons_api.ResolvedIcon_Bundled(:final icon)) {
          _expectAssetExists(IconUtils.assetPath(icon), missingAssets);
        } else {
          missingAssets.add('unresolved icon: $title');
        }
      }

      expect(missingAssets, isEmpty);
    },
    skip: rustTestSkipReason,
  );
}

void _expectAssetExists(String assetPath, List<String> missingAssets) {
  final asset = File(assetPath);
  if (!asset.existsSync()) {
    missingAssets.add(assetPath);
  } else if (asset.lengthSync() == 0) {
    missingAssets.add('$assetPath is empty');
  }
}
