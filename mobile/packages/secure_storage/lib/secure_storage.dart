import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

const _keychain = MethodChannel('io.ente.secure_storage/keychain');

extension CheckedSecureStorage on FlutterSecureStorage {
  Future<String?> readChecked({required String key}) {
    if (!Platform.isIOS) return read(key: key);
    return _keychain.invokeMethod<String>('read', {
      'key': key,
      ...iOptions.toMap(),
    });
  }

  Future<void> deleteChecked({required String key}) async {
    await delete(key: key);
    if (Platform.isIOS && await readChecked(key: key) != null) {
      throw StateError('Keychain delete failed: $key');
    }
  }
}
