import "dart:io";

import "package:ente_crypto/src/models/errors.dart";
import "package:flutter_test/flutter_test.dart";

void main() {
  Future<Object?> unwrap(Object remote) async {
    try {
      await Future<void>.error(remote).unwrapExceptionInComputer();
    } catch (e) {
      return e;
    }
    return null;
  }

  test(
    "only the trailing OS error marks a worker error as storage full",
    () async {
      for (final (error, code) in [
        (
          const FileSystemException(
            "Write failed",
            "/a",
            OSError("No space", 28),
          ),
          28,
        ),
        (
          const FileSystemException(
            "Write failed",
            "/a",
            OSError("Disk full", 112),
          ),
          112,
        ),
        (
          const FileSystemException(
            "Write failed",
            "/a",
            OSError("Disc quota exceeded", 69),
          ),
          69,
        ),
        (
          const FileSystemException(
            "Write failed",
            "/a",
            OSError("Disk quota exceeded", 122),
          ),
          122,
        ),
        (
          const FileSystemException(
            "Open failed",
            "/x, errno = 28)",
            OSError("No such file", 2),
          ),
          null,
        ),
        (
          const FileSystemException(
            "Open failed",
            "/x (OS Error: y, errno = 28)",
            OSError("Denied", 13),
          ),
          null,
        ),
        (const FileSystemException("Open failed", "/x, errno = 28)"), null),
      ]) {
        // The worker sends back only the error text.
        final unwrapped = await unwrap(error.toString());
        if (code == null) {
          expect(unwrapped, error.toString(), reason: "$error");
        } else {
          expect(unwrapped, isA<FileSystemException>());
          expect((unwrapped! as FileSystemException).osError!.errorCode, code);
        }
      }
    },
  );
}
