import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/widgets.dart';

import '../database/database_service.dart';
import '../repositories/vault_repository.dart';
import 'vault_lock_controller.dart';

enum EntrySyncStatus {
  pending,
  syncing,
  synced,
  conflict,
  unavailable,
  denied,
  revoked
}

/// Runs only for the active, unlocked vault. SQLite owns the durable queue.
class EntrySyncService with WidgetsBindingObserver {
  EntrySyncService(this.vaultId, this.uid);

  final String vaultId;
  final String uid;
  final status = ValueNotifier(EntrySyncStatus.pending);
  static final changes = ValueNotifier<String?>(null);
  static final localChanges = ValueNotifier<Object?>(null);
  final _db = DatabaseService.instance;
  Timer? _timer;
  bool _running = false;
  bool _closed = false;
  Timer? _debounce;
  bool get _active =>
      !_closed &&
      FirebaseAuth.instance.currentUser?.uid == uid &&
      VaultLockController.instance.state.value == VaultLockState.unlocked;

  void start() {
    VaultLockController.instance.state.addListener(_onLockChanged);
    WidgetsBinding.instance.addObserver(this);
    localChanges.addListener(_onLocalChanged);
    _timer =
        Timer.periodic(const Duration(seconds: 15), (_) => unawaited(sync()));
    unawaited(sync());
  }

  void _onLockChanged() => unawaited(sync());

  void _onLocalChanged() {
    if (!_active || localChanges.value != vaultId) return;
    _setStatus(EntrySyncStatus.pending);
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () => unawaited(sync()));
  }

  static void notifyLocalChange(String vaultId) {
    localChanges.value = null;
    localChanges.value = vaultId;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(sync());
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
    _debounce?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    localChanges.removeListener(_onLocalChanged);
    VaultLockController.instance.state.removeListener(_onLockChanged);
    status.dispose();
  }

  void _setStatus(EntrySyncStatus value) {
    if (_active) status.value = value;
  }

  Future<void> sync() async {
    if (!_active || _running) return;
    _running = true;
    try {
      final firestore = FirebaseFirestore.instance;
      final vault = firestore.collection('vaults').doc(vaultId);
      final records = vault.collection('entries');
      final pending = await _db.pending(uid, vaultId);
      if (!_active) return;
      if (pending.isNotEmpty) _setStatus(EntrySyncStatus.syncing);
      final conflicts = <String>{};
      for (final operation in pending) {
        if (!_active) return;
        final id = operation['syncId'] as String;
        if (conflicts.contains(id)) continue;
        final ref = records.doc(id);
        final operationId = operation['operationId'] as String;
        final base = operation['baseRevision'] as int;
        final payload = operation['payload'] as String?;
        final decoded = payload == null ? null : jsonDecode(payload) as Map;
        if (decoded?['category'] == 'Documents') {
          await _db.acknowledge(operationId);
          continue;
        }
        final accepted = await firestore.runTransaction<bool>((txn) async {
          final current = (await txn.get(ref)).data();
          if (!_active) return false;
          final existingEntry = current?['entry'];
          if (existingEntry is Map &&
              existingEntry['category'] == 'Documents') {
            return true;
          }
          if (current?['operationId'] == operationId) return true;
          if ((current?['revision'] ?? 0) != base ||
              current?['deleted'] == true) {
            return false;
          }
          txn.set(ref, {
            'revision': base + 1,
            'operationId': operationId,
            'updatedByUid': uid,
            'deleted': payload == null,
            if (decoded != null) 'entry': decoded,
          });
          return true;
        });
        if (accepted) {
          await _db.acknowledge(operationId);
        } else {
          conflicts.add(id);
        }
      }
      if (!_active) return;
      final snapshot =
          await records.get(const GetOptions(source: Source.server));
      var changed = false;
      bool? canRemoveLegacyDocuments;
      for (final document in snapshot.docs) {
        if (!_active) return;
        final record = document.data();
        final raw = record['entry'];
        if (raw is Map && raw['category'] == 'Documents') {
          canRemoveLegacyDocuments ??=
              (await vault.get(const GetOptions(source: Source.server)))
                      .data()?['ownerUid'] ==
                  uid;
          if (canRemoveLegacyDocuments && _active) {
            await firestore.runTransaction((txn) async {
              final legacy = (await txn.get(document.reference)).data();
              final entry = legacy?['entry'];
              if (!_active ||
                  entry is! Map ||
                  entry['category'] != 'Documents') {
                return;
              }
              txn.set(document.reference, {
                'revision': (legacy!['revision'] as int) + 1,
                'operationId': 'phase15-local-documents',
                'updatedByUid': uid,
                'deleted': true,
              });
            });
          }
          continue;
        }
        final payload = record['deleted'] == true || raw is! Map
            ? null
            : <String, Object?>{
                for (final key in [
                  'category',
                  'owner',
                  'createdAt',
                  'updatedAt'
                ])
                  key: raw[key],
                'data': jsonEncode(raw['data']),
              };
        changed = await _db.applyRemote(
              uid,
              vaultId,
              document.id,
              record['revision'] as int,
              payload,
            ) ||
            changed;
      }
      if (!_active) return;
      if (changed) {
        changes.value = null;
        changes.value = vaultId;
      }
      final remaining = await _db.pending(uid, vaultId);
      _setStatus(conflicts.isNotEmpty
          ? EntrySyncStatus.conflict
          : remaining.isEmpty
              ? EntrySyncStatus.synced
              : EntrySyncStatus.pending);
    } on FirebaseException catch (error) {
      if (error.code == 'permission-denied' && _active) {
        final firestore = FirebaseFirestore.instance;
        final vault = firestore.collection('vaults').doc(vaultId);
        try {
          final membership = await vault
              .collection('members')
              .doc(uid)
              .get(const GetOptions(source: Source.server));
          if (!membership.exists) {
            await VaultRepository().forgetVerifiedVaults(uid);
            _setStatus(EntrySyncStatus.revoked);
            return;
          }
        } on FirebaseException catch (membershipError) {
          if (membershipError.code == 'permission-denied') {
            await VaultRepository().forgetVerifiedVaults(uid);
            _setStatus(EntrySyncStatus.revoked);
            return;
          }
        }
      }
      _setStatus(error.code == 'permission-denied'
          ? EntrySyncStatus.denied
          : EntrySyncStatus.unavailable);
    } catch (_) {
      _setStatus(EntrySyncStatus.unavailable);
    } finally {
      _running = false;
    }
  }
}
