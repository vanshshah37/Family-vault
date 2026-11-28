import 'dart:convert';
import 'package:file_selector/file_selector.dart' show XFile;

import 'package:firebase_auth/firebase_auth.dart';

import '../database/database_service.dart';
import '../models/entry.dart';
import '../services/entry_sync_service.dart';
import '../services/local_attachment_store.dart';
import '../utils/credential_fields.dart';
import '../utils/member_display_name.dart';

/// Persistence boundary for local Entries.
///
/// Every repository instance is bound to exactly one Firestore vault ID.
/// SQLite remains local-only, but each row is now tagged with that vault ID
/// so switching vaults cannot expose or modify another vault's entries.
class EntryRepository {
  EntryRepository({
    required this.vaultId,
    DatabaseService? databaseService,
  }) : _databaseService = databaseService ?? DatabaseService.instance;

  final String vaultId;
  final DatabaseService _databaseService;
  String? get _uid => FirebaseAuth.instance.currentUser?.uid;

  Future<void> shareEntry(int id) async {
    final uid = _uid;
    if (uid == null) throw StateError('Sign in to share an entry.');
    await _databaseService.shareEntry(id, vaultId, uid);
    EntrySyncService.notifyLocalChange(vaultId);
  }

  /// Saves a new Entry into this repository's vault.
  Future<int> saveEntry(Entry entry, {XFile? attachment}) async {
    _assertEntryBelongsToVault(entry);
    final stamped = _stampUpdatedBy(entry);
    final uid = _uid;
    const store = LocalAttachmentStore();
    int? attachmentId;
    final int id;
    try {
      id = await _databaseService.insertEntry(
        stamped.toMap(),
        uid: uid,
        saveAttachment: attachment == null || uid == null
            ? null
            : (id) async {
                attachmentId = id;
                await store.save(attachment, uid, vaultId, id);
              },
      );
    } catch (_) {
      if (attachmentId case final id?) {
        await store.remove(uid!, vaultId, id);
      }
      rethrow;
    }
    EntrySyncService.notifyLocalChange(vaultId);
    return id;
  }

  /// Loads only entries belonging to this repository's vault.
  ///
  /// Rows created before vault-scoped storage were introduced have a null
  /// vaultId after the SQLite migration. On the first vault load, those
  /// legacy rows are assigned to that vault exactly once instead of being
  /// duplicated into every vault.
  Future<List<Entry>> loadEntries() async {
    await _databaseService.assignLegacyEntriesToVault(vaultId);
    final rows = await _databaseService.queryEntries(vaultId, uid: _uid);
    return rows.map(Entry.fromMap).toList();
  }

  /// Updates an existing entry, but only if it belongs to this vault.
  Future<void> updateEntry(Entry entry) async {
    _assertEntryBelongsToVault(entry);

    final uid = _uid;
    final previous = await _findById(entry.id);
    final withMetadata = _applyPasswordHistoryAndStamp(entry, previous);
    final updatedRows = await _databaseService.updateEntry(
      entry.id!,
      vaultId,
      withMetadata.toMap(),
      uid: uid,
      expectedRevision: entry.revision,
    );

    if (updatedRows != 1) {
      throw StateError('Entry does not belong to the selected vault.');
    }
    EntrySyncService.notifyLocalChange(vaultId);
  }

  /// Permanently deletes an entry, but only if it belongs to this vault.
  Future<void> deleteEntry(int id) async {
    final deletedRows =
        await _databaseService.deleteEntry(id, vaultId, uid: _uid);
    if (deletedRows != 1) {
      throw StateError('Entry does not belong to the selected vault.');
    }
    EntrySyncService.notifyLocalChange(vaultId);
  }

  Future<List<({Entry entry, DateTime trashedAt})>> loadTrash() async {
    final uid = _uid;
    if (uid == null) return [];
    final rows =
        await _databaseService.queryTrash(vaultId, uid, expired: false);
    return [
      for (final row in rows)
        (
          entry: Entry.fromMap(row),
          trashedAt:
              DateTime.fromMillisecondsSinceEpoch(row['trashedAt'] as int)
        ),
    ];
  }

  Future<void> restoreEntry(int id) async {
    final uid = _uid;
    if (uid == null) throw StateError('Sign in to restore an entry.');
    await _databaseService.restoreEntry(id, vaultId, uid);
    EntrySyncService.notifyLocalChange(vaultId);
    EntrySyncService.notifyEntriesChanged(vaultId);
  }

  Future<void> purgeExpiredLocalTrash() async {
    final uid = _uid;
    if (uid == null) return;
    final expired =
        await _databaseService.queryTrash(vaultId, uid, expired: true);
    for (final row in expired) {
      if (_uid != uid) return;
      final id = row['id'] as int;
      if (row['category'] == 'Documents') {
        await const LocalAttachmentStore().remove(uid, vaultId, id);
      } else if (row['syncId'] != null) {
        continue;
      }
      await _databaseService.purgeExpiredLocalEntry(id, vaultId, uid);
    }
  }

  Future<Entry?> _findById(int? id) async {
    if (id == null) return null;

    final all = await loadEntries();
    for (final entry in all) {
      if (entry.id == id) return entry;
    }
    return null;
  }

  void _assertEntryBelongsToVault(Entry entry) {
    if (entry.vaultId != vaultId) {
      throw StateError('Entry belongs to a different vault.');
    }
  }

  Entry _stampUpdatedBy(Entry entry) {
    final values = _safeDecodeData(entry.data);
    values[CredentialFields.updatedByKey] = _currentUserDisplayName();
    return entry.copyWith(data: jsonEncode(values));
  }

  Entry _applyPasswordHistoryAndStamp(
    Entry newEntry,
    Entry? previousEntry,
  ) {
    final newValues = _safeDecodeData(newEntry.data);
    final previousValues = previousEntry != null
        ? _safeDecodeData(previousEntry.data)
        : const <String, String>{};

    final passwordLabel =
        CredentialFields.passwordField(newEntry.category)?.label;

    if (passwordLabel != null) {
      final oldPassword = previousValues[passwordLabel];
      final newPassword = newValues[passwordLabel];

      if (oldPassword != null &&
          oldPassword.isNotEmpty &&
          oldPassword != newPassword) {
        newValues[CredentialFields.previousPasswordKey] = oldPassword;
      } else if (previousValues
          .containsKey(CredentialFields.previousPasswordKey)) {
        newValues[CredentialFields.previousPasswordKey] =
            previousValues[CredentialFields.previousPasswordKey]!;
      }
    }

    newValues[CredentialFields.updatedByKey] = _currentUserDisplayName();
    return newEntry.copyWith(data: jsonEncode(newValues));
  }

  String _currentUserDisplayName() {
    return memberDisplayName(FirebaseAuth.instance.currentUser?.displayName);
  }

  Map<String, String> _safeDecodeData(String data) {
    try {
      final decoded = jsonDecode(data);
      if (decoded is Map<String, dynamic>) {
        return decoded.map((key, value) => MapEntry(key, value.toString()));
      }
      return <String, String>{};
    } catch (_) {
      return <String, String>{};
    }
  }
}
