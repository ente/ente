import "dart:io";

import "package:dio/dio.dart";
import "package:flutter/services.dart" show PlatformException;
import "package:sqlite_async/sqlite3_common.dart" show SqliteException;

class DeviceStorageFullException implements Exception {
  const DeviceStorageFullException();

  @override
  String toString() => "Device storage is full";
}

bool isDeviceStorageFullError(Object error) {
  if (error is DeviceStorageFullException) {
    return true;
  }
  if (error is FileSystemException) {
    final code = error.osError?.errorCode;
    if (Platform.isWindows) {
      return code == 112;
    }
    if (Platform.isIOS || Platform.isMacOS) {
      return code == 28 || code == 69;
    }
    return code == 28 || code == 122;
  }
  if (error is SqliteException) {
    // SQLITE_FULL = 13
    return error.resultCode == 13;
  }
  if (error is PlatformException) {
    return error.code == "NSCocoaErrorDomain (640)" ||
        error.code == "NSPOSIXErrorDomain (28)" ||
        error.code == "PHPhotosErrorDomain (3305)";
  }
  if (error is DioException && error.error != null) {
    return isDeviceStorageFullError(error.error!);
  }
  return false;
}
