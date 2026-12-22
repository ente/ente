import 'dart:math';
import 'dart:typed_data';

import 'package:ente_contacts/contacts_api.dart';
import 'package:ente_contacts/src/db/contacts_database.dart';
import 'package:ente_frb/contacts.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

class ContactsService {
  static const _syncLimit = 5000;

  ContactsService({
    required SharedPreferences preferences,
    required ContactsApi api,
    ContactsDatabase? database,
  }) : _preferences = preferences,
       _database = database ?? ContactsDatabase(),
       _api = api;

  final SharedPreferences _preferences;
  final ContactsDatabase _database;
  final ContactsApi _api;
  final Logger _logger = Logger('ContactsService');

  WrappedRootContactKey? _wrappedRootContactKey;
  int? _userId;

  Future<void> open({required int userId}) async {
    _wrappedRootContactKey = _cachedWrappedRootContactKey(userId);
    _userId = userId;
    await _database.configure(userId: userId);
    _logger.info('Opened contacts store for user $userId');
  }

  Future<List<ContactRecord>> sync() async {
    _requireOpen();
    var sinceTime = await _database.getLastSyncedUpdatedAt();
    final synced = <ContactRecord>[];
    final syncedIds = <String>{};
    while (true) {
      final output = await _api.getDiff(
        wrappedRootContactKey: _wrappedRootContactKey,
        sinceTime: sinceTime,
        limit: _syncLimit,
      );
      await _saveWrappedRootContactKey(output.wrappedRootContactKey);
      final diff = output.records;
      if (diff.isEmpty) {
        break;
      }
      await _database.upsertContacts(diff);
      final maxUpdatedAt = diff.map((e) => e.updatedAt).reduce(max);
      if (maxUpdatedAt <= sinceTime) {
        throw StateError(
          'Contacts sync cursor did not advance past $sinceTime',
        );
      }
      sinceTime = maxUpdatedAt;
      await _database.setLastSyncedUpdatedAt(sinceTime);
      for (final contact in diff) {
        if (syncedIds.add(contact.id)) {
          synced.add(contact);
        }
      }
      if (diff.length < _syncLimit) {
        break;
      }
    }
    await _database.deleteUnreferencedCachedAttachments();
    return synced;
  }

  Future<List<ContactRecord>> getContacts({bool includeDeleted = false}) {
    return _database.getContacts(includeDeleted: includeDeleted);
  }

  Future<ContactRecord?> getContact(String contactId) {
    return _database.getContact(contactId);
  }

  Future<ContactRecord?> getContactByUserId(
    int contactUserId, {
    bool includeDeleted = false,
  }) {
    return _database.getContactByUserId(
      contactUserId,
      includeDeleted: includeDeleted,
    );
  }

  Future<ContactRecord> createContact(ContactData data) async {
    _requireOpen();
    final output = await _api.createContact(
      wrappedRootContactKey: _wrappedRootContactKey,
      data: data,
    );
    await _saveWrappedRootContactKey(output.wrappedRootContactKey);
    final created = output.record;
    await _database.upsertContacts([created]);
    return created;
  }

  Future<ContactRecord> updateContact(
    String contactId,
    ContactData data,
  ) async {
    _requireOpen();
    final output = await _api.updateContact(
      wrappedRootContactKey: _wrappedRootContactKey,
      contactId: contactId,
      data: data,
    );
    await _saveWrappedRootContactKey(output.wrappedRootContactKey);
    final updated = output.record;
    await _database.upsertContacts([updated]);
    return updated;
  }

  Future<void> deleteContact(String contactId) async {
    _requireOpen();
    await _api.deleteContact(contactId: contactId);
    final output = await _api.getDiff(
      wrappedRootContactKey: _wrappedRootContactKey,
      sinceTime: 0,
      limit: _syncLimit,
    );
    await _saveWrappedRootContactKey(output.wrappedRootContactKey);
    final deleted = output.records;
    final matching = deleted
        .where((element) => element.id == contactId)
        .toList();
    if (matching.isNotEmpty) {
      await _database.upsertContacts([matching.first]);
    } else {
      await sync();
    }
  }

