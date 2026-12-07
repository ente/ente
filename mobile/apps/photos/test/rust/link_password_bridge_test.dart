import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photos/src/rust/frb_generated.dart';
import 'package:photos/src/rust/third_party/ente_frb_lib/crypto.dart';

void main() {
  final library = Platform.environment['ENTE_PHOTOS_FRB_LIBRARY'] ?? '';

  test(
    'derives link password keys through the generated Dart bindings',
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));

      final first = await deriveInteractiveKey(password: 'link password');
      final second = await deriveInteractiveKey(password: 'link password');

      expect(first.key, hasLength(32));
      expect(first.salt, hasLength(16));
      expect(first.memLimit, BigInt.from(67108864));
      expect(first.opsLimit, 2);
      expect(second.salt, isNot(first.salt));
    },
    skip: library.isEmpty
        ? 'Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust'
        : false,
  );
}
