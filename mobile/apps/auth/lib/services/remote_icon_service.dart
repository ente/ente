import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/services/preference_service.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:ente_auth/ui/utils/website_icon_fit.dart';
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
  static const _maxFits = 200; // Match the Rust in-memory icon limit.
  final _fits = <String, _CachedIcon>{};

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
    _fits.clear();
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
    _fits.clear();
  }

  void clearCache() {
    _cache?.clearMemory();
    _fits.clear();
  }

  Uint8List? getCachedSync(String host) {
    final bytes = _cache?.getCached(host: host);
    final entry = _fits.remove(host);
    if (bytes == null) return null;

    // MemoryImage keys on byte identity. Rust returns a new copy on every read.
    final icon = entry != null && listEquals(entry.bytes, bytes)
        ? entry
        : _CachedIcon(bytes);
    _fits[host] = icon;
    if (_fits.length > _maxFits) _fits.remove(_fits.keys.first);
    return icon.bytes;
  }

  WebsiteIconFit? getCachedFit(String host, Uint8List bytes) {
    final icon = _fits[host];
    return identical(icon?.bytes, bytes) ? icon?.fit : null;
  }

  Future<WebsiteIconFit?> measureFit(String host, Uint8List bytes) {
    final icon = _fits[host];
    if (icon != null && identical(icon.bytes, bytes)) return icon.measurement;
    return _CachedIcon(bytes).measurement;
  }

  Future<void> discardInvalid(String host, Uint8List bytes) async {
    if (identical(_fits[host]?.bytes, bytes)) _fits.remove(host);
    await _cache?.discardInvalid(host: host, bytes: bytes);
  }

  Future<icons_api.IconFetchResult> fetchIcon(
    String host, {
    bool bypassBackoff = false,
  }) async {
    final cache = _cache;
    if (cache == null) {
      return const icons_api.IconFetchResult.unavailable();
    }
    final result = await cache.fetch(host: host, bypassBackoff: bypassBackoff);
    if (result case icons_api.IconFetchResult_Found(:final bytes)) {
      final cached = getCachedSync(host);
      if (cached != null && listEquals(cached, bytes)) {
        return icons_api.IconFetchResult.found(bytes: cached);
      }
    }
    return result;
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

class _CachedIcon {
  _CachedIcon(this.bytes);

  final Uint8List bytes;
  WebsiteIconFit? fit;
  late final Future<WebsiteIconFit?> measurement = _measure();

  Future<WebsiteIconFit?> _measure() async {
    try {
      return fit = await measureWebsiteIcon(bytes);
    } catch (e, s) {
      RemoteIconService._logger.warning('Failed to measure website icon', e, s);
      return null;
    }
  }
}
