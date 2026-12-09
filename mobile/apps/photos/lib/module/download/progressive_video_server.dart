import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ente_crypto/ente_crypto.dart';
import 'package:ente_pure_utils/ente_pure_utils.dart'
    show isFileSystemPathMissing;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;

const int _boxTypeFtyp = 0x66747970; // 'ftyp'
const int _boxTypeMoov = 0x6d6f6f76; // 'moov'
const int _boxTypeMdat = 0x6d646174; // 'mdat'
const int _boxTypeFree = 0x66726565; // 'free'
const int _boxTypeWide = 0x77696465; // 'wide'
const int _boxTypeSkip = 0x736b6970; // 'skip'
const int _boxTypeUuid = 0x75756964; // 'uuid'
const int _boxTypeMvhd = 0x6d766864; // 'mvhd'
const int _boxTypeTrak = 0x7472616b; // 'trak'
const int _boxTypeTkhd = 0x746b6864; // 'tkhd'
const int _boxTypeMdia = 0x6d646961; // 'mdia'
const int _boxTypeHdlr = 0x68646c72; // 'hdlr'
const int _handlerTypeVide = 0x76696465; // 'vide'
const int _boxTypeUdta = 0x75647461; // 'udta'
const int _boxTypeMeta = 0x6d657461; // 'meta'
const int _boxTypeMvex = 0x6d766578; // 'mvex'
const int _boxTypeIods = 0x696f6473; // 'iods'
const int _boxTypePssh = 0x70737368; // 'pssh'

typedef Mp4Metadata = ({double? aspectRatio, int? durationMs});

enum Mp4HeaderKind { frontMoov, mdatFirst, needMoreData, invalid }

class Mp4HeaderScan {
  const Mp4HeaderScan(this.kind, {this.mdatEnd});
  final Mp4HeaderKind kind;
  final int? mdatEnd;
}

enum TailMoovStatus { found, needEarlierChunk, notFound }

typedef ProgressiveVideoParams = ({
  SendPort events,
  String encryptedPath,
  String resumablePath,
  int resumableChunkSize,
  String output,
  int size,
  Uint8List header,
  Uint8List key,
  String remoteUrl,
  Map<String, String> remoteHeaders,
  bool allowTailMoov,
});

bool _isValidLeadingBoxType(int type) =>
    type == _boxTypeFtyp ||
    type == _boxTypeMoov ||
    type == _boxTypeMdat ||
    type == _boxTypeFree ||
    type == _boxTypeWide ||
    type == _boxTypeSkip ||
    type == _boxTypeMeta ||
    type == _boxTypeUuid;

/// Inspects top-level ISO BMFF boxes from the start of a decrypted MP4/MOV.
@visibleForTesting
Mp4HeaderScan inspectMp4Header(Uint8List bytes, int totalPlainLength) {
  final data = ByteData.sublistView(bytes);
  var offset = 0;
  while (offset + 8 <= bytes.length) {
    var size = data.getUint32(offset);
    final type = data.getUint32(offset + 4);
    var headerSize = 8;
    if (size == 1) {
      if (offset + 16 > bytes.length) {
        return const Mp4HeaderScan(Mp4HeaderKind.needMoreData);
      }
      size = data.getUint64(offset + 8);
      headerSize = 16;
    }
    if (offset == 0 && !_isValidLeadingBoxType(type)) {
      return const Mp4HeaderScan(Mp4HeaderKind.invalid);
    }
    final int boxEnd;
    if (size == 0) {
      boxEnd = totalPlainLength;
    } else {
      if (size < headerSize || size > totalPlainLength - offset) {
        return const Mp4HeaderScan(Mp4HeaderKind.invalid);
      }
      boxEnd = offset + size;
    }
    if (type == _boxTypeMoov) {
      if (boxEnd <= bytes.length) {
        return const Mp4HeaderScan(Mp4HeaderKind.frontMoov);
      }
      return const Mp4HeaderScan(Mp4HeaderKind.needMoreData);
    }
    if (type == _boxTypeMdat) {
      return Mp4HeaderScan(Mp4HeaderKind.mdatFirst, mdatEnd: boxEnd);
    }
    if (boxEnd > bytes.length) {
      if (boxEnd >= totalPlainLength) {
        return const Mp4HeaderScan(Mp4HeaderKind.invalid);
      }
      return const Mp4HeaderScan(Mp4HeaderKind.needMoreData);
    }
    offset = boxEnd;
  }
  return const Mp4HeaderScan(Mp4HeaderKind.needMoreData);
}

