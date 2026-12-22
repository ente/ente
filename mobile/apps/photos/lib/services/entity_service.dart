import 'dart:async';
import 'dart:convert';

import "package:crypto/crypto.dart";
import 'package:ente_frb/session.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import "package:photos/db/entities_db.dart";
import "package:photos/db/files_db.dart";
import "package:photos/gateways/entity/models/type.dart";
import "package:photos/models/local_entity_data.dart";
import "package:photos/services/authenticated_session.dart";
import "package:photos/src/rust/api/user_entity_api.dart" as rust;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

class EntityService {
  final _logger = Logger((EntityService).toString());
  final SharedPreferences _prefs;
  final Session Function() _session;
  final FilesDB _db;
  final _localWrites = Lock();

  EntityService(this._prefs, {Session Function()? sessionProvider, FilesDB? db})
    : _session = sessionProvider ?? authenticatedSession,
      _db = db ?? FilesDB.instance;

  String _keyPref(EntityType type) => 'entity_key_${type.name}';

  String _headerPref(EntityType type) => 'entity_key_header_${type.name}';

  String _cursorPref(EntityType type) => 'entity_last_sync_time_${type.name}';

  rust.WrappedKey? cachedKey(EntityType type) {
    final encryptedKey = _prefs.getString(_keyPref(type));
    final header = _prefs.getString(_headerPref(type));
    if (encryptedKey == null || header == null) {
      return null;
    }
    return rust.WrappedKey(encryptedKey: encryptedKey, header: header);
  }

  Future<void> _cacheKey(EntityType type, rust.WrappedKey wrapped) async {
    await _prefs.setString(_keyPref(type), wrapped.encryptedKey);
    await _prefs.setString(_headerPref(type), wrapped.header);
  }

  rust.EntityType _rustType(EntityType type) => switch (type) {
    EntityType.location => rust.EntityType.location,
    EntityType.cgroup => rust.EntityType.cGroup,
    EntityType.smartAlbum => rust.EntityType.smartAlbum,
    EntityType.memory => rust.EntityType.memory,
    EntityType.libraryShare => rust.EntityType.libraryShare,
    EntityType.unknown => throw ArgumentError('Unsupported entity type: $type'),
  };

  Future<List<LocalEntityData>> getCertainEntities(
    EntityType type,
    List<String> ids,
  ) async {
    return await _db.getCertainEntities(type, ids);
  }

  Future<List<LocalEntityData>> getEntities(EntityType type) async {
    return await _db.getEntities(type);
  }

  Future<LocalEntityData?> getEntity(EntityType type, String id) async {
    return await _db.getEntity(type, id);
  }

  Session session() => _session();

  Future<void> waitForPendingWrites() => _localWrites.synchronized(() {});

  void _requireCurrent(Session session) {
    if (!identical(loginIdentity(session), loginIdentity(_session()))) {
      throw StateError('The active account changed during an entity operation');
    }
  }

  Future<void> _persist(Session session, Future<void> Function() write) =>
      _localWrites.synchronized(() {
        _requireCurrent(session);
        return write();
      });

  LocalEntityData _localEntity(EntityType type, rust.Entity entity) =>
      LocalEntityData(
        id: entity.id,
        type: type,
        data: entity.data,
        ownerID: entity.userId,
        updatedAt: entity.updatedAt,
      );

  Future<LocalEntityData> saveLocalEntity(
    Session session,
    EntityType type,
    rust.SavedEntity saved,
  ) async {
    final entity = _localEntity(type, saved.entity);
    await _persist(session, () async {
      if (saved.wrappedKey case final wrapped?) {
        await _cacheKey(type, wrapped);
      }
      await _db.upsertEntities([entity]);
    });
    return entity;
  }

  Future<LocalEntityData> addOrUpdate(
    EntityType type,
    Map<String, dynamic> jsonMap, {
    String? id,
    bool addWithCustomID = false,
  }) async {
    final String plainText = jsonEncode(jsonMap);
    final session = _session();
    final saved = id == null || addWithCustomID
        ? await rust.create(
            session: session,
            entityType: _rustType(type),
            id: id,
            plaintext: plainText,
            cachedKey: cachedKey(type),
          )
        : await rust.update(
            session: session,
            entityType: _rustType(type),
            id: id,
            plaintext: plainText,
            cachedKey: cachedKey(type),
          );
    final localData = await saveLocalEntity(session, type, saved);
    syncEntities().ignore();
    return localData;
  }

  Future<void> deleteEntry(String id) async {
    final session = _session();
    await rust.delete(session: session, id: id);
    await _persist(session, () => _db.deleteEntities([id]));
  }

  Future<void> syncEntities() async {
    try {
      final session = _session();
      await _remoteToLocalSync(session, EntityType.location);
      await _remoteToLocalSync(session, EntityType.cgroup);
      await _remoteToLocalSync(session, EntityType.smartAlbum);
    } catch (e) {
      _logger.severe("Failed to sync entities", e);
    }
  }

  Future<int> syncEntity(EntityType type) =>
      _remoteToLocalSync(_session(), type);

  int lastSyncTime(EntityType type) {
    return _prefs.getInt(_cursorPref(type)) ?? 0;
  }

  Future<int> _remoteToLocalSync(Session session, EntityType type) async {
    var fetched = 0;
    while (true) {
      final page = await rust.diff(
        session: session,
        entityType: _rustType(type),
        since: lastSyncTime(type),
        cachedKey: cachedKey(type),
      );
      if (page.updated.isEmpty && page.deleted.isEmpty) {
        _requireCurrent(session);
        return fetched;
      }
      await _persist(session, () async {
        if (page.wrappedKey case final wrapped?) {
          await _cacheKey(type, wrapped);
        }
        final total = page.updated.length + page.deleted.length;
        _logger.info("$total entries of type $type fetched");
        if (page.deleted.isNotEmpty) {
          _logger.info("${page.deleted.length} entries of type $type deleted");
          await _db.deleteEntities(page.deleted);
        }
        if (page.updated.isNotEmpty) {
          await _db.upsertEntities([
            for (final entity in page.updated) _localEntity(type, entity),
          ]);
        }
        await _prefs.setInt(_cursorPref(type), page.cursor);
      });
      fetched += page.updated.length;
      if (!page.hasMore) {
        return fetched;
      }
      _logger.info("Diff limit reached, pulling again");
    }
  }

  Future<Uint8List> getOrCreateEntityKey(EntityType type) async {
    try {
      final session = _session();
      final cached = cachedKey(type);
      final resolved = await rust.getOrCreateKey(
        session: session,
        entityType: _rustType(type),
        cached: cached,
      );
      if (cached == null) {
        await _persist(session, () => _cacheKey(type, resolved.wrapped));
      } else {
        _requireCurrent(session);
      }
      return Uint8List.fromList(resolved.key);
    } catch (e, s) {
      _logger.severe("Failed to getOrCreateKey for type $type", e, s);
      rethrow;
    }
  }

  Future<String?> getPreHashForEntities(
    EntityType type,
    List<String> ids,
  ) async {
    return await _db.getPreHashForEntities(type, ids);
  }

  Future<String> getHashForIds(List<String> personIds) async {
    final preHash = await getPreHashForEntities(EntityType.cgroup, personIds);

    if (preHash == null) {
      return "";
    }

    final hash = md5.convert(utf8.encode(preHash)).toString().substring(0, 10);
    return hash;
  }

  Future<Map<String, int>> getUpdatedAts(
    EntityType type,
    List<String> personIds,
  ) async {
    return await _db.getUpdatedAts(type, personIds);
  }
}
