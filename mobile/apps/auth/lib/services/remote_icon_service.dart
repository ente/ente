import 'dart:async';
import 'dart:io';

import 'package:ente_auth/core/configuration.dart';
import 'package:ente_auth/src/rust/api/icons_api.dart' as icons_api;
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

const String kRemoteIconEndpoint = String.fromEnvironment(
  'ENTE_ICON_ENDPOINT',
  defaultValue: 'https://icons.ente-dev.com',
);

String? extractRemoteIconHost(String raw) =>
    icons_api.extractIconHost(raw: raw);

class RemoteIconService {
  RemoteIconService._();

  static final RemoteIconService instance = RemoteIconService._();

  icons_api.RemoteIconCache? _cache;
  Future<icons_api.RemoteIconCache?>? _cacheInit;
  int _generation = 0;

  Future<Directory> Function()? _cacheDirProvider;
  Future<Uint8List?> Function()? _cacheKeyProvider;
  Future<void> Function()? _cacheKeyDeleter;
  String _endpoint = kRemoteIconEndpoint;

  @visibleForTesting
  void configureForTesting({
    Future<Directory> Function()? cacheDirProvider,
    Future<Uint8List?> Function()? cacheKeyProvider,
    Future<void> Function()? cacheKeyDeleter,
    String? endpoint,
  }) {
    clearCache();
    _generation++;
    _cache = null;
    _cacheInit = null;
    _cacheDirProvider = cacheDirProvider;
    _cacheKeyProvider = cacheKeyProvider;
    _cacheKeyDeleter = cacheKeyDeleter;
    _endpoint = endpoint ?? kRemoteIconEndpoint;
  }

  void clearCache() {
    _cache?.clearMemory();
  }

  Future<void> clearAllCache({bool clearKey = false}) async {
    _generation++;
    final cache = _cache;
    _cache = null;
    _cacheInit = null;
    if (cache != null) {
      cache.clearAll();
    } else {
      try {
        final dir = await _cacheDirectory();
        if (dir != null) {
          icons_api.clearRemoteIconCacheDir(cacheDir: dir.path);
        }
      } catch (_) {}
    }
    if (clearKey) {
      try {
        await (_cacheKeyDeleter?.call() ??
            Configuration.instance.clearRemoteIconCacheKey());
      } catch (_) {}
    }
  }

  Uint8List? getCachedSync(String host) => _cache?.getCached(host: host);

  bool isKnownMissing(String host) =>
      _cache?.isKnownMissing(host: host) ?? false;

  Future<Uint8List?> fetchIcon(String host) async {
    if (extractRemoteIconHost(host) == null) return null;
    final generation = _generation;
    final cache = await _ensureCache(generation);
    if (cache == null || _generation != generation) return null;
    return cache.fetch(host: host);
  }

  Future<icons_api.RemoteIconCache?> _ensureCache(int generation) {
    if (_generation != generation) {
      return Future<icons_api.RemoteIconCache?>.value();
    }
    final existing = _cache;
    if (existing != null) {
      return Future<icons_api.RemoteIconCache?>.value(existing);
    }

    final inFlight = _cacheInit;
    if (inFlight != null) return inFlight;

    late final Future<icons_api.RemoteIconCache?> created;
    created = () async {
      try {
        final dir = await _cacheDirectory();
        if (_generation != generation) return null;
        final key = await _getCacheKey();
        if (_generation != generation) return null;
        final cache = icons_api.createRemoteIconCache(
          endpoint: _endpoint,
          cacheDir: dir?.path,
          cacheKey: key,
        );
        if (_generation != generation) return null;
        if (identical(_cacheInit, created)) {
          _cache = cache;
        }
        return cache;
      } finally {
        if (identical(_cacheInit, created)) {
          _cacheInit = null;
        }
      }
    }();
    _cacheInit = created;
    return created;
  }

  Future<Directory?> _cacheDirectory() async {
    try {
      final baseDir =
          await (_cacheDirProvider?.call() ?? getApplicationCacheDirectory());
      return Directory('${baseDir.path}${Platform.pathSeparator}remote_icons');
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> _getCacheKey() async {
    try {
      final key =
          await (_cacheKeyProvider?.call() ??
              Configuration.instance.getOrCreateRemoteIconCacheKey());
      if (key == null || key.length != 32) {
        return null;
      }
      return key;
    } catch (_) {
      return null;
    }
  }
}