bool _isValidMoovChildType(int type) =>
    type == _boxTypeMvhd ||
    type == _boxTypeTrak ||
    type == _boxTypeUdta ||
    type == _boxTypeMeta ||
    type == _boxTypeMvex ||
    type == _boxTypeIods ||
    type == _boxTypePssh;

bool _looksLikeMoovAt(Uint8List bytes, int offset, int maxRemaining) {
  if (offset + 16 > bytes.length) return false;
  final data = ByteData.sublistView(bytes);
  if (data.getUint32(offset + 4) != _boxTypeMoov) return false;
  var size = data.getUint32(offset);
  var headerSize = 8;
  if (size == 1) {
    if (offset + 24 > bytes.length) return false;
    size = data.getUint64(offset + 8);
    headerSize = 16;
  } else if (size == 0) {
    size = maxRemaining;
  }
  if (size < headerSize + 8 || size > maxRemaining) return false;
  final childOffset = offset + headerSize;
  if (childOffset + 8 > bytes.length) return false;
  final childSize = data.getUint32(childOffset);
  final childType = data.getUint32(childOffset + 4);
  if (!_isValidMoovChildType(childType)) return false;
  if (childSize != 0 && (childSize < 8 || headerSize + childSize > size)) {
    return false;
  }
  return true;
}

({TailMoovStatus status, int? moovStart, int? moovEnd}) _locateTailMoov(
  Uint8List tailBytes, {
  required int tailStartPlainOffset,
  required int totalPlainLength,
  int? mdatEnd,
}) {
  final data = ByteData.sublistView(tailBytes);

  if (mdatEnd != null &&
      mdatEnd >= tailStartPlainOffset &&
      mdatEnd < totalPlainLength) {
    var rel = mdatEnd - tailStartPlainOffset;
    var needEarlier = false;
    while (rel + 8 <= tailBytes.length) {
      var size = data.getUint32(rel);
      final type = data.getUint32(rel + 4);
      var headerSize = 8;
      if (size == 1) {
        if (rel + 16 > tailBytes.length) {
          needEarlier = true;
          break;
        }
        size = data.getUint64(rel + 8);
        headerSize = 16;
      }
      final boxEnd = size == 0
          ? totalPlainLength - tailStartPlainOffset
          : rel + size;
      if (size != 0 &&
          (size < headerSize ||
              tailStartPlainOffset + boxEnd > totalPlainLength)) {
        break;
      }
      if (type == _boxTypeMoov) {
        return boxEnd <= tailBytes.length
            ? (status: TailMoovStatus.found, moovStart: rel, moovEnd: boxEnd)
            : (
                status: TailMoovStatus.needEarlierChunk,
                moovStart: null,
                moovEnd: null,
              );
      }
      if (boxEnd > tailBytes.length) {
        needEarlier = true;
        break;
      }
      rel = boxEnd;
    }
    if (needEarlier) {
      return (
        status: TailMoovStatus.needEarlierChunk,
        moovStart: null,
        moovEnd: null,
      );
    }
  }

  for (var i = 0; i <= tailBytes.length - 16; i++) {
    if (tailBytes[i + 4] == 0x6d &&
        tailBytes[i + 5] == 0x6f &&
        tailBytes[i + 6] == 0x6f &&
        tailBytes[i + 7] == 0x76) {
      final remaining = totalPlainLength - (tailStartPlainOffset + i);
      if (_looksLikeMoovAt(tailBytes, i, remaining)) {
        var size = data.getUint32(i);
        if (size == 1 && i + 16 <= tailBytes.length) {
          size = data.getUint64(i + 8);
        } else if (size == 0) {
          size = remaining;
        }
        if (i + size <= tailBytes.length) {
          return (
            status: TailMoovStatus.found,
            moovStart: i,
            moovEnd: i + size,
          );
        }
        return (
          status: TailMoovStatus.needEarlierChunk,
          moovStart: null,
          moovEnd: null,
        );
      }
    }
  }
  return (
    status: mdatEnd != null && mdatEnd < tailStartPlainOffset
        ? TailMoovStatus.needEarlierChunk
        : TailMoovStatus.notFound,
    moovStart: null,
    moovEnd: null,
  );
}

