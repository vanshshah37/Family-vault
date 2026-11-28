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
  Timer? _retry;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _subscription;
  Future<void> _incoming = Future.value();
  int _watchEpoch = 0;
  bool _startingWatch = false;
  bool _serverReady = false;
  bool _hasConflict = false;
  DateTime? _lastTrashCleanup;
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
    unawaited(sync());
  }

  void _onLockChanged() {
    if (_active) {
      unawaited(sync());
    } else {
      _stopWatch();
      _retry?.cancel();
      _debounce?.cancel();
    }
  }

  void _stopWatch() {
    _watchEpoch++;
    _startingWatch = false;
    _serverReady = false;
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  void _scheduleRetry() {
    if (!_active || _retry?.isActive == true) return;
    _retry = Timer(const Duration(seconds: 30), () => unawaited(sync()));
  }

  Future<void> syncNow() async {
    if (!_active) return;
    _stopWatch();
    await sync();
    try {
      if (_active) await _ensureWatch();
    } catch (error) {
      await _reportFailure(error);
    }
  }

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

  static void notifyEntriesChanged(String vaultId) {
    changes.value = null;
    changes.value = vaultId;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(sync());
  }

  void dispose() {
    _closed = true;
    _retry?.cancel();
    _stopWatch();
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
      await _ensureWatch();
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
        final trash = operation['trash'] == 1;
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
          if ((current?['revision'] ?? 0) != base) {
            return false;
          }
          if (current?['deleted'] == true) {
            final trashedAt = current?['trashedAt'];
            if (trashedAt is! Timestamp ||
                trash ||
                decoded == null ||
                !DateTime.now().isBefore(
                    trashedAt.toDate().add(DatabaseService.trashRetention))) {
              return false;
            }
          }
          txn.set(ref, {
            'revision': base + 1,
            'operationId': operationId,
            'updatedByUid': uid,
            'deleted': payload == null || trash,
            'changedAt': FieldValue.serverTimestamp(),
            if (trash) 'trashedAt': FieldValue.serverTimestamp(),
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
      _hasConflict = conflicts.isNotEmpty;
      if (_serverReady && _active) {
        try {
          await _expireCloudTrash(records);
        } on FirebaseException {
          // Expiry maintenance must not mask the sync result for new writes.
        }
      }
      await _refreshStatus();
    } catch (error) {
      await _reportFailure(error);
    } finally {
      _running = false;
    }
  }

  Future<void> _expireCloudTrash(
      CollectionReference<Map<String, dynamic>> records) async {
    final now = DateTime.now();
    final last = _lastTrashCleanup;
    if (last != null && now.difference(last) < const Duration(hours: 24)) {
      return;
    }
    final cutoff =
        Timestamp.fromDate(now.subtract(DatabaseService.trashRetention));
    _lastTrashCleanup = now;
    final oldTrash = await records
        .where('trashedAt', isLessThanOrEqualTo: cutoff)
        .limit(50)
        .get(const GetOptions(source: Source.server));
    for (final document in oldTrash.docs) {
      if (!_active) return;
      await FirebaseFirestore.instance.runTransaction((txn) async {
        final current = (await txn.get(document.reference)).data();
        final trashedAt = current?['trashedAt'];
        if (!_active ||
            current?['deleted'] != true ||
            trashedAt is! Timestamp ||
            trashedAt.compareTo(cutoff) > 0) {
          return;
        }
        txn.set(document.reference, {
          'revision': (current!['revision'] as int) + 1,
          'operationId': 'phase16-trash-expiry',
          'updatedByUid': uid,
          'deleted': true,
          'changedAt': FieldValue.serverTimestamp(),
        });
      });
    }
  }

  Future<void> _refreshStatus() async {
    if (!_active) return;
    final remaining = await _db.pending(uid, vaultId);
    if (!_active) return;
    _setStatus(_hasConflict
        ? EntrySyncStatus.conflict
        : remaining.isNotEmpty
            ? EntrySyncStatus.pending
            : _serverReady
                ? EntrySyncStatus.synced
                : EntrySyncStatus.unavailable);
    if (remaining.isNotEmpty && !_hasConflict) _scheduleRetry();
  }

  Future<void> _ensureWatch() async {
    if (!_active || _subscription != null || _startingWatch) return;
    _startingWatch = true;
    final epoch = _watchEpoch;
    bool current() => _active && _watchEpoch == epoch;
    try {
      final checkpoint = await _db.syncCheckpoint(uid, vaultId);
      if (!current()) return;
      final records = FirebaseFirestore.instance
          .collection('vaults')
          .doc(vaultId)
          .collection('entries');
      final lower = checkpoint == null
          ? null
          : Timestamp(checkpoint.seconds, checkpoint.nanoseconds);
      final query = lower == null
          ? records
          : records.where('changedAt', isGreaterThanOrEqualTo: lower);
      var needsFullSnapshot = true;
      _subscription = query.snapshots(includeMetadataChanges: true).listen(
        (snapshot) {
          _incoming = _incoming.then((_) async {
            if (!current()) return;
            if (snapshot.metadata.isFromCache ||
                snapshot.metadata.hasPendingWrites) {
              needsFullSnapshot = true;
              if (snapshot.metadata.isFromCache) _serverReady = false;
              return;
            }
            final firstServerSnapshot = needsFullSnapshot;
            needsFullSnapshot = false;
            final documents = firstServerSnapshot
                ? snapshot.docs
                : snapshot.docChanges
                    .where(
                        (change) => change.type != DocumentChangeType.removed)
                    .map((change) => change.doc);
            await _applyIncoming(documents, current);
            if (!current()) return;
            _serverReady = true;
            await _refreshStatus();
            if (firstServerSnapshot) unawaited(sync());
          }).catchError((Object error) async {
            if (!current()) return;
            _stopWatch();
            await _reportFailure(error);
          });
        },
        onError: (Object error) {
          if (!current()) return;
          _stopWatch();
          unawaited(_reportFailure(error));
        },
      );
    } finally {
      if (_watchEpoch == epoch) _startingWatch = false;
    }
  }

  Future<void> _applyIncoming(
      Iterable<DocumentSnapshot<Map<String, dynamic>>> documents,
      bool Function() current) async {
    final firestore = FirebaseFirestore.instance;
    final vault = firestore.collection('vaults').doc(vaultId);
    var changed = false;
    bool? canRemoveLegacyDocuments;
    Timestamp? latest;
    for (final document in documents) {
      if (!current()) return;
      final record = document.data()!;
      final timestamp = record['changedAt'];
      if (timestamp is Timestamp &&
          (latest == null || timestamp.compareTo(latest) > 0)) {
        latest = timestamp;
      }
      final raw = record['entry'];
      if (raw is Map && raw['category'] == 'Documents') {
        canRemoveLegacyDocuments ??=
            (await vault.get(const GetOptions(source: Source.server)))
                    .data()?['ownerUid'] ==
                uid;
        if (canRemoveLegacyDocuments && current()) {
          await firestore.runTransaction((txn) async {
            final legacy = (await txn.get(document.reference)).data();
            final entry = legacy?['entry'];
            if (!current() ||
                entry is! Map ||
                entry['category'] != 'Documents') {
              return;
            }
            txn.set(document.reference, {
              'revision': (legacy!['revision'] as int) + 1,
              'operationId': 'phase15-local-documents',
              'updatedByUid': uid,
              'deleted': true,
              'changedAt': FieldValue.serverTimestamp(),
            });
          });
        }
        continue;
      }
      final trashedAt = record['trashedAt'];
      final payload =
          (record['deleted'] == true && trashedAt is! Timestamp) || raw is! Map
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
            trashedAt: trashedAt is Timestamp
                ? trashedAt.millisecondsSinceEpoch
                : null,
          ) ||
          changed;
    }
    if (!current()) return;
    await _db.saveSyncCheckpoint(
        uid, vaultId, latest?.seconds ?? 0, latest?.nanoseconds ?? 0);
    if (!current()) return;
    if (changed) {
      notifyEntriesChanged(vaultId);
    }
  }

  Future<void> _reportFailure(Object error) async {
    if (!_active) return;
    if (error is FirebaseException && error.code == 'permission-denied') {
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
    _setStatus(error is FirebaseException && error.code == 'permission-denied'
        ? EntrySyncStatus.denied
        : EntrySyncStatus.unavailable);
    if (error is! FirebaseException || error.code != 'permission-denied') {
      _scheduleRetry();
    }
  }
}
