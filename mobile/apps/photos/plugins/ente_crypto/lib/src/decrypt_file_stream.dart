import 'dart:ffi';
import 'dart:math';
import 'dart:typed_data';

import 'package:ente_crypto/src/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter_sodium/flutter_sodium.dart';

/// Random-access decryptor for files encrypted with libsodium
/// `crypto_secretstream_xchacha20poly1305` using [chachaEncryptFile].
///
/// Libsodium XORs the first 8 bytes of each chunk's 16-byte trailing Poly1305
/// MAC into `state.nonce[4..12]` and increments the 32-bit counter. Since the
/// MACs sit in plaintext at every `decryptionChunkSize` boundary and Ente uses
/// only `TagMessage` (and `TagFinal` on the last chunk), any chunk `k` can be
/// decrypted and Poly1305-verified directly from `header`, `key`, and the
/// running XOR of the preceding chunks' 8-byte MAC prefixes.
class SecretStreamChunkDecryptor {
  static const int _expectedStateBytes = 52;
  static const int _nonceOffset = 32;
  static const int _nonceTailOffset = 36;
  static const int macPrefixBytes = 8;
  static const int abytes = 17;

  SecretStreamChunkDecryptor._(this._baseState, this._workState)
    : _baseView = _baseState.asTypedList(_expectedStateBytes),
      _workView = _workState.asTypedList(_expectedStateBytes);

  final Pointer<Uint8> _baseState;
  final Pointer<Uint8> _workState;
  final Uint8List _baseView;
  final Uint8List _workView;
  bool _disposed = false;

  /// Initializes the HChaCha20 subkey and validates libsodium's state layout.
  factory SecretStreamChunkDecryptor.init({
    required Uint8List header,
    required Uint8List key,
  }) {
    if (Sodium.cryptoSecretstreamXchacha20poly1305Statebytes !=
        _expectedStateBytes) {
      throw UnsupportedError('Unexpected libsodium secretstream state size');
    }
    final baseState = Sodium.cryptoSecretstreamXchacha20poly1305InitPull(
      header,
      key,
    );
    try {
      final baseView = baseState.asTypedList(_expectedStateBytes);
      // Verify nonce starts at LE(1) || header[16..24].
      final counterOk =
          baseView[_nonceOffset] == 1 &&
          baseView[_nonceOffset + 1] == 0 &&
          baseView[_nonceOffset + 2] == 0 &&
          baseView[_nonceOffset + 3] == 0;
      var tailOk = header.length >= 24;
      for (var i = 0; i < macPrefixBytes && tailOk; i++) {
        if (baseView[_nonceTailOffset + i] != header[16 + i]) {
          tailOk = false;
        }
      }
      if (!counterOk || !tailOk) {
        throw UnsupportedError(
          'Unexpected libsodium secretstream state layout',
        );
      }
      final workState = calloc<Uint8>(_expectedStateBytes);
      return SecretStreamChunkDecryptor._(baseState, workState);
    } catch (_) {
      baseState
          .asTypedList(_expectedStateBytes)
          .fillRange(0, _expectedStateBytes, 0);
      calloc.free(baseState);
      rethrow;
    }
  }

  /// Extracts the 8 bytes that libsodium XORs into the next chunk's nonce.
  static Uint8List extractMacPrefix(Uint8List record) {
    if (record.length < Sodium.cryptoSecretstreamXchacha20poly1305Abytes) {
      throw const FormatException('Truncated encrypted record');
    }
    final macStart = record.length - (abytes - 1);
    return Uint8List.sublistView(record, macStart, macStart + macPrefixBytes);
  }

  /// Decrypts and authenticates a single record at [chunkIndex].
  Uint8List decryptChunk({
    required int chunkIndex,
    required Uint8List record,
    required Uint8List macXor8,
    required bool isLastChunk,
  }) {
    if (_disposed) {
      throw StateError('SecretStreamChunkDecryptor has been disposed');
    }
    if (chunkIndex < 0 || chunkIndex >= 0xffffffff) {
      throw RangeError.value(chunkIndex, 'chunkIndex');
    }
    if (macXor8.length != macPrefixBytes) {
      throw ArgumentError.value(macXor8.length, 'macXor8', 'Expected 8 bytes');
    }
    if (record.length < Sodium.cryptoSecretstreamXchacha20poly1305Abytes) {
      throw const FormatException('Truncated encrypted record');
    }

    _workView.setAll(0, _baseView);
    final counter = chunkIndex + 1;
    _workView[_nonceOffset] = counter & 0xff;
    _workView[_nonceOffset + 1] = (counter >> 8) & 0xff;
    _workView[_nonceOffset + 2] = (counter >> 16) & 0xff;
    _workView[_nonceOffset + 3] = (counter >> 24) & 0xff;
    for (var i = 0; i < macPrefixBytes; i++) {
      _workView[_nonceTailOffset + i] =
          _baseView[_nonceTailOffset + i] ^ macXor8[i];
    }

    final result = Sodium.cryptoSecretstreamXchacha20poly1305Pull(
      _workState,
      record,
      null,
    );
    final expectedTag = isLastChunk
        ? Sodium.cryptoSecretstreamXchacha20poly1305TagFinal
        : Sodium.cryptoSecretstreamXchacha20poly1305TagMessage;
    if (result.tag != expectedTag) {
      throw FormatException(
        'Unexpected secretstream tag ${result.tag} at chunk $chunkIndex',
      );
    }
    return result.m;
  }

  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _baseView.fillRange(0, _expectedStateBytes, 0);
    _workView.fillRange(0, _expectedStateBytes, 0);
    calloc.free(_baseState);
    calloc.free(_workState);
  }
}

Stream<Uint8List> decryptFileStream(
  Stream<List<int>> input, {
  required Uint8List header,
  required Uint8List key,
}) async* {
  final state = Sodium.cryptoSecretstreamXchacha20poly1305InitPull(header, key);
  final buffer = Uint8List(decryptionChunkSize);
  var buffered = 0;
  var finalRecord = false;

  Uint8List pull() {
    if (finalRecord) {
      throw const FormatException('Data after final encrypted record');
    }
    if (buffered < Sodium.cryptoSecretstreamXchacha20poly1305Abytes) {
      throw const FormatException('Truncated encrypted record');
    }
    final result = Sodium.cryptoSecretstreamXchacha20poly1305Pull(
      state,
      Uint8List.sublistView(buffer, 0, buffered),
      null,
    );
    finalRecord =
        result.tag == Sodium.cryptoSecretstreamXchacha20poly1305TagFinal;
    buffered = 0;
    return result.m;
  }

  try {
    await for (final bytes in input) {
      var offset = 0;
      while (offset < bytes.length) {
        final count = min(buffer.length - buffered, bytes.length - offset);
        buffer.setRange(buffered, buffered + count, bytes, offset);
        buffered += count;
        offset += count;
        if (buffered == buffer.length) {
          yield pull();
        }
      }
    }
    if (buffered > 0) {
      yield pull();
    }
    if (!finalRecord) {
      throw const FormatException('Missing final encrypted record');
    }
  } finally {
    state
        .asTypedList(Sodium.cryptoSecretstreamXchacha20poly1305Statebytes)
        .fillRange(0, Sodium.cryptoSecretstreamXchacha20poly1305Statebytes, 0);
    calloc.free(state);
  }
}