/// Checks whether a complete `moov` atom is present in [tailBytes], whose
/// byte 0 maps to [tailStartPlainOffset] in the plaintext MP4.
@visibleForTesting
TailMoovStatus hasTailMoovBox(
  Uint8List tailBytes, {
  required int tailStartPlainOffset,
  required int totalPlainLength,
  int? mdatEnd,
}) => _locateTailMoov(
  tailBytes,
  tailStartPlainOffset: tailStartPlainOffset,
  totalPlainLength: totalPlainLength,
  mdatEnd: mdatEnd,
).status;

Iterable<({int type, int payloadStart, int end})> _iterBoxes(
  ByteData data,
  int start,
  int end,
) sync* {
  var pos = start;
  while (pos + 8 <= end) {
    var size = data.getUint32(pos);
    final type = data.getUint32(pos + 4);
    var headerSize = 8;
    if (size == 1) {
      if (pos + 16 > end) break;
      size = data.getUint64(pos + 8);
      headerSize = 16;
    } else if (size == 0) {
      size = end - pos;
    }
    if (size < headerSize || size > end - pos) break;
    yield (type: type, payloadStart: pos + headerSize, end: pos + size);
    pos += size;
  }
}

/// Extracts display-adjusted aspect ratio (applying `tkhd` rotation matrix) and
/// duration from an MP4/MOV byte slice containing a complete `moov` box.
@visibleForTesting
Mp4Metadata extractMp4Metadata(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  for (final top in _iterBoxes(data, 0, bytes.length)) {
    if (top.type != _boxTypeMoov) continue;

    int? durationMs;
    double? videoAspect;
    double? fallbackAspect;

    for (final child in _iterBoxes(data, top.payloadStart, top.end)) {
      if (child.type == _boxTypeMvhd) {
        final p = child.payloadStart;
        if (p + 1 <= child.end) {
          final ver = data.getUint8(p);
          if (ver == 0 && p + 20 <= child.end) {
            final ts = data.getUint32(p + 12);
            final dur = data.getUint32(p + 16);
            if (ts > 0 && dur > 0) durationMs = (dur * 1000) ~/ ts;
          } else if (ver == 1 && p + 32 <= child.end) {
            final ts = data.getUint32(p + 20);
            final dur = data.getUint64(p + 24);
            if (ts > 0 && dur > 0) durationMs = (dur * 1000) ~/ ts;
          }
        }
      } else if (child.type == _boxTypeTrak) {
        var isVideo = false;
        double? trakAspect;
        for (final trakChild in _iterBoxes(
          data,
          child.payloadStart,
          child.end,
        )) {
          if (trakChild.type == _boxTypeTkhd) {
            final p = trakChild.payloadStart;
            if (p + 1 <= trakChild.end) {
              final ver = data.getUint8(p);
              if (ver == 0 || ver == 1) {
                final m = p + (ver == 0 ? 40 : 52);
                if (m + 44 <= trakChild.end) {
                  final a = data.getInt32(m) / 65536.0;
                  final b = data.getInt32(m + 4) / 65536.0;
                  final c = data.getInt32(m + 12) / 65536.0;
                  final d = data.getInt32(m + 16) / 65536.0;
                  final w = data.getUint32(m + 36) / 65536.0;
                  final h = data.getUint32(m + 40) / 65536.0;
                  if (w > 0 && h > 0) {
                    final dispW = a.abs() * w + c.abs() * h;
                    final dispH = b.abs() * w + d.abs() * h;
                    if (dispW > 0 && dispH > 0) {
                      trakAspect = dispW / dispH;
                    }
                  }
                }
              }
            }
          } else if (trakChild.type == _boxTypeMdia) {
            for (final mdiaChild in _iterBoxes(
              data,
              trakChild.payloadStart,
              trakChild.end,
            )) {
              if (mdiaChild.type == _boxTypeHdlr &&
                  mdiaChild.payloadStart + 12 <= mdiaChild.end &&
                  data.getUint32(mdiaChild.payloadStart + 8) ==
                      _handlerTypeVide) {
                isVideo = true;
              }
            }
          }
        }
        if (trakAspect != null) {
          if (isVideo) {
            videoAspect ??= trakAspect;
          } else {
            fallbackAspect ??= trakAspect;
          }
        }
      }
    }
    return (aspectRatio: videoAspect ?? fallbackAspect, durationMs: durationMs);
  }
  return (aspectRatio: null, durationMs: null);
}

