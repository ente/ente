import "dart:io";
import "dart:typed_data";

import "package:ente_crypto/ente_crypto.dart";
import "package:flutter_test/flutter_test.dart";
import "package:worker_pool/worker_pool.dart";

int _throwFsError(int code) {
  throw FileSystemException(
    "Write failed",
    "/a",
    OSError("Storage error", code),
  );
}

int _throwTypedCryptoError(String kind) {
  switch (kind) {
    case "partial":
      throw PartialReadException("short read");
    case "verify":
      throw VerificationError("bad tag", "pull -1");
    case "pull":
      throw StreamPullErr("decryptFile", "pull -1");
    default:
      throw StateError("unexpected");
  }
}

void main() {
  late WorkerPool pool;

  setUp(() async {
    pool = WorkerPool(defaultWorkers: 1);
    await pool.start(workers: 1);
    await WorkerPool.shared.start(workers: 1);
  });

  tearDown(() async {
    await pool.stop();
    await WorkerPool.shared.stop();
  });

  test(
    "preserves FileSystemException OS error codes and worker stack traces",
    () async {
      for (final code in [28, 69, 112, 122]) {
        try {
          await pool.run(_throwFsError, code, name: "fsError");
          fail("Expected FileSystemException for errno $code");
        } on FileSystemException catch (e, s) {
          expect(e.path, "/a");
          expect(e.osError?.errorCode, code);
          expect(s.toString(), contains("_throwFsError"));
        }
      }
    },
  );

  test("preserves typed crypto exceptions and worker stack traces", () async {
    await expectLater(
      pool.run(_throwTypedCryptoError, "partial"),
      throwsA(isA<PartialReadException>()),
    );
    await expectLater(
      pool.run(_throwTypedCryptoError, "verify"),
      throwsA(isA<VerificationError>()),
    );
    await expectLater(
      pool.run(_throwTypedCryptoError, "pull"),
      throwsA(isA<StreamPullErr>()),
    );
  });

  test(
    "CryptoUtil.decryptFile propagates PathNotFoundException with worker stack",
    () async {
      final dir = await Directory.systemTemp.createTemp("ente_crypto_err_");
      addTearDown(() async {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      });

      try {
        await CryptoUtil.decryptFile(
          "${dir.path}/missing.enc",
          "${dir.path}/out.bin",
          Uint8List(24),
          Uint8List(32),
        );
        fail("Expected PathNotFoundException");
      } on PathNotFoundException catch (e, s) {
        expect(e.path, "${dir.path}/missing.enc");
        expect(s.toString(), contains("chachaDecryptFile"));
      }
    },
  );

  test(
    "crypto key derivation propagates WorkerCancelledException when pool is stopped",
    () async {
      await WorkerPool.shared.stop();

      await expectLater(
        CryptoUtil.deriveKey(Uint8List(4), Uint8List(16), 1024, 1),
        throwsA(isA<WorkerCancelledException>()),
      );
      await expectLater(
        CryptoUtil.deriveLoginKey(Uint8List(32)),
        throwsA(isA<WorkerCancelledException>()),
      );
    },
  );
}
