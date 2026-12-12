import "dart:io";

import "package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/services/memories/memory_sources.dart";
import "package:photos/src/rust/frb_generated.dart";

void main() {
  final library = Platform.environment["ENTE_PHOTOS_FRB_LIBRARY"] ?? "";

  test(
    "Memories and Rewind match junk album names through Rust",
    () async {
      await EntePhotosRust.init(externalLibrary: ExternalLibrary.open(library));

      expect(isJunkAlbumName("My WhatsApp Images"), isTrue);
      expect(isJunkAlbumName("İNSTAGRAM"), isTrue);
      expect(isJunkAlbumName("Screenshots"), isTrue);
      expect(isJunkAlbumName("Screen Shot"), isFalse);
      expect(isJunkAlbumName("Camera"), isFalse);
      expect(isJunkAlbumName(null), isFalse);
    },
    skip: library.isEmpty
        ? "Set ENTE_PHOTOS_FRB_LIBRARY to run against Rust"
        : false,
  );
}
