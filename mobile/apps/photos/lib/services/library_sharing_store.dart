import 'package:flutter_rust_bridge/flutter_rust_bridge.dart' show Int64List;
import 'package:logging/logging.dart';
import 'package:photos/gateways/entity/models/type.dart';
import 'package:photos/models/collection/collection.dart';
import 'package:photos/models/local_entity_data.dart';
import 'package:photos/services/entity_service.dart';
import 'package:photos/src/rust/api/library_sharing_api.dart' as rust;

class LibrarySharingConfig {
  const LibrarySharingConfig({
    required this.recipientUserID,
    required this.enabled,
    required this.defaultRole,
    this.addedAutomatically = const {},
    this.unsharedBefore = const {},
    this.hidden = const {},
    this.updatedAt,
    this.base,
  });

  static const schemaVersion = 1;

  final int recipientUserID;
  final bool enabled;
  final CollectionParticipantRole defaultRole;
  final Set<int> addedAutomatically;
  final Set<int> unsharedBefore;
  final Set<int> hidden;
  final int? updatedAt;
  final LibrarySharingConfig? base;

  LibrarySharingConfig copyWith({
    bool? enabled,
    CollectionParticipantRole? defaultRole,
    Set<int>? addedAutomatically,
    Set<int>? unsharedBefore,
    Set<int>? hidden,
    int? updatedAt,
    LibrarySharingConfig? base,
  }) => LibrarySharingConfig(
    recipientUserID: recipientUserID,
    enabled: enabled ?? this.enabled,
    defaultRole: defaultRole ?? this.defaultRole,
    addedAutomatically: addedAutomatically ?? this.addedAutomatically,
    unsharedBefore: unsharedBefore ?? this.unsharedBefore,
    hidden: hidden ?? this.hidden,
    updatedAt: updatedAt ?? this.updatedAt,
    base: base ?? this.base,
  );

  LibrarySharingConfig _synced(int updatedAt) =>
      copyWith(updatedAt: updatedAt, base: this);
}

class LibrarySharingEntityStore {
  LibrarySharingEntityStore(this._entityService);

  static const _type = EntityType.libraryShare;

  final EntityService _entityService;
  final _logger = Logger('LibrarySharingEntityStore');

  Future<void> sync() async {
    await _entityService.syncEntity(_type);
  }

  Future<LibrarySharingConfig?> read(
    int ownerUserID,
    int recipientUserID,
  ) async {
    final id = rust.librarySharingEntityId(
      ownerUserId: ownerUserID,
      recipientUserId: recipientUserID,
    );
    final entity = await _entityService.getEntity(_type, id);
    return entity == null ? null : _decode(entity, ownerUserID);
  }

  Future<List<LibrarySharingConfig>> readAll(int ownerUserID) async {
    final configs = <LibrarySharingConfig>[];
    for (final entity in await _entityService.getEntities(_type)) {
      if (entity.ownerID != ownerUserID) {
        continue;
      }
      try {
        configs.add(_decode(entity, ownerUserID));
      } catch (error, stackTrace) {
        _logger.warning(
          'Ignoring invalid library sharing entity ${entity.id}',
          error,
          stackTrace,
        );
      }
    }
    return configs;
  }

  Future<LibrarySharingConfig> write(
    int ownerUserID,
    LibrarySharingConfig config,
  ) async {
    final id = rust.librarySharingEntityId(
      ownerUserId: ownerUserID,
      recipientUserId: config.recipientUserID,
    );
    final written = await rust.writeLibrarySharingConfig(
      session: _entityService.session(),
      desired: _toRust(config),
      base: config.updatedAt == null
          ? null
          : rust.StoredLibrarySharingConfig(
              id: id,
              userId: ownerUserID,
              config: _toRust(config.base ?? config),
              updatedAt: config.updatedAt!,
            ),
      cachedKey: _entityService.cachedEntityKey(_type),
    );
    await _entityService.saveLocalEntity(
      LocalEntityData(
        id: written.stored.id,
        type: _type,
        data: written.data,
        ownerID: written.stored.userId,
        updatedAt: written.stored.updatedAt,
      ),
      wrappedKey: written.wrappedKey,
    );
    return _fromRust(written.stored.config)._synced(written.stored.updatedAt);
  }

  LibrarySharingConfig _decode(LocalEntityData entity, int ownerUserID) {
    final stored = rust.decodeLibrarySharingConfig(
      ownerUserId: ownerUserID,
      id: entity.id,
      entityOwnerId: entity.ownerID,
      data: entity.data,
      updatedAt: entity.updatedAt,
    );
    return _fromRust(stored.config)._synced(stored.updatedAt);
  }
}

rust.LibrarySharingConfigData _toRust(LibrarySharingConfig config) =>
    rust.LibrarySharingConfigData(
      recipientUserId: config.recipientUserID,
      enabled: config.enabled,
      defaultRole: switch (config.defaultRole) {
        CollectionParticipantRole.collaborator => rust.Role.collaborator,
        CollectionParticipantRole.admin => rust.Role.admin,
        _ => rust.Role.viewer,
      },
      addedAutomatically: Int64List.fromList(
        config.addedAutomatically.toList(),
      ),
      unsharedBefore: Int64List.fromList(config.unsharedBefore.toList()),
      hidden: Int64List.fromList(config.hidden.toList()),
    );

LibrarySharingConfig _fromRust(rust.LibrarySharingConfigData config) =>
    LibrarySharingConfig(
      recipientUserID: config.recipientUserId,
      enabled: config.enabled,
      defaultRole: switch (config.defaultRole) {
        rust.Role.collaborator => CollectionParticipantRole.collaborator,
        rust.Role.admin => CollectionParticipantRole.admin,
        rust.Role.viewer => CollectionParticipantRole.viewer,
      },
      addedAutomatically: config.addedAutomatically.inner.toSet(),
      unsharedBefore: config.unsharedBefore.inner.toSet(),
      hidden: config.hidden.inner.toSet(),
    );