Future<void> runProgressiveVideoServer(ProgressiveVideoParams download) =>
    _VideoServer(download).run();

class _RangeUnsupported implements Exception {
  const _RangeUnsupported();
}

class _AuthExpired implements Exception {
  const _AuthExpired();
}

class _VideoServer {
  static const int _maxMacConcurrency = 24;
  static const int _maxFrontProbeChunks = 8;
  static const int _maxTailMoovChunks = 16;
  static const int _maxDownloadWorkers = 2;

  _VideoServer(this.download)
    : _recSize = decryptionChunkSize,
      _plainChunkSize = encryptionChunkSize,
      _totalChunks =
          (download.size + decryptionChunkSize - 1) ~/ decryptionChunkSize {
    _remoteUrl = download.remoteUrl;
    _remoteHeaders = download.remoteHeaders;
  }

  final ProgressiveVideoParams download;
  final int _recSize;
  final int _plainChunkSize;
  final int _totalChunks;
  final _commands = ReceivePort();
  final _stopped = Completer<void>();
  Completer<void> _changed = Completer<void>();
  Completer<void> _pumpSignal = Completer<void>();
  Completer<bool>? _urlRefreshWaiter;
  HttpServer? _server;
  HttpClient? _http;
  SecretStreamChunkDecryptor? _decryptor;
  RandomAccessFile? _output;

  late String _remoteUrl;
  late Map<String, String> _remoteHeaders;
  bool _closed = false;

  late final List<bool> _chunkDone = List<bool>.filled(_totalChunks, false);
  late final List<Uint8List?> _macPrefix8 = List<Uint8List?>.filled(
    _totalChunks,
    null,
  );
  late final List<Uint8List?> _macXor8 = List<Uint8List?>.filled(
    _totalChunks,
    null,
  );
  final Set<int> _inFlightChunks = <int>{};
  final ListQueue<int> _urgentQueue = ListQueue<int>();
  int _completedChunks = 0;
  int _downloadedEncryptedBytes = 0;
  int _seqCursor = 0;
  int _lookaheadTarget = 0;
  Future<void>? _macTableFuture;
  bool _hasFullMacTable = false;

  int get _length =>
      download.size - _totalChunks * SecretStreamChunkDecryptor.abytes;

  int _encryptedChunkLength(int index) {
    final start = index * _recSize;
    return min(_recSize, download.size - start);
  }

  void _wakeReaders() {
    if (!_changed.isCompleted) {
      _changed.complete();
    }
    _changed = Completer<void>();
  }

  void _wakePump() {
    if (!_pumpSignal.isCompleted) {
      _pumpSignal.complete();
    }
  }

