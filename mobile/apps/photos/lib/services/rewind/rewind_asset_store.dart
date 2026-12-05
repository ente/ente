import "dart:io";
import "dart:isolate";

import "package:archive/archive_io.dart";
import "package:flutter/services.dart";
import "package:logging/logging.dart";
import "package:path/path.dart" as path;
import "package:path_provider/path_provider.dart";
import "package:photos/services/remote_assets_service.dart";
import "package:synchronized/synchronized.dart";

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
  static const _unpackedMarker = ".unpacked";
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

  Future<bool> prepare() => _lock.synchronized(() async {
    try {
      final directory = await _unpacked();
      await _loadFonts(directory);
      _directory = directory;
      return true;
    } catch (e, s) {
      _logger.warning("Rewind assets are not available", e, s);
      return false;
    }
  });

  Future<bool> isUnpacked() async => _isUnpacked(await _target());

  static Future<Directory> _target() async => Directory(
    path.join(
      (await getApplicationSupportDirectory()).path,
      "rewind-assets",
      _version,
    ),
  );

  static Future<bool> _isUnpacked(Directory target) =>
      File(path.join(target.path, _unpackedMarker)).exists();

  static Future<String> _unpacked() async {
    final target = await _target();
    if (await _isUnpacked(target)) return target.path;
    final zip = await RemoteAssetsService.instance.getAsset(
      _url,
      expectedSha256: _sha256,
    );
    final zipPath = zip.path;
    final stagingPath = "${target.path}.unpacking";
    final staging = Directory(stagingPath);
    if (await staging.exists()) await staging.delete(recursive: true);
    await Isolate.run(() => _unzip(zipPath, stagingPath));
    if (await target.exists()) await target.delete(recursive: true);
    await staging.rename(target.path);
    await RemoteAssetsService.instance.deleteAsset(_url);
    for (final entry in await target.parent.list().toList()) {
      if (path.basename(entry.path) != _version) {
        await entry.delete(recursive: true);
      }
    }
    return target.path;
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
    File(
      path.join(outputPath, RewindAssetStore._unpackedMarker),
    ).createSync(recursive: true);
  } finally {
    input.closeSync();
  }
}
