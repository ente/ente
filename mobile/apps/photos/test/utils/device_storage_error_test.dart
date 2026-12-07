import "dart:io";

import "package:dio/dio.dart";
import "package:flutter_test/flutter_test.dart";
import "package:photos/utils/device_storage_error.dart";
import "package:sqlite_async/sqlite3_common.dart";

void main() {
  group("isDeviceStorageFullError", () {
    test("returns true for SqliteException primary result code 13", () {
      expect(
        isDeviceStorageFullError(
          SqliteException(13, "database or disk is full"),
        ),
        isTrue,
      );
      expect(
        isDeviceStorageFullError(
          SqliteException(13 | (1 << 8), "database or disk is full"),
        ),
        isTrue,
      );
    });

    test("returns false for non-full SqliteException codes", () {
      expect(
        isDeviceStorageFullError(SqliteException(5, "database is locked")),
        isFalse,
      );
    });

    test("matches FileSystemException disk full errno only", () {
      final fullCode = Platform.isWindows ? 112 : 28;
      expect(
        isDeviceStorageFullError(
          FileSystemException(
            "write failed",
            "/tmp/a",
            OSError("full", fullCode),
          ),
        ),
        isTrue,
      );
      expect(
        isDeviceStorageFullError(
          const FileSystemException("denied", "/tmp/a", OSError("perm", 13)),
        ),
        isFalse,
      );
    });

    test("matches DeviceStorageFullException and wrapped DioException", () {
      expect(
        isDeviceStorageFullError(const DeviceStorageFullException()),
        isTrue,
      );
      expect(
        isDeviceStorageFullError(
          DioException(
            requestOptions: RequestOptions(),
            error: SqliteException(13, "database or disk is full"),
          ),
        ),
        isTrue,
      );
    });
  });
}