  Future<void> run() async {
    download.events.send(_commands.sendPort);
    _commands.listen((command) {
      switch (command) {
        case (url: final String u, headers: final Map<String, String> h):
          _remoteUrl = u;
          _remoteHeaders = h;
          _urlRefreshWaiter?.complete(true);
          _urlRefreshWaiter = null;
        case (refreshFailed: true):
          _urlRefreshWaiter?.complete(false);
          _urlRefreshWaiter = null;
        default:
          _closed = true;
          _urlRefreshWaiter?.complete(false);
          _urlRefreshWaiter = null;
          _wakeReaders();
          _wakePump();
          if (!_stopped.isCompleted) {
            _stopped.complete();
          }
      }
    });

    try {
      if (_totalChunks <= 0 || _length <= 0) {
        download.events.send((unsupported: true));
        return;
      }
      CryptoUtil.init();
      _decryptor = SecretStreamChunkDecryptor.init(
        header: download.header,
        key: download.key,
      );
      _macXor8[0] = Uint8List(SecretStreamChunkDecryptor.macPrefixBytes);
      _output = File(download.output).openSync(mode: FileMode.write);
      _http = HttpClient()
        ..maxConnectionsPerHost = _maxMacConcurrency
        ..idleTimeout = const Duration(seconds: 15);
      _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final random = Random.secure();
      final path =
          '/${List.generate(24, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}${p.extension(download.output)}';
      _server!.listen((request) => unawaited(_serve(request, path)));

      // 1. Fetch & decrypt Chunk 0 first; inspect leading ISO BMFF atoms.
      final frontBuffer = BytesBuilder(copy: false);
      await _downloadAndDecryptChunk(0, onPlaintext: frontBuffer.add);
      if (_closed) return;

      var probe = inspectMp4Header(frontBuffer.toBytes(), _length);
      var frontIndex = 1;
      while (probe.kind == Mp4HeaderKind.needMoreData &&
          frontIndex < _totalChunks &&
          frontIndex < _maxFrontProbeChunks &&
          !_closed) {
        await _downloadAndDecryptChunk(
          frontIndex,
          onPlaintext: frontBuffer.add,
        );
        if (_closed) return;
        probe = inspectMp4Header(frontBuffer.toBytes(), _length);
        frontIndex++;
      }

      if (_closed) return;

      final Mp4Metadata metadata;
      switch (probe.kind) {
        case Mp4HeaderKind.frontMoov:
          metadata = extractMp4Metadata(frontBuffer.toBytes());
          _seqCursor = frontIndex;
        case Mp4HeaderKind.mdatFirst:
          if (!download.allowTailMoov) {
            download.events.send((unsupported: true));
            return;
          }
          final tailMeta = await _prepareTailMoov(probe.mdatEnd);
          if (_closed) return;
          if (tailMeta == null) {
            download.events.send((unsupported: true));
            return;
          }
          metadata = tailMeta;
          _seqCursor = frontIndex;
        case Mp4HeaderKind.needMoreData:
        case Mp4HeaderKind.invalid:
          download.events.send((unsupported: true));
          return;
      }

      download.events.send((
        source: 'http://127.0.0.1:${_server!.port}$path',
        aspectRatio: metadata.aspectRatio,
        durationMs: metadata.durationMs,
      ));

      // 2. Stream remaining chunks (prioritizing player seeks / lookahead).
      await _runDownloadPump();
      if (_closed) return;
      if (_completedChunks != _totalChunks) {
        throw const FormatException('Incomplete video');
      }
      _output?.closeSync();
      _output = null;
      download.events.send((complete: true));
      await _stopped.future;
    } on _RangeUnsupported {
      if (!_closed) {
        download.events.send((unsupported: true));
      }
    } catch (error) {
      if (!_closed) {
        download.events.send((error: error.runtimeType.toString()));
      }
    } finally {
      _closed = true;
      _wakeReaders();
      _wakePump();
      await _server?.close(force: true);
      _http?.close(force: true);
      _output?.closeSync();
      _decryptor?.dispose();
      _commands.close();
    }
  }

  Future<Mp4Metadata?> _prepareTailMoov(int? mdatEnd) async {
    await _ensureMacTable();
    if (_closed) return null;

    int tailStartChunk;
    if (mdatEnd != null && mdatEnd > 0 && mdatEnd < _length) {
      tailStartChunk = (mdatEnd ~/ _plainChunkSize).clamp(0, _totalChunks - 1);
      if (_totalChunks - tailStartChunk > _maxTailMoovChunks) {
        tailStartChunk = max(0, _totalChunks - 2);
      }
    } else {
      tailStartChunk = max(0, _totalChunks - 2);
    }

    final chunksToRead = <int>[
      for (var k = tailStartChunk; k < _totalChunks; k++) k,
    ];
    final decryptedTail = <int, Uint8List>{};

    await _forEachBounded(chunksToRead, 4, (idx) async {
      await _downloadAndDecryptChunk(
        idx,
        onPlaintext: (pt) => decryptedTail[idx] = pt,
      );
    });
    if (_closed) return null;

    for (var stepBack = 0; stepBack < 4; stepBack++) {
      final assembled = BytesBuilder(copy: false);
      for (var k = tailStartChunk; k < _totalChunks; k++) {
        assembled.add(decryptedTail[k]!);
      }
      final tailBytes = assembled.toBytes();
      final located = _locateTailMoov(
        tailBytes,
        tailStartPlainOffset: tailStartChunk * _plainChunkSize,
        totalPlainLength: _length,
        mdatEnd: mdatEnd,
      );
      if (located.status == TailMoovStatus.found) {
        final moovSlice = Uint8List.sublistView(
          tailBytes,
          located.moovStart!,
          located.moovEnd!,
        );
        return extractMp4Metadata(moovSlice);
      }
      if (located.status == TailMoovStatus.notFound || tailStartChunk <= 0) {
        return null;
      }
      tailStartChunk--;
      await _downloadAndDecryptChunk(
        tailStartChunk,
        onPlaintext: (pt) => decryptedTail[tailStartChunk] = pt,
      );
      if (_closed) return null;
    }
    return null;
  }

