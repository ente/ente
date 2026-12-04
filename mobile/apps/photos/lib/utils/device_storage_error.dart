import "dart:io";

import "package:dio/dio.dart";
import "package:flutter/services.dart" show PlatformException;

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
    // ENOSPC / EDQUOT / Windows ERROR_DISK_FULL.
    if (Platform.isWindows) {
      return code == 112;
    }
    if (Platform.isIOS || Platform.isMacOS) {
      return code == 28 || code == 69;
    }
    return code == 28 || code == 122;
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
