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
          if (matched.title != icon.title ||
              matched.source != icon.source ||
              matched.stem != icon.stem ||
              matched.rgb != icon.rgb) {
            missingAssets.add(
              'picker mismatch for ${icon.title}: resolved to ${matched.title} (${matched.source}/${matched.stem})',
            );
          }
        } else {
          missingAssets.add('picker entry did not resolve: ${icon.title}');
        }
      }

      final simpleRegistry =
          json.decode(utf8.decode(simpleBytes)) as List<dynamic>;
      for (final raw in simpleRegistry.cast<Map<String, dynamic>>()) {
        final resolved = catalog.resolve(
          provider: raw['title'].toString(),
          preferWebsite: false,
        );
        if (resolved case icons_api.ResolvedIcon_Bundled(:final icon)) {
          _expectAssetExists(IconUtils.assetPath(icon), missingAssets);
        } else {
          missingAssets.add('unresolved simple icon: ${raw['title']}');
        }
      }

      final customRegistry =
          json.decode(utf8.decode(customBytes)) as Map<String, dynamic>;
      for (final raw
          in (customRegistry['icons'] as List<dynamic>).cast<Map>()) {
        final resolved = catalog.resolve(
          provider: raw['title'].toString(),
          preferWebsite: false,
        );
        if (resolved case icons_api.ResolvedIcon_Bundled(:final icon)) {
          _expectAssetExists(IconUtils.assetPath(icon), missingAssets);
        } else {
          missingAssets.add('unresolved custom icon: ${raw['title']}');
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