  Future<void> _ensureMacTable() {
    if (_hasFullMacTable) {
      return Future<void>.value();
    }
    return _macTableFuture ??= _buildMacTable();
  }

  Future<void> _buildMacTable() async {
    if (_totalChunks <= 1) {
      _hasFullMacTable = true;
      return;
    }
    final indices = <int>[
      for (var i = 0; i < _totalChunks - 1; i++)
        if (_macPrefix8[i] == null) i,
    ];

    await _forEachBounded(indices, _maxMacConcurrency, (i) async {
      if (_closed) return;
      final macOffset = i * _recSize + _encryptedChunkLength(i) - 16;
      final local = await _readLocalEncryptedRange(macOffset, 8);
      if (local != null && local.length == 8) {
        _macPrefix8[i] = local;
        return;
      }
      _macPrefix8[i] = await _fetchHttpRange(macOffset, macOffset + 7);
    });

    if (_closed) return;
    final acc = Uint8List(SecretStreamChunkDecryptor.macPrefixBytes);
    _macXor8[0] = Uint8List(SecretStreamChunkDecryptor.macPrefixBytes);
    for (var i = 0; i < _totalChunks - 1; i++) {
      final mac = _macPrefix8[i]!;
      for (var j = 0; j < 8; j++) {
        acc[j] ^= mac[j];
      }
      _macXor8[i + 1] = Uint8List.fromList(acc);
    }
    _hasFullMacTable = true;
  }

  Uint8List _readDoneChunk(int chunkIndex) {
    final start = chunkIndex * _plainChunkSize;
    final len = min(_plainChunkSize, _length - start);
    _output!.setPositionSync(start);
    return _output!.readSync(len);
  }

  Future<void> _downloadAndDecryptChunk(
    int chunkIndex, {
    void Function(Uint8List)? onPlaintext,
  }) async {
    if (_closed) {
      return;
    }
    if (_chunkDone[chunkIndex]) {
      onPlaintext?.call(_readDoneChunk(chunkIndex));
      return;
    }
    if (chunkIndex > 0 && _macXor8[chunkIndex] == null) {
      await _ensureMacTable();
      if (_closed) return;
    }
    final encStart = chunkIndex * _recSize;
    final encLen = _encryptedChunkLength(chunkIndex);
    final record =
        await _readLocalEncryptedRange(encStart, encLen) ??
        await _fetchHttpRange(encStart, encStart + encLen - 1);
    if (_closed) return;
    if (record.length != encLen) {
      throw FormatException('Truncated chunk $chunkIndex: ${record.length}');
    }
    if (chunkIndex < _totalChunks - 1) {
      final mac8 = SecretStreamChunkDecryptor.extractMacPrefix(record);
      _macPrefix8[chunkIndex] ??= Uint8List.fromList(mac8);
    }

    final xor8 = _macXor8[chunkIndex]!;
    final plain = _decryptor!.decryptChunk(
      chunkIndex: chunkIndex,
      record: record,
      macXor8: xor8,
      isLastChunk: chunkIndex == _totalChunks - 1,
    );

    if (chunkIndex + 1 < _totalChunks && _macXor8[chunkIndex + 1] == null) {
      final nextXor = Uint8List.fromList(xor8);
      final mac = _macPrefix8[chunkIndex]!;
      for (var j = 0; j < 8; j++) {
        nextXor[j] ^= mac[j];
      }
      _macXor8[chunkIndex + 1] = nextXor;
    }

    if (!_chunkDone[chunkIndex]) {
      _output!.setPositionSync(chunkIndex * _plainChunkSize);
      _output!.writeFromSync(plain);
      _chunkDone[chunkIndex] = true;
      _completedChunks++;
      _downloadedEncryptedBytes += encLen;
      download.events.send((
        progress: _downloadedEncryptedBytes,
        chunkIndex: chunkIndex,
        totalChunks: _totalChunks,
      ));
      _wakeReaders();
    }
    onPlaintext?.call(plain);
  }

