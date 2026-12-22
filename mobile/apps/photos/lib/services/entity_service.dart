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

class EntityService {
  final _logger = Logger((EntityService).toString());
  final SharedPreferences _prefs;
  final Session Function() _session;
  final FilesDB _db;

  EntityService(this._prefs, {Session Function()? sessionProvider, FilesDB? db})
    : _session = sessionProvider ?? authenticatedSession,
      _db = db ?? FilesDB.instance {
    debugPrint("EntityService constructor");
  }

  String _getEntityKeyPrefix(EntityType type) {
    return "entity_key_" + type.name;
  }

  String _getEntityHeaderPrefix(EntityType type) {
    return "entity_key_header_" + type.name;
  }

  String _getEntityLastSyncTimePrefix(EntityType type) {
    return "entity_last_sync_time_" + type.name;
  }

  rust.WrappedKey? _cachedKey(EntityType type) {
    final encryptedKey = _prefs.getString(_getEntityKeyPrefix(type));
    final header = _prefs.getString(_getEntityHeaderPrefix(type));
    if (encryptedKey == null || header == null) {
      return null;
    }
    return rust.WrappedKey(encryptedKey: encryptedKey, header: header);
  }

  Future<void> _cacheKey(EntityType type, rust.WrappedKey wrapped) async {
    await _prefs.setString(_getEntityKeyPrefix(type), wrapped.encryptedKey);
    await _prefs.setString(_getEntityHeaderPrefix(type), wrapped.header);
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

  rust.WrappedKey? cachedEntityKey(EntityType type) => _cachedKey(type);

  Future<void> saveLocalEntity(
    LocalEntityData entity, {
    rust.WrappedKey? wrappedKey,
  }) async {
    if (wrappedKey != null) {
      await _cacheKey(entity.type, wrappedKey);
    }
    await _db.upsertEntities([entity]);
  }

  Future<LocalEntityData> addOrUpdate(
    EntityType type,
    Map<String, dynamic> jsonMap, {
    String? id,
    bool addWithCustomID = false,
    int? expectedUpdatedAt,
  }) async {
    final String plainText = jsonEncode(jsonMap);
    debugPrint(
      " ${id == null ? 'Adding' : 'Updating'} entity of type: " + type.name,
    );
    final cachedKey = _cachedKey(type);
    final saved = id == null || addWithCustomID
        ? await rust.create(
            session: _session(),
            entityType: _rustType(type),
            id: id,
            plaintext: plainText,
            cachedKey: cachedKey,
          )
        : await rust.update(
            session: _session(),
            entityType: _rustType(type),
            id: id,
            plaintext: plainText,
            expectedUpdatedAt: expectedUpdatedAt,
            cachedKey: cachedKey,
          );
    if (saved.wrappedKey case final wrapped?) {
      await _cacheKey(type, wrapped);
    }
    final localData = LocalEntityData(
      id: saved.entity.id,
      type: type,
      data: saved.entity.data,
      ownerID: saved.entity.userId,
      updatedAt: saved.entity.updatedAt,
    );

    await _db.upsertEntities([localData]);
    syncEntities().ignore();
    return localData;
  }

  Future<void> deleteEntry(String id) async {
    await rust.delete(session: _session(), id: id);
    await _db.deleteEntities([id]);
  }

  Future<void> syncEntities() async {
    try {
      await _remoteToLocalSync(EntityType.location);
      await _remoteToLocalSync(EntityType.cgroup);
      await _remoteToLocalSync(EntityType.smartAlbum);
    } catch (e) {
      _logger.severe("Failed to sync entities", e);
    }
  }

  Future<int> syncEntity(EntityType type) => _remoteToLocalSync(type);

  int lastSyncTime(EntityType type) {
    return _prefs.getInt(_getEntityLastSyncTimePrefix(type)) ?? 0;
  }

  Future<int> _remoteToLocalSync(EntityType type) async {
    var fetched = 0;
    while (true) {
      final int lastSyncTime =
          _prefs.getInt(_getEntityLastSyncTimePrefix(type)) ?? 0;
      final page = await rust.diff(
        session: _session(),
        entityType: _rustType(type),
        since: lastSyncTime,
        cachedKey: _cachedKey(type),
      );
      if (page.updated.isEmpty && page.deleted.isEmpty) {
        return fetched;
      }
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
        final entities = [
          for (final e in page.updated)
            LocalEntityData(
              id: e.id,
              type: type,
              data: e.data,
              ownerID: e.userId,
              updatedAt: e.updatedAt,
            ),
        ];
        await _db.upsertEntities(entities);
      }
      await _prefs.setInt(_getEntityLastSyncTimePrefix(type), page.cursor);
      fetched += page.updated.length;
      if (!page.hasMore) {
        return fetched;
      }
      _logger.info("Diff limit reached, pulling again");
    }
  }

  Future<Uint8List> getOrCreateEntityKey(EntityType type) async {
    try {
      final cached = _cachedKey(type);
      final resolved = await rust.getOrCreateKey(
        session: _session(),
        entityType: _rustType(type),
        cached: cached,
      );
      if (cached == null) {
        await _cacheKey(type, resolved.wrapped);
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
