import "dart:async";
import "dart:io";
import "dart:isolate";
import "dart:typed_data";

import "package:ente_crypto/ente_crypto.dart";
import "package:flutter_sodium/flutter_sodium.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/module/download/progressive_video_server.dart";
import "package:photos/module/download/progressive_video_stream.dart";

Uint8List _box(String type, List<int> payload) {
  final size = 8 + payload.length;
  final out = Uint8List(size);
  final bd = ByteData.sublistView(out);
  bd.setUint32(0, size);
  for (var i = 0; i < 4; i++) {
    out[4 + i] = type.codeUnitAt(i);
  }
  out.setRange(8, size, payload);
  return out;
}

Uint8List _concat(List<Uint8List> parts) {
  final total = parts.fold<int>(0, (a, b) => a + b.length);
  final out = Uint8List(total);
  var off = 0;
  for (final p in parts) {
    out.setRange(off, off + p.length, p);
    off += p.length;
  }
  return out;
}

({Uint8List ciphertext, Uint8List header, Uint8List key}) _encryptSecretStream(
  Uint8List plaintext,
) {
  final key = Sodium.randombytesBuf(
    Sodium.cryptoSecretstreamXchacha20poly1305Keybytes,
  );
  final initPush = Sodium.cryptoSecretstreamXchacha20poly1305InitPush(key);
  final out = BytesBuilder(copy: false);
  var offset = 0;
  var tag = Sodium.cryptoSecretstreamXchacha20poly1305TagMessage;
  while (tag != Sodium.cryptoSecretstreamXchacha20poly1305TagFinal) {
    var chunkSize = encryptionChunkSize;
    if (offset + chunkSize >= plaintext.length) {
      chunkSize = plaintext.length - offset;
      tag = Sodium.cryptoSecretstreamXchacha20poly1305TagFinal;
    }
    final slice = Uint8List.sublistView(plaintext, offset, offset + chunkSize);
    offset += chunkSize;
    out.add(
      Sodium.cryptoSecretstreamXchacha20poly1305Push(
        initPush.state,
        slice,
        null,
        tag,
      ),
    );
  }
  return (ciphertext: out.takeBytes(), header: initPush.header, key: key);
}

Future<Uint8List> _httpGetRange(
  HttpClient client,
  String url,
  int start,
  int? endInclusive,
) async {
  final req = await client.getUrl(Uri.parse(url));
  req.headers.set(
    HttpHeaders.rangeHeader,
    endInclusive == null ? "bytes=$start-" : "bytes=$start-$endInclusive",
  );
  final res = await req.close();
  expect(
    res.statusCode,
    anyOf(HttpStatus.ok, HttpStatus.partialContent),
    reason: "Unexpected status ${res.statusCode}",
  );
  final b = BytesBuilder(copy: false);
  await for (final c in res) {
    b.add(c);
  }
  return b.takeBytes();
}