  int? _nextPendingChunk() {
    while (_urgentQueue.isNotEmpty) {
      final c = _urgentQueue.removeFirst();
      if (c >= 0 &&
          c < _totalChunks &&
          !_chunkDone[c] &&
          !_inFlightChunks.contains(c)) {
        return c;
      }
    }
    final lookMax = min(_totalChunks, _lookaheadTarget + 2);
    for (var c = _lookaheadTarget; c < lookMax; c++) {
      if (!_chunkDone[c] && !_inFlightChunks.contains(c)) {
        return c;
      }
    }
    while (_seqCursor < _totalChunks) {
      final c = _seqCursor++;
      if (!_chunkDone[c] && !_inFlightChunks.contains(c)) {
        return c;
      }
    }
    for (var c = 0; c < _totalChunks; c++) {
      if (!_chunkDone[c] && !_inFlightChunks.contains(c)) {
        return c;
      }
    }
    return null;
  }

  Future<void> _runDownloadPump() async {
    Future<void> worker() async {
      while (!_closed && _completedChunks < _totalChunks) {
        final next = _nextPendingChunk();
        if (next == null) {
          if (_inFlightChunks.isEmpty && _completedChunks == _totalChunks) {
            return;
          }
          if (_pumpSignal.isCompleted) {
            _pumpSignal = Completer<void>();
          }
          await _pumpSignal.future;
          continue;
        }
        _inFlightChunks.add(next);
        try {
          await _downloadAndDecryptChunk(next);
        } finally {
          _inFlightChunks.remove(next);
          _wakePump();
        }
      }
    }

    await Future.wait([for (var i = 0; i < _maxDownloadWorkers; i++) worker()]);
  }

  void _requestUrgentChunk(int chunkIdx) {
    if (chunkIdx < 0 || chunkIdx >= _totalChunks || _chunkDone[chunkIdx]) {
      return;
    }
    if (!_inFlightChunks.contains(chunkIdx)) {
      _urgentQueue.addLast(chunkIdx);
    }
    _lookaheadTarget = max(_lookaheadTarget, chunkIdx + 1);
    _wakePump();
  }

  Future<Uint8List?> _readLocalEncryptedRange(int offset, int count) async {
    final partOffset = offset % download.resumableChunkSize;
    final availableInPart = min(
      count,
      download.resumableChunkSize - partOffset,
    );
    if (availableInPart == count) {
      final part = offset ~/ download.resumableChunkSize + 1;
      final partPath = '${download.resumablePath}.${part}_part';
      final partBytes = await _readAvailableExact(partPath, partOffset, count);
      if (partBytes != null) return partBytes;
    }
    return await _readAvailableExact(download.resumablePath, offset, count) ??
        await _readAvailableExact(download.encryptedPath, offset, count);
  }

  Future<Uint8List?> _readAvailableExact(
    String path,
    int offset,
    int count,
  ) async {
    try {
      final input = await File(path).open();
      try {
        final len = await input.length();
        if (offset + count > len) return null;
        await input.setPosition(offset);
        final bytes = await input.read(count);
        return bytes.length == count ? bytes : null;
      } finally {
        await input.close();
      }
    } on FileSystemException catch (error) {
      if (!isFileSystemPathMissing(error)) {
        rethrow;
      }
      return null;
    }
  }

