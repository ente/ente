import "dart:io";
import "dart:isolate";

import "package:archive/archive_io.dart";
import "package:crypto/crypto.dart";
import "package:ente_photos_platform/ente_photos_platform.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";
import "package:path/path.dart" as path;
import "package:path_provider/path_provider.dart";
import "package:photos/main.dart" show isProcessBg;
import "package:photos/services/remote_assets_service.dart";
import "package:synchronized/synchronized.dart";

enum RewindAssetsStatus { ready, unpackingElsewhere, unavailable }

class RewindAssetStore {
  static const lilitaOne = "Lilita One";
  static const nunito = "Nunito";
  static const bagelFatOne = "Bagel Fat One";
  static const courierPrime = "Courier Prime";
  static const figtree = "Figtree";

  static const _version = "rewind-2026-v14";
  static const _url = "https://rewind-assets.ente.com/$_version.zip";
  static const _sha256 =
      "ab05bac229fa92237d1b4a9224080f9bf4bcbcd96a9254fbe20fff51a66ac0f3";
  static const _fileCount = 97;
  static const _totalBytes = 8288677;
  static const _lockName = "rewind-assets";
  static const _fonts = {
    lilitaOne: "fonts/LilitaOne-Regular.ttf",
    nunito: "fonts/Nunito-Black.ttf",
    bagelFatOne: "fonts/BagelFatOne-Regular.ttf",
    courierPrime: "fonts/CourierPrime-Regular.ttf",
    figtree: "fonts/Figtree-Bold.ttf",
  };

  final _logger = Logger("RewindAssetStore");
  final _lock = Lock();
  String? _directory;
  var _fontsLoaded = false;

  File file(String name) => File(path.join(_directory!, name));

  Future<RewindAssetsStatus> prepare() => _lock.synchronized(() async {
    try {
      final directory = await _unpacked();
      if (directory == null) return RewindAssetsStatus.unpackingElsewhere;
      await _loadFonts(directory);
      _directory = directory;
      return RewindAssetsStatus.ready;
    } catch (e, s) {
      _logger.warning("Rewind assets are not available", e, s);
      return RewindAssetsStatus.unavailable;
    }
  });

  static Future<Directory> _target() async => Directory(
    path.join(
      (await getApplicationSupportDirectory()).path,
      "rewind-assets",
      _version,
    ),
  );

  static Future<bool> _isComplete(Directory directory) async {
    try {
      if (!await directory.exists()) return false;
      var files = 0;
      var bytes = 0;
      await for (final entity in directory.list(recursive: true)) {
        if (entity is! File) continue;
        files++;
        bytes += await entity.length();
      }
      return files == _fileCount && bytes == _totalBytes;
    } on FileSystemException {
      return false;
    }
  }

  static Future<String?> _unpacked() async {
    final target = await _target();
    if (await _isComplete(target)) return target.path;
    final acquired = await ProcessLockClient.instance.tryAcquire(
      name: _lockName,
      origin: isProcessBg ? "bg" : "fg",
      operation: "unpack",
    );
    if (!acquired) return null;
    try {
      if (!await _isComplete(target)) await _unpack(target);
      return target.path;
    } finally {
      await ProcessLockClient.instance.release(name: _lockName);
    }
  }

  static Future<void> _unpack(Directory target) async {
    final zipPath = await _verifiedZipPath();
    final stagingPath = "${target.path}.unpacking";
    final staging = Directory(stagingPath);
    if (await staging.exists()) await staging.delete(recursive: true);
    await Isolate.run(() => _unzip(zipPath, stagingPath));
    if (!await _isComplete(staging)) {
      throw StateError("Unpacked Rewind assets are incomplete");
    }
    if (await target.exists()) await target.delete(recursive: true);
    await staging.rename(target.path);
    await RemoteAssetsService.instance.deleteAsset(_url);
    for (final entry in await target.parent.list().toList()) {
      if (path.basename(entry.path) != _version) {
        await entry.delete(recursive: true);
      }
    }
  }

  static Future<String> _verifiedZipPath() async {
    final cached = await RemoteAssetsService.instance.getAsset(
      _url,
      expectedSha256: _sha256,
    );
    final cachedPath = cached.path;
    if (await Isolate.run(() => _sha256Of(cachedPath)) == _sha256) {
      return cachedPath;
    }
    final fresh = await RemoteAssetsService.instance.getAsset(
      _url,
      expectedSha256: _sha256,
      refetch: true,
    );
    return fresh.path;
  }

  Future<void> _loadFonts(String directory) async {
    if (_fontsLoaded) return;
    for (final MapEntry(key: family, value: name) in _fonts.entries) {
      final bytes = await File(path.join(directory, name)).readAsBytes();
      final loader = FontLoader(family)
        ..addFont(Future.value(ByteData.sublistView(bytes)));
      await loader.load();
    }
    _fontsLoaded = true;
  }
}

String _sha256Of(String filePath) =>
    sha256.convert(File(filePath).readAsBytesSync()).toString();

void _unzip(String zipPath, String outputPath) {
  final input = InputFileStream(zipPath);
  try {
    for (final entry in ZipDecoder().decodeStream(input)) {
      if (!entry.isFile) continue;
      final target = path.join(outputPath, path.normalize(entry.name));
      if (!path.isWithin(outputPath, target)) {
        throw FormatException("Unexpected entry ${entry.name}");
      }
      File(target)
        ..createSync(recursive: true)
        ..writeAsBytesSync(entry.content);
    }
  } finally {
    input.closeSync();
  }
}