void main() {
  setUpAll(() {
    CryptoUtil.init();
  });

  test(
    "inspectMp4Header handles front moov, partial moov, mdat first, invalid",
    () {
      final ftyp = _box("ftyp", List.filled(16, 0x41));
      final smallMoov = _box("moov", _box("mvhd", List.filled(32, 0x42)));
      final smallMdat = _box("mdat", List.filled(64, 0x43));

      final faststart = _concat([ftyp, smallMoov, smallMdat]);
      expect(
        inspectMp4Header(faststart, faststart.length).kind,
        Mp4HeaderKind.frontMoov,
      );

      expect(
        inspectMp4Header(
          Uint8List.sublistView(faststart, 0, ftyp.length + 12),
          faststart.length,
        ).kind,
        Mp4HeaderKind.needMoreData,
      );

      final trailing = _concat([ftyp, smallMdat, smallMoov]);
      final scan = inspectMp4Header(trailing, trailing.length);
      expect(scan.kind, Mp4HeaderKind.mdatFirst);
      expect(scan.mdatEnd, ftyp.length + smallMdat.length);

      // Legacy QuickTime MOV starting with `wide` (no `ftyp`) -> `mdat` -> `moov`.
      final legacyMov = _concat([_box("wide", []), smallMdat, smallMoov]);
      final movScan = inspectMp4Header(legacyMov, legacyMov.length);
      expect(movScan.kind, Mp4HeaderKind.mdatFirst);
      expect(movScan.mdatEnd, 8 + smallMdat.length);

      expect(
        inspectMp4Header(Uint8List.fromList(List.filled(64, 0)), 64).kind,
        Mp4HeaderKind.invalid,
      );
    },
  );

  test(
    "hasTailMoovBox validates moov box and rejects fake mdat moov pattern",
    () {
      final fakeBytes = Uint8List.fromList([
        0,
        0,
        0,
        64,
        ...("moov".codeUnits),
        0,
        0,
        0,
        16,
        ...("xxxx".codeUnits),
        ...List.filled(48, 1),
      ]);
      expect(
        hasTailMoovBox(
          fakeBytes,
          tailStartPlainOffset: 1000,
          totalPlainLength: 1000 + fakeBytes.length,
        ),
        TailMoovStatus.notFound,
      );

      final realMoov = _box("moov", _box("mvhd", List.filled(40, 7)));
      final tail = _concat([Uint8List(32), realMoov]);
      expect(
        hasTailMoovBox(
          tail,
          tailStartPlainOffset: 5000,
          totalPlainLength: 5000 + tail.length,
          mdatEnd: 5032,
        ),
        TailMoovStatus.found,
      );
    },
  );

  test(
    "streams 3-chunk trailing-moov encrypted MP4 via loopback server",
    () async {
      final ftyp = _box("ftyp", List.filled(16, 0x11));
      final freeBox = _box("free", List.filled(128, 0x00));
      final moovBox = _box("moov", _box("mvhd", List.filled(2048, 0x5a)));
      const mdatPayloadLen = 9 * 1024 * 1024;
      final mdatPayload = Uint8List.fromList(
        List.generate(mdatPayloadLen, (i) => (i * 29 + 7) & 0xff),
      );
      final mdatBox = _box("mdat", mdatPayload);
      final plainMp4 = _concat([ftyp, freeBox, mdatBox, moovBox]);
      final mdatEnd = plainMp4.length - moovBox.length;

      final enc = _encryptSecretStream(plainMp4);
      final tmpDir = await Directory.systemTemp.createTemp("prog_test_tail_");
      addTearDown(() => tmpDir.delete(recursive: true));

      final requestedRanges = <String>[];
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      origin.listen((req) async {
        final res = req.response;
        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader);
        requestedRanges.add(rangeHeader ?? "FULL");
        final m = rangeHeader == null
            ? null
            : RegExp(r"^bytes=(\d+)-(\d+)$").firstMatch(rangeHeader);
        if (m == null) {
          res.statusCode = HttpStatus.ok;
          res.contentLength = enc.ciphertext.length;
          res.add(enc.ciphertext);
        } else {
          final s = int.parse(m[1]!);
          final e = int.parse(m[2]!);
          res.statusCode = HttpStatus.partialContent;
          res.headers.set(
            "Content-Range",
            "bytes $s-$e/${enc.ciphertext.length}",
          );
          res.contentLength = e - s + 1;
          res.add(Uint8List.sublistView(enc.ciphertext, s, e + 1));
        }
        await res.close();
      });

      final events = ReceivePort();
      final commands = Completer<SendPort>();
      final source = Completer<String>();
      final complete = Completer<void>();
      final outputPath = "${tmpDir.path}/out.mp4";

      events.listen((dynamic ev) {
        if (ev is SendPort && !commands.isCompleted) {
          commands.complete(ev);
        } else if (ev
                is ({String source, double? aspectRatio, int? durationMs}) &&
            !source.isCompleted) {
          source.complete(ev.source);
        } else if (ev is ({bool complete}) &&
            ev.complete &&
            !complete.isCompleted) {
          complete.complete();
        } else if (ev is ({bool unsupported})) {
          fail("Expected trailing-moov MP4 to stream, got unsupported=true");
        } else if (ev is ({String error})) {
          fail("Worker error: ${ev.error}");
        }
      });

      final worker = await Isolate.spawn(runProgressiveVideoServer, (
        events: events.sendPort,
        encryptedPath: "${tmpDir.path}/none.enc",
        resumablePath: "${tmpDir.path}/none.res",
        resumableChunkSize: 40 * 1024 * 1024,
        output: outputPath,
        size: enc.ciphertext.length,
        header: enc.header,
        key: enc.key,
        remoteUrl: "http://127.0.0.1:${origin.port}/video.enc",
        remoteHeaders: const <String, String>{},
        allowTailMoov: true,
      ));

      final streamUrl = await source.future;
      final client = HttpClient();
      addTearDown(() => client.close(force: true));

      final gotHead = await _httpGetRange(
        client,
        streamUrl,
        0,
        ftyp.length - 1,
      );
      expect(gotHead, equals(ftyp));

      final gotMoov = await _httpGetRange(
        client,
        streamUrl,
        mdatEnd,
        plainMp4.length - 1,
      );
      expect(gotMoov, equals(moovBox));

      const midOffset = 5 * 1024 * 1024;
      final gotMid = await _httpGetRange(
        client,
        streamUrl,
        midOffset,
        midOffset + 4095,
      );
      expect(
        gotMid,
        equals(Uint8List.sublistView(plainMp4, midOffset, midOffset + 4096)),
      );

      await complete.future;
      (await commands.future).send(null);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      worker.kill(priority: Isolate.immediate);
      events.close();

      final fullOut = await File(outputPath).readAsBytes();
      expect(fullOut, equals(plainMp4));
      final chunk1MacOffset = 2 * decryptionChunkSize - 16;
      final chunk1MacIdx = requestedRanges.indexWhere(
        (r) => r == "bytes=$chunk1MacOffset-${chunk1MacOffset + 7}",
      );
      final chunk2Idx = requestedRanges.indexWhere(
        (r) => r.startsWith("bytes=${2 * decryptionChunkSize}-"),
      );
      final chunk1Idx = requestedRanges.indexWhere(
        (r) => r.startsWith(
          "bytes=$decryptionChunkSize-${2 * decryptionChunkSize - 1}",
        ),
      );
      expect(chunk1MacIdx, isNonNegative);
      expect(chunk2Idx, greaterThan(chunk1MacIdx));
      expect(chunk1Idx, greaterThan(chunk2Idx));
    },
  );

  test("streams faststart front-moov without tail MAC probes", () async {
    final ftyp = _box("ftyp", List.filled(16, 0x11));
    final moovBox = _box("moov", _box("mvhd", List.filled(1024, 0x2a)));
    const mdatPayloadLen = 5 * 1024 * 1024;
    final mdatBox = _box("mdat", Uint8List(mdatPayloadLen));
    final plainMp4 = _concat([ftyp, moovBox, mdatBox]);
    final enc = _encryptSecretStream(plainMp4);

    final tmpDir = await Directory.systemTemp.createTemp("prog_test_front_");
    addTearDown(() => tmpDir.delete(recursive: true));

    final requestedRanges = <String>[];
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((req) async {
      final res = req.response;
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader)!;
      requestedRanges.add(rangeHeader);
      final m = RegExp(r"^bytes=(\d+)-(\d+)$").firstMatch(rangeHeader)!;
      final s = int.parse(m[1]!);
      final e = int.parse(m[2]!);
      res.statusCode = HttpStatus.partialContent;
      res.headers.set("Content-Range", "bytes $s-$e/${enc.ciphertext.length}");
      res.contentLength = e - s + 1;
      res.add(Uint8List.sublistView(enc.ciphertext, s, e + 1));
      await res.close();
    });

    final events = ReceivePort();
    final commands = Completer<SendPort>();
    final source = Completer<String>();
    final complete = Completer<void>();
    final outputPath = "${tmpDir.path}/out.mp4";

    events.listen((dynamic ev) {
      if (ev is SendPort && !commands.isCompleted) {
        commands.complete(ev);
      } else if (ev
              is ({String source, double? aspectRatio, int? durationMs}) &&
          !source.isCompleted) {
        source.complete(ev.source);
      } else if (ev is ({bool complete}) &&
          ev.complete &&
          !complete.isCompleted) {
        complete.complete();
      } else if (ev is ({bool unsupported})) {
        fail("Expected front-moov MP4 to stream, got unsupported=true");
      } else if (ev is ({String error})) {
        fail("Worker error: ${ev.error}");
      }
    });

    final worker = await Isolate.spawn(runProgressiveVideoServer, (
      events: events.sendPort,
      encryptedPath: "${tmpDir.path}/none.enc",
      resumablePath: "${tmpDir.path}/none.res",
      resumableChunkSize: 40 * 1024 * 1024,
      output: outputPath,
      size: enc.ciphertext.length,
      header: enc.header,
      key: enc.key,
      remoteUrl: "http://127.0.0.1:${origin.port}/video.enc",
      remoteHeaders: const <String, String>{},
      allowTailMoov: true,
    ));

    final streamUrl = await source.future;
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final gotMoov = await _httpGetRange(
      client,
      streamUrl,
      ftyp.length,
      ftyp.length + moovBox.length - 1,
    );
    expect(gotMoov, equals(moovBox));

    await complete.future;
    (await commands.future).send(null);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    worker.kill(priority: Isolate.immediate);
    events.close();

    // Verify 0 8-byte MAC range requests were made for front-moov.
    expect(
      requestedRanges.where((r) {
        final parts = r.substring(6).split("-");
        return int.parse(parts[1]) - int.parse(parts[0]) + 1 == 8;
      }),
      isEmpty,
    );
    expect(await File(outputPath).readAsBytes(), equals(plainMp4));
  });

  test(
    "falls back cleanly (unsupported: true) when server ignores Range",
    () async {
      final ftyp = _box("ftyp", List.filled(16, 0x11));
      final mdatBox = _box("mdat", List.filled(5 * 1024 * 1024, 0x22));
      final moovBox = _box("moov", _box("mvhd", List.filled(128, 0x33)));
      final plainMp4 = _concat([ftyp, mdatBox, moovBox]);
      final enc = _encryptSecretStream(plainMp4);

      final tmpDir = await Directory.systemTemp.createTemp(
        "prog_test_norange_",
      );
      addTearDown(() => tmpDir.delete(recursive: true));

      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      origin.listen((req) async {
        final res = req.response;
        res.statusCode = HttpStatus.ok;
        res.contentLength = enc.ciphertext.length;
        res.add(enc.ciphertext);
        await res.close();
      });

      final events = ReceivePort();
      final unsupported = Completer<bool>();
      final commands = Completer<SendPort>();

      events.listen((dynamic ev) {
        if (ev is SendPort && !commands.isCompleted) {
          commands.complete(ev);
        } else if (ev is ({bool unsupported}) && !unsupported.isCompleted) {
          unsupported.complete(ev.unsupported);
        }
      });

      final worker = await Isolate.spawn(runProgressiveVideoServer, (
        events: events.sendPort,
        encryptedPath: "${tmpDir.path}/none.enc",
        resumablePath: "${tmpDir.path}/none.res",
        resumableChunkSize: 40 * 1024 * 1024,
        output: "${tmpDir.path}/out.mp4",
        size: enc.ciphertext.length,
        header: enc.header,
        key: enc.key,
        remoteUrl: "http://127.0.0.1:${origin.port}/video.enc",
        remoteHeaders: const <String, String>{},
        allowTailMoov: true,
      ));

      expect(await unsupported.future, isTrue);
      if (commands.isCompleted) {
        (await commands.future).send(null);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      worker.kill(priority: Isolate.immediate);
      events.close();
    },
  );

  test("rejects tampered chunk MAC with error event", () async {
    final ftyp = _box("ftyp", List.filled(16, 0x11));
    final mdatBox = _box("mdat", List.filled(5 * 1024 * 1024, 0x22));
    final moovBox = _box("moov", _box("mvhd", List.filled(128, 0x33)));
    final plainMp4 = _concat([ftyp, mdatBox, moovBox]);
    final enc = _encryptSecretStream(plainMp4);

    // Flip 1 bit in chunk 0's trailing MAC (last 16 bytes of chunk 0).
    final corrupted = Uint8List.fromList(enc.ciphertext);
    corrupted[decryptionChunkSize - 12] ^= 0x01;

    final tmpDir = await Directory.systemTemp.createTemp("prog_test_tamper_");
    addTearDown(() => tmpDir.delete(recursive: true));

    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((req) async {
      final res = req.response;
      final m = RegExp(
        r"^bytes=(\d+)-(\d+)$",
      ).firstMatch(req.headers.value(HttpHeaders.rangeHeader)!)!;
      final s = int.parse(m[1]!);
      final e = int.parse(m[2]!);
      res.statusCode = HttpStatus.partialContent;
      res.headers.set("Content-Range", "bytes $s-$e/${corrupted.length}");
      res.contentLength = e - s + 1;
      res.add(Uint8List.sublistView(corrupted, s, e + 1));
      await res.close();
    });

    final events = ReceivePort();
    final err = Completer<String>();
    final commands = Completer<SendPort>();

    events.listen((dynamic ev) {
      if (ev is SendPort && !commands.isCompleted) {
        commands.complete(ev);
      } else if (ev is ({String error}) && !err.isCompleted) {
        err.complete(ev.error);
      }
    });

    final worker = await Isolate.spawn(runProgressiveVideoServer, (
      events: events.sendPort,
      encryptedPath: "${tmpDir.path}/none.enc",
      resumablePath: "${tmpDir.path}/none.res",
      resumableChunkSize: 40 * 1024 * 1024,
      output: "${tmpDir.path}/out.mp4",
      size: corrupted.length,
      header: enc.header,
      key: enc.key,
      remoteUrl: "http://127.0.0.1:${origin.port}/video.enc",
      remoteHeaders: const <String, String>{},
      allowTailMoov: true,
    ));

    expect(await err.future, isNotEmpty);
    if (commands.isCompleted) {
      (await commands.future).send(null);
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    worker.kill(priority: Isolate.immediate);
    events.close();
  });

  group("ProgressiveVideoBufferTracker", () {
    test("computes contiguous ahead buffer across sequential and seek gaps", () {
      const chunkBytes = 1000;
      const totalChunks = 4;
      // 3 full chunks (3000 B) + 500 B final chunk = 3500 B plaintext.
      const encryptedSize =
          3500 + totalChunks * SecretStreamChunkDecryptor.abytes;
      final tracker = ProgressiveVideoBufferTracker(chunkSizeBytes: chunkBytes);

      expect(tracker.bufferedFractionFor(0.0), isNull);

      var notifications = 0;
      tracker.addListener(() => notifications++);

      // Simulate trailing-moov prep: chunk 0 and chunk 3 arrive first.
      tracker.markChunkLoaded(
        chunkIndex: 0,
        totalChunks: totalChunks,
        encryptedSize: encryptedSize,
      );
      tracker.markChunkLoaded(
        chunkIndex: 3,
        totalChunks: totalChunks,
        encryptedSize: encryptedSize,
      );
      expect(notifications, 2);

      // Duplicate notification does not re-notify listeners.
      tracker.markChunkLoaded(
        chunkIndex: 0,
        totalChunks: totalChunks,
        encryptedSize: encryptedSize,
      );
      expect(notifications, 2);

      // From 0%, contiguous buffer stops at chunk 1 (1000 / 3500), ignoring gap at chunk 1..2.
      expect(tracker.bufferedFractionFor(0.0), closeTo(1000 / 3500, 1e-6));

      // Scrubbing into unloaded chunk 2 yields playhead position (nothing buffered ahead).
      expect(tracker.bufferedFractionFor(0.65), closeTo(0.65, 1e-6));

      // Once chunk 1 and chunk 2 finish, contiguous buffer reaches 1.0 everywhere.
      tracker.markChunkLoaded(
        chunkIndex: 1,
        totalChunks: totalChunks,
        encryptedSize: encryptedSize,
      );
      expect(tracker.bufferedFractionFor(0.0), closeTo(2000 / 3500, 1e-6));

      tracker.markChunkLoaded(
        chunkIndex: 2,
        totalChunks: totalChunks,
        encryptedSize: encryptedSize,
      );
      expect(tracker.bufferedFractionFor(0.0), 1.0);
      expect(tracker.bufferedFractionFor(0.65), 1.0);
    });

    test("markComplete forces buffered fraction to 1.0", () {
      final tracker = ProgressiveVideoBufferTracker(chunkSizeBytes: 1000);
      tracker.markComplete();
      expect(tracker.bufferedFractionFor(0.0), 1.0);
      expect(tracker.bufferedFractionFor(0.42), 1.0);
    });
  });

  group("extractMp4Metadata", () {
    Uint8List buildMvhdV0({required int timescale, required int duration}) {
      final payload = Uint8List(96);
      final bd = ByteData.sublistView(payload);
      bd.setUint32(12, timescale);
      bd.setUint32(16, duration);
      return _box("mvhd", payload);
    }

    Uint8List buildTkhdV0({
      required int width,
      required int height,
      required List<int> matrix,
    }) {
      final payload = Uint8List(84);
      final bd = ByteData.sublistView(payload);
      for (var i = 0; i < 9; i++) {
        bd.setInt32(40 + i * 4, matrix[i]);
      }
      bd.setUint32(76, width << 16);
      bd.setUint32(80, height << 16);
      return _box("tkhd", payload);
    }

    Uint8List buildHdlr(String handlerType) {
      final payload = Uint8List(24);
      for (var i = 0; i < 4; i++) {
        payload[8 + i] = handlerType.codeUnitAt(i);
      }
      return _box("hdlr", payload);
    }

    test(
      "extracts post-rotation portrait and landscape aspect ratios and duration",
      () {
        const unity = [0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000];
        const rotNeg90 = [
          0,
          0x00010000,
          0,
          -0x00010000,
          0,
          0,
          0,
          0,
          0x40000000,
        ];
        const rotPos90 = [
          0,
          -0x00010000,
          0,
          0x00010000,
          0,
          0,
          0,
          0,
          0x40000000,
        ];

        final rotatedPortrait = _concat([
          _box("ftyp", List<int>.filled(12, 0)),
          _box("moov", [
            ...buildMvhdV0(timescale: 1000, duration: 136500),
            // Audio track with 0x0 dimensions should be skipped.
            ..._box("trak", [
              ...buildTkhdV0(width: 0, height: 0, matrix: unity),
              ..._box("mdia", buildHdlr("soun")),
            ]),
            // Video track stored 3840x2160 with -90 rotation -> 2160x3840 (9:16).
            ..._box("trak", [
              ...buildTkhdV0(width: 3840, height: 2160, matrix: rotNeg90),
              ..._box("mdia", buildHdlr("vide")),
            ]),
          ]),
        ]);

        final portraitMeta = extractMp4Metadata(rotatedPortrait);
        expect(portraitMeta.aspectRatio, closeTo(2160 / 3840, 1e-6));
        expect(portraitMeta.durationMs, 136500);

        final rotatedLandscape = _box("moov", [
          ...buildMvhdV0(timescale: 600, duration: 6000),
          ..._box("trak", [
            ...buildTkhdV0(width: 1080, height: 2378, matrix: rotPos90),
            ..._box("mdia", buildHdlr("vide")),
          ]),
        ]);
        final landscapeMeta = extractMp4Metadata(rotatedLandscape);
        expect(landscapeMeta.aspectRatio, closeTo(2378 / 1080, 1e-6));
        expect(landscapeMeta.durationMs, 10000);
      },
    );
  });

  test("rejects trailing-moov MP4 when allowTailMoov is false", () async {
    final tmpDir = await Directory.systemTemp.createTemp("ente_prog_notail_");
    addTearDown(() => tmpDir.delete(recursive: true));

    final ftyp = _box("ftyp", List.filled(16, 0x11));
    final mdatBox = _box("mdat", List.filled(5 * 1024 * 1024, 0x22));
    final moovBox = _box("moov", [..._box("mvhd", List.filled(32, 0))]);
    final plain = _concat([ftyp, mdatBox, moovBox]);
    final enc = _encryptSecretStream(plain);

    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((req) async {
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader) ?? "";
      final m = RegExp(r"bytes=(\d+)-(\d+)").firstMatch(rangeHeader);
      final res = req.response;
      if (m == null) {
        res.statusCode = HttpStatus.badRequest;
      } else {
        final s = int.parse(m[1]!);
        final e = int.parse(m[2]!);
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(
          "Content-Range",
          "bytes $s-$e/${enc.ciphertext.length}",
        );
        res.contentLength = e - s + 1;
        res.add(Uint8List.sublistView(enc.ciphertext, s, e + 1));
      }
      await res.close();
    });

    final events = ReceivePort();
    final unsupported = Completer<bool>();
    final commands = Completer<SendPort>();

    events.listen((dynamic ev) {
      if (ev is SendPort && !commands.isCompleted) {
        commands.complete(ev);
      } else if (ev is ({bool unsupported}) && !unsupported.isCompleted) {
        unsupported.complete(ev.unsupported);
      }
    });

    final worker = await Isolate.spawn(runProgressiveVideoServer, (
      events: events.sendPort,
      encryptedPath: "${tmpDir.path}/none.enc",
      resumablePath: "${tmpDir.path}/none.res",
      resumableChunkSize: 40 * 1024 * 1024,
      output: "${tmpDir.path}/out.mp4",
      size: enc.ciphertext.length,
      header: enc.header,
      key: enc.key,
      remoteUrl: "http://127.0.0.1:${origin.port}/video.enc",
      remoteHeaders: const <String, String>{},
      allowTailMoov: false,
    ));

    expect(await unsupported.future, isTrue);
    if (commands.isCompleted) {
      (await commands.future).send(null);
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    worker.kill(priority: Isolate.immediate);
    events.close();
  });

  test(
    "handles trailing-moov when front probe crosses multiple chunks",
    () async {
      final tmpDir = await Directory.systemTemp.createTemp(
        "ente_prog_multifront_",
      );
      addTearDown(() => tmpDir.delete(recursive: true));

      // ftyp + >4 MiB free atom forces front probe to fetch chunk 0 and chunk 1
      // before finding mdat whose end lands inside chunk 1 (tail overlap).
      final ftyp = _box("ftyp", List.filled(16, 0x11));
      final freeBox = _box("free", List.filled(4 * 1024 * 1024 + 1024, 0x00));
      final mdatBox = _box("mdat", List.filled(200000, 0x22));
      final moovBox = _box("moov", [..._box("mvhd", List.filled(32, 0))]);
      final plain = _concat([ftyp, freeBox, mdatBox, moovBox]);
      final enc = _encryptSecretStream(plain);

      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => origin.close(force: true));
      origin.listen((req) async {
        final rangeHeader = req.headers.value(HttpHeaders.rangeHeader) ?? "";
        final m = RegExp(r"bytes=(\d+)-(\d+)").firstMatch(rangeHeader);
        final res = req.response;
        if (m == null) {
          res.statusCode = HttpStatus.badRequest;
        } else {
          final s = int.parse(m[1]!);
          final e = int.parse(m[2]!);
          res.statusCode = HttpStatus.partialContent;
          res.headers.set(
            "Content-Range",
            "bytes $s-$e/${enc.ciphertext.length}",
          );
          res.contentLength = e - s + 1;
          res.add(Uint8List.sublistView(enc.ciphertext, s, e + 1));
        }
        await res.close();
      });

      final events = ReceivePort();
      final commands = Completer<SendPort>();
      final source = Completer<String>();
      final complete = Completer<void>();

      events.listen((dynamic ev) {
        if (ev is SendPort && !commands.isCompleted) {
          commands.complete(ev);
        } else if (ev
                is ({String source, double? aspectRatio, int? durationMs}) &&
            !source.isCompleted) {
          source.complete(ev.source);
        } else if (ev is ({bool complete}) &&
            ev.complete &&
            !complete.isCompleted) {
          complete.complete();
        } else if (ev is ({bool unsupported})) {
          fail("Expected overlapping front+tail moov MP4 to stream");
        } else if (ev is ({String error})) {
          fail("Worker error: ${ev.error}");
        }
      });

      final worker = await Isolate.spawn(runProgressiveVideoServer, (
        events: events.sendPort,
        encryptedPath: "${tmpDir.path}/none.enc",
        resumablePath: "${tmpDir.path}/none.res",
        resumableChunkSize: 40 * 1024 * 1024,
        output: "${tmpDir.path}/out.mp4",
        size: enc.ciphertext.length,
        header: enc.header,
        key: enc.key,
        remoteUrl: "http://127.0.0.1:${origin.port}/video.enc",
        remoteHeaders: const <String, String>{},
        allowTailMoov: true,
      ));

      final streamUrl = await source.future;
      final client = HttpClient();
      addTearDown(() => client.close(force: true));
      final moovStart = ftyp.length + freeBox.length + mdatBox.length;
      final gotMoov = await _httpGetRange(
        client,
        streamUrl,
        moovStart,
        plain.length - 1,
      );
      expect(gotMoov, moovBox);

      await complete.future;
      if (commands.isCompleted) {
        (await commands.future).send(null);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      worker.kill(priority: Isolate.immediate);
      events.close();
    },
  );

  test("streams single-chunk (<4 MiB) trailing-moov MP4 cleanly", () async {
    final tmpDir = await Directory.systemTemp.createTemp(
      "ente_prog_single_chunk_tail_",
    );
    addTearDown(() => tmpDir.delete(recursive: true));

    final ftyp = _box("ftyp", List.filled(16, 0x11));
    final mdatBox = _box("mdat", List.filled(16384, 0x22));
    final moovBox = _box("moov", [..._box("mvhd", List.filled(32, 0))]);
    final plain = _concat([ftyp, mdatBox, moovBox]);
    final enc = _encryptSecretStream(plain);

    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    origin.listen((req) async {
      final rangeHeader = req.headers.value(HttpHeaders.rangeHeader) ?? "";
      final m = RegExp(r"bytes=(\d+)-(\d+)").firstMatch(rangeHeader);
      final res = req.response;
      if (m == null) {
        res.statusCode = HttpStatus.badRequest;
      } else {
        final s = int.parse(m[1]!);
        final e = int.parse(m[2]!);
        res.statusCode = HttpStatus.partialContent;
        res.headers.set(
          "Content-Range",
          "bytes $s-$e/${enc.ciphertext.length}",
        );
        res.contentLength = e - s + 1;
        res.add(Uint8List.sublistView(enc.ciphertext, s, e + 1));
      }
      await res.close();
    });

    final events = ReceivePort();
    final commands = Completer<SendPort>();
    final source = Completer<String>();
    final complete = Completer<void>();

    events.listen((dynamic ev) {
      if (ev is SendPort && !commands.isCompleted) {
        commands.complete(ev);
      } else if (ev
              is ({String source, double? aspectRatio, int? durationMs}) &&
          !source.isCompleted) {
        source.complete(ev.source);
      } else if (ev is ({bool complete}) &&
          ev.complete &&
          !complete.isCompleted) {
        complete.complete();
      } else if (ev is ({bool unsupported})) {
        fail("Expected single-chunk trailing-moov MP4 to stream");
      } else if (ev is ({String error})) {
        fail("Worker error: ${ev.error}");
      }
    });

    final worker = await Isolate.spawn(runProgressiveVideoServer, (
      events: events.sendPort,
      encryptedPath: "${tmpDir.path}/none.enc",
      resumablePath: "${tmpDir.path}/none.res",
      resumableChunkSize: 40 * 1024 * 1024,
      output: "${tmpDir.path}/out.mp4",
      size: enc.ciphertext.length,
      header: enc.header,
      key: enc.key,
      remoteUrl: "http://127.0.0.1:${origin.port}/video.enc",
      remoteHeaders: const <String, String>{},
      allowTailMoov: true,
    ));

    final streamUrl = await source.future;
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final moovStart = ftyp.length + mdatBox.length;
    final gotMoov = await _httpGetRange(
      client,
      streamUrl,
      moovStart,
      plain.length - 1,
    );
    expect(gotMoov, moovBox);
    final gotAll = await _httpGetRange(client, streamUrl, 0, plain.length - 1);
    expect(gotAll, plain);

    await complete.future;
    if (commands.isCompleted) {
      (await commands.future).send(null);
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    worker.kill(priority: Isolate.immediate);
    events.close();
  });
}