  Future<Uint8List> _fetchHttpRange(
    int startInclusive,
    int endInclusive,
  ) async {
    final expectedLen = endInclusive - startInclusive + 1;
    var refreshed = false;
    var attempt = 0;
    while (true) {
      if (_closed) {
        throw StateError('Closed');
      }
      try {
        final req = await _http!.getUrl(Uri.parse(_remoteUrl));
        _remoteHeaders.forEach((k, v) => req.headers.set(k, v));
        req.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=$startInclusive-$endInclusive',
        );
        final res = await req.close().timeout(const Duration(seconds: 30));
        if (res.statusCode == HttpStatus.unauthorized ||
            res.statusCode == HttpStatus.forbidden) {
          await res.drain<void>();
          if (!refreshed) {
            refreshed = true;
            await _refreshRemoteUrl();
            continue;
          }
          throw const _AuthExpired();
        }
        final isFullSingleChunk =
            res.statusCode == HttpStatus.ok &&
            startInclusive == 0 &&
            endInclusive == download.size - 1;
        if (res.statusCode == HttpStatus.ok && !isFullSingleChunk) {
          try {
            final socket = await res.detachSocket();
            socket.destroy();
          } catch (_) {}
          throw const _RangeUnsupported();
        }
        if (res.statusCode != HttpStatus.partialContent && !isFullSingleChunk) {
          await res.drain<void>();
          throw HttpException('Unexpected status ${res.statusCode}');
        }
        final builder = BytesBuilder(copy: false);
        await for (final chunk in res) {
          if (_closed) {
            throw StateError('Closed');
          }
          builder.add(chunk);
        }
        final bytes = builder.takeBytes();
        if (bytes.length != expectedLen) {
          throw HttpException(
            'Short range read: expected $expectedLen, got ${bytes.length}',
          );
        }
        return bytes;
      } on _RangeUnsupported {
        rethrow;
      } on _AuthExpired {
        rethrow;
      } catch (_) {
        attempt++;
        if (attempt >= 3 || _closed) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
      }
    }
  }

  Future<void> _refreshRemoteUrl() async {
    if (_urlRefreshWaiter != null) {
      final ok = await _urlRefreshWaiter!.future;
      if (!ok) throw const _AuthExpired();
      return;
    }
    final waiter = Completer<bool>();
    _urlRefreshWaiter = waiter;
    download.events.send((refreshUrl: true));
    final ok = await waiter.future;
    if (!ok) throw const _AuthExpired();
  }

  Future<void> _forEachBounded<T>(
    List<T> items,
    int concurrency,
    Future<void> Function(T item) action,
  ) async {
    if (items.isEmpty) return;
    var next = 0;
    Future<void> runWorker() async {
      while (!_closed) {
        final idx = next++;
        if (idx >= items.length) return;
        await action(items[idx]);
      }
    }

    final n = min(concurrency, items.length);
    await Future.wait([for (var i = 0; i < n; i++) runWorker()]);
  }

  Future<void> _serve(HttpRequest request, String path) async {
    final response = request.response;
    try {
      if (request.uri.path != path || request.headers.host != '127.0.0.1') {
        response.statusCode = HttpStatus.forbidden;
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        return;
      }
      final header = request.method == 'GET'
          ? request.headers.value('Range')
          : null;
      final range = header == null
          ? null
          : RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header);
      var start = 0;
      var end = _length;
      if (range != null) {
        final left = int.tryParse(range[1]!);
        final right = int.tryParse(range[2]!);
        if (left == null) {
          start = max(0, end - (right ?? 0));
        } else {
          start = left;
          if (right != null) {
            end = min(end, right + 1);
          }
        }
        if (start >= end) {
          response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
          response.headers.set('Content-Range', 'bytes */$_length');
          return;
        }
        response.statusCode = HttpStatus.partialContent;
        response.headers.set(
          'Content-Range',
          'bytes $start-${end - 1}/$_length',
        );
      }
      response.headers
        ..set('Accept-Ranges', 'bytes')
        ..set(
          'Content-Type',
          download.output.endsWith('.mov') ? 'video/quicktime' : 'video/mp4',
        )
        ..set('Cache-Control', 'no-store')
        ..set('X-Content-Type-Options', 'nosniff');
      response.contentLength = end - start;
      if (request.method == 'HEAD') {
        return;
      }
      var pos = start;
      while (pos < end && !_closed) {
        final chunkIdx = pos ~/ _plainChunkSize;
        if (!_chunkDone[chunkIdx]) {
          _requestUrgentChunk(chunkIdx);
          await _changed.future;
          continue;
        }
        var runEnd = min(_length, (chunkIdx + 1) * _plainChunkSize);
        var nextIdx = chunkIdx + 1;
        while (runEnd < end && nextIdx < _totalChunks && _chunkDone[nextIdx]) {
          runEnd = min(_length, (nextIdx + 1) * _plainChunkSize);
          nextIdx++;
        }
        final serveEnd = min(end, runEnd);
        _lookaheadTarget = max(_lookaheadTarget, nextIdx);
        _wakePump();
        await response.addStream(File(download.output).openRead(pos, serveEnd));
        pos = serveEnd;
      }
    } catch (_) {
    } finally {
      try {
        await response.close();
      } catch (_) {}
    }
  }
}
