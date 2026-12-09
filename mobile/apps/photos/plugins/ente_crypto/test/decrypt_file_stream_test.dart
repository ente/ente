import "dart:typed_data";

import "package:ente_crypto/ente_crypto.dart";
import "package:flutter_sodium/flutter_sodium.dart";
import "package:flutter_test/flutter_test.dart";

void main() {
  setUpAll(() {
    CryptoUtil.init();
  });

  test("decrypts secretstream chunks out of order and verifies MACs", () {
    final key = Sodium.randombytesBuf(
      Sodium.cryptoSecretstreamXchacha20poly1305Keybytes,
    );
    final initPush = Sodium.cryptoSecretstreamXchacha20poly1305InitPush(key);
    final pushState = initPush.state;
    final header = initPush.header;

    final plainChunks = <Uint8List>[
      for (var i = 0; i < 6; i++)
        Uint8List.fromList(
          List.generate(i == 5 ? 1234 : 4096, (j) => (i * 37 + j * 13) & 0xff),
        ),
    ];
    final records = <Uint8List>[];
    for (var i = 0; i < plainChunks.length; i++) {
      final tag = i == plainChunks.length - 1
          ? Sodium.cryptoSecretstreamXchacha20poly1305TagFinal
          : Sodium.cryptoSecretstreamXchacha20poly1305TagMessage;
      records.add(
        Sodium.cryptoSecretstreamXchacha20poly1305Push(
          pushState,
          plainChunks[i],
          null,
          tag,
        ),
      );
    }

    // Build running 8-byte MAC prefix XORs purely from encrypted records.
    final macXors = <Uint8List>[Uint8List(8)];
    final acc = Uint8List(8);
    for (var i = 0; i < records.length - 1; i++) {
      final mac8 = SecretStreamChunkDecryptor.extractMacPrefix(records[i]);
      for (var j = 0; j < 8; j++) {
        acc[j] ^= mac8[j];
      }
      macXors.add(Uint8List.fromList(acc));
    }

    final decryptor = SecretStreamChunkDecryptor.init(header: header, key: key);
    addTearDown(decryptor.dispose);

    for (final idx in [3, 0, 5, 1, 4, 2]) {
      final plain = decryptor.decryptChunk(
        chunkIndex: idx,
        record: records[idx],
        macXor8: macXors[idx],
        isLastChunk: idx == records.length - 1,
      );
      expect(plain, equals(plainChunks[idx]));
    }

    // Flipping a bit in the preceding MAC XOR must fail Poly1305 verification.
    final tamperedXor = Uint8List.fromList(macXors[3]);
    tamperedXor[0] ^= 1;
    expect(
      () => decryptor.decryptChunk(
        chunkIndex: 3,
        record: records[3],
        macXor8: tamperedXor,
        isLastChunk: false,
      ),
      throwsA(isA<SodiumException>()),
    );

    // Expecting final tag on non-final chunk must fail.
    expect(
      () => decryptor.decryptChunk(
        chunkIndex: 2,
        record: records[2],
        macXor8: macXors[2],
        isLastChunk: true,
      ),
      throwsFormatException,
    );
  });

  test("supports single-chunk stream", () {
    final key = Sodium.randombytesBuf(
      Sodium.cryptoSecretstreamXchacha20poly1305Keybytes,
    );
    final initPush = Sodium.cryptoSecretstreamXchacha20poly1305InitPush(key);
    final pt = Uint8List.fromList(List.generate(512, (i) => i & 0xff));
    final rec = Sodium.cryptoSecretstreamXchacha20poly1305Push(
      initPush.state,
      pt,
      null,
      Sodium.cryptoSecretstreamXchacha20poly1305TagFinal,
    );

    final decryptor = SecretStreamChunkDecryptor.init(
      header: initPush.header,
      key: key,
    );
    addTearDown(decryptor.dispose);

    final out = decryptor.decryptChunk(
      chunkIndex: 0,
      record: rec,
      macXor8: Uint8List(8),
      isLastChunk: true,
    );
    expect(out, equals(pt));
  });
}