  Future<ContactRecord> setProfilePicture(String contactId, Uint8List bytes) {
    return _setAttachment(contactId, AttachmentType.profilePicture, bytes);
  }

  Future<Uint8List> getProfilePicture(String contactId) {
    return _getProfilePicture(contactId);
  }

  Future<ContactRecord> deleteProfilePicture(String contactId) {
    return _deleteAttachment(contactId, AttachmentType.profilePicture);
  }

  Future<ContactRecord> _setAttachment(
    String contactId,
    AttachmentType attachmentType,
    Uint8List bytes,
  ) async {
    final previousAttachmentId = (await _database.getContact(
      contactId,
    ))?.profilePictureAttachmentId;
    _requireOpen();
    final output = await _api.setAttachment(
      wrappedRootContactKey: _wrappedRootContactKey,
      contactId: contactId,
      attachmentType: attachmentType,
      attachmentBytes: bytes,
    );
    await _saveWrappedRootContactKey(output.wrappedRootContactKey);
    final updated = output.record;
    await _database.upsertContacts([updated]);
    final nextAttachmentId = updated.profilePictureAttachmentId;
    if (nextAttachmentId != null) {
      await _database.upsertCachedAttachment(nextAttachmentId, bytes);
    }
    if (previousAttachmentId != null &&
        previousAttachmentId != nextAttachmentId) {
      await _database.deleteCachedAttachment(previousAttachmentId);
    }
    return updated;
  }

  Future<Uint8List> _getProfilePicture(String contactId) async {
    final contact = await _database.getContact(contactId);
    final attachmentId = contact?.profilePictureAttachmentId;
    if (attachmentId == null) {
      throw StateError('Contact $contactId does not have a profile picture');
    }
    final cached = await _database.getCachedAttachment(attachmentId);
    if (cached != null) {
      return cached;
    }
    _requireOpen();
    final output = await _api.getProfilePicture(
      wrappedRootContactKey: _wrappedRootContactKey,
      contactId: contactId,
    );
    await _saveWrappedRootContactKey(output.wrappedRootContactKey);
    final bytes = output.bytes;
    await _database.upsertCachedAttachment(attachmentId, bytes);
    return bytes;
  }

  Future<ContactRecord> _deleteAttachment(
    String contactId,
    AttachmentType attachmentType,
  ) async {
    final previousAttachmentId = (await _database.getContact(
      contactId,
    ))?.profilePictureAttachmentId;
    _requireOpen();
    final output = await _api.deleteAttachment(
      wrappedRootContactKey: _wrappedRootContactKey,
      contactId: contactId,
      attachmentType: attachmentType,
    );
    await _saveWrappedRootContactKey(output.wrappedRootContactKey);
    final updated = output.record;
    await _database.upsertContacts([updated]);
    if (previousAttachmentId != null) {
      await _database.deleteCachedAttachment(previousAttachmentId);
    }
    return updated;
  }

  Future<void> resetLocalState() async {
    await _database.resetState();
  }

  Future<void> close() async {
    _userId = null;
    _wrappedRootContactKey = null;
    await _database.close();
  }

  void _requireOpen() {
    if (_userId == null) {
      throw StateError('ContactsService.open(...) must be called before use');
    }
  }

  WrappedRootContactKey? _cachedWrappedRootContactKey(int userId) {
    final encryptedKey = _preferences.getString(_entityKeyPref(userId));
    final header = _preferences.getString(_entityHeaderPref(userId));
    if (encryptedKey == null || header == null) {
      return null;
    }
    return WrappedRootContactKey(encryptedKey: encryptedKey, header: header);
  }

  Future<void> _saveWrappedRootContactKey(WrappedRootContactKey? key) async {
    final userId = _userId;
    if (userId == null || key == null) return;

    _wrappedRootContactKey = key;
    await _preferences.setString(_entityKeyPref(userId), key.encryptedKey);
    await _preferences.setString(_entityHeaderPref(userId), key.header);
  }

  String _entityKeyPref(int userId) => 'entity_key_contact_$userId';

  String _entityHeaderPref(int userId) => 'entity_key_header_contact_$userId';
}
