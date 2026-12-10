import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';

String? extractRemoteIconHost(String raw) =>
    icons_api.extractIconHost(raw: raw);

class RemoteIconService {
  RemoteIconService._();

  static final RemoteIconService instance = RemoteIconService._();

  static final Logger _logger = Logger('RemoteIconService');

  icons_api.RemoteIconCache? _cache;
  String? _cacheDir;

  Future<void> init() async {
    if (PreferenceService.instance.shouldFetchRemoteIcons()) {
      await open();
    }
  }

  Future<void> open() async {
    if (_cache != null) return;
    try {
      final key = await Configuration.instance.getOrCreateRemoteIconCacheKey();
      final dir = await _cacheDirectory();
      if (dir == null || !PreferenceService.instance.shouldFetchRemoteIcons()) {
        return;
      }
      _cache ??= icons_api.openRemoteIconCache(cacheDir: dir, key: key);
    } catch (e, s) {
      _logger.warning('Failed to open icon cache', e, s);
    }
  }

  Future<void> closeAndClear() async {
    final cache = _cache;
    _cache = null;
    if (cache != null) {
      await cache.clearAll();
    } else {
      final dir = await _cacheDirectory();
      if (dir != null && await Directory(dir).exists()) {
        await icons_api.clearRemoteIconCacheDir(cacheDir: dir);
      }
    }
    await Configuration.instance.clearRemoteIconCacheKey();
  }

  @visibleForTesting
  void openForTesting({
    required String cacheDir,
    required Uint8List key,
    String? endpoint,
  }) {
    _cacheDir = cacheDir;
    _cache = icons_api.openRemoteIconCache(
      cacheDir: cacheDir,
      key: key,
      endpoint: endpoint,
    );
  }

  @visibleForTesting
  void resetForTesting() {
    _cache = null;
    _cacheDir = null;
  }

  void clearCache() => _cache?.clearMemory();

  Uint8List? getCachedSync(String host) => _cache?.getCached(host: host);

  Future<icons_api.IconFetchResult> fetchIcon(
    String host, {
    bool bypassBackoff = false,
  }) async {
    final cache = _cache;
    if (cache == null) {
      return const icons_api.IconFetchResult.unavailable();
    }
    return cache.fetch(host: host, bypassBackoff: bypassBackoff);
  }

  Future<String?> _cacheDirectory() async {
    if (_cacheDir != null) return _cacheDir;
    try {
      final baseDir = await getApplicationCacheDirectory();
      final dir = '${baseDir.path}${Platform.pathSeparator}remote_icons';
      _cacheDir = dir;
      return dir;
    } catch (e, s) {
      _logger.warning('Failed to resolve icon cache directory', e, s);
      return null;
    }
  }
}
