part of 'database_service.dart';

enum LocalVaultMigrationStage { copying, verifying, cleaning }

/// Prepares encrypted storage before the app opens any vault. The presence of
/// the published database commits cutover. Until then, legacy files are kept.
final class LocalVaultMigration {
  LocalVaultMigration(this.documents, this.support);

  final Directory documents;
  final Directory support;
  RandomAccessFile? _lock;

  static String _path(Directory directory, String name) =>
      '${directory.path}${Platform.pathSeparator}$name';

  File get legacyFile => File(_path(documents, DatabaseConstants.databaseName));
  Directory get _storage => Directory(_path(support, 'vault-storage'));
  File get encryptedFile => File(_path(_storage, 'family_vault.db'));
  File get _ready => File(_path(_storage, 'encrypted-storage.ready'));
  File get stageFile => File('${encryptedFile.path}.staging');
  LocalVaultKeyStore get keyStore =>
      LocalVaultKeyStore(File(_path(_storage, 'device.key')));

  Future<bool> hasStarted() async =>
      await _ready.exists() ||
      await encryptedFile.exists() ||
      await stageFile.exists() ||
      await keyStore.wrappedKeyFile.exists();

  /// Hold the lock until the app exits, so another instance cannot open the
  /// destination while an upgrade or cleanup is still running.
  Future<void> prepare(
      {void Function(LocalVaultMigrationStage)? onProgress}) async {
    await _storage.create(recursive: true);
    _lock ??=
        await File(_path(_storage, 'storage.lock')).open(mode: FileMode.append);
    try {
      await _lock!.lock(FileLock.exclusive);
      await _prepare(onProgress);
    } catch (_) {
      await close();
      rethrow;
    }
  }

  Future<void> close() async {
    final lock = _lock;
    _lock = null;
    await lock?.close();
  }

  Future<void> _prepare(
      void Function(LocalVaultMigrationStage)? onProgress) async {
    final published = await encryptedFile.exists();
    final ready = await _ready.exists();
    final hasSource = await legacyFile.exists();
    if (ready && !published) {
      throw StateError('The encrypted vault database is missing.');
    }
    final sidecars = [
      for (final suffix in ['-wal', '-shm', '-journal'])
        File('${legacyFile.path}$suffix')
    ];
    if (!published && !hasSource) {
      for (final file in sidecars) {
        if (await file.exists()) {
          throw StateError('Legacy vault storage is incomplete.');
        }
      }
    }
    final key = keyStore;
    if (!await key.wrappedKeyFile.exists()) {
      if (published || await stageFile.exists()) {
        throw StateError('The encrypted vault key is missing.');
      }
      await key.provisionNew();
    }
    (await key.openExisting()).close();

    final attachmentStore =
        LocalAttachmentStore(support: support, keyStore: key);
    final snapshot =
        hasSource ? await _LegacyVaultSnapshot.read(legacyFile) : null;
    final owners = snapshot?.attachmentOwners ?? const <AttachmentOwner>[];

    if (!published) {
      onProgress?.call(LocalVaultMigrationStage.copying);
      await deleteDatabase(stageFile.path);
      final stage = DatabaseService.encrypted(stageFile, key);
      try {
        await stage._import(snapshot ?? const _LegacyVaultSnapshot.empty());
        onProgress?.call(LocalVaultMigrationStage.verifying);
        // Reopen the committed staged file before trusting any copied data.
        await stage.close();
        await stage._verify(snapshot ?? const _LegacyVaultSnapshot.empty());
        await attachmentStore.migrateLegacy(owners,
            removeVerifiedSources: false);
      } finally {
        await stage.close();
      }
      if (hasSource) {
        final latest = await _LegacyVaultSnapshot.read(legacyFile);
        if (!snapshot!.matches(latest)) {
          throw StateError(
              'The legacy vault changed while it was being copied.');
        }
      }
      await stageFile.rename(encryptedFile.path);
    } else if (snapshot != null || !ready) {
      onProgress?.call(LocalVaultMigrationStage.verifying);
      final target = DatabaseService.encrypted(encryptedFile, key);
      try {
        if (snapshot == null) {
          await _LegacyVaultSnapshot.checkIntegrity(await target._db);
        } else {
          await target._verify(snapshot);
        }
      } finally {
        await target.close();
      }
    }

    if (!ready) {
      final marker = File('${_ready.path}.part');
      await marker.writeAsString('1', flush: true);
      await marker.rename(_ready.path);
    }
    if (hasSource || !ready) {
      onProgress?.call(LocalVaultMigrationStage.cleaning);
    }
    await attachmentStore.migrateLegacy(owners, removeVerifiedSources: true);
    if (hasSource) {
      if (!snapshot!.matches(await _LegacyVaultSnapshot.read(legacyFile))) {
        throw StateError('The legacy vault changed during the upgrade.');
      }
      await legacyFile.delete();
    }
    // These sidecars belong to the verified, retired database. Always remove
    // them last so a restart can still read a complete legacy snapshot.
    for (final artifact in sidecars) {
      if (await artifact.exists()) await artifact.delete();
    }
  }
}

typedef _Rows = List<Map<String, Object?>>;

final class _LegacyVaultSnapshot {
  const _LegacyVaultSnapshot(
      this.entries, this.outbox, this.checkpoints, this.sequences);
  const _LegacyVaultSnapshot.empty()
      : this(const [], const [], const [], const []);

  final _Rows entries;
  final _Rows outbox;
  final _Rows checkpoints;
  final _Rows sequences;

  Iterable<AttachmentOwner> get attachmentOwners sync* {
    for (final row in entries) {
      if ((row['syncUid'], row['vaultId'], row['id'])
          case (final String uid, final String vault, final int id)
          when uid.isNotEmpty && vault.isNotEmpty) {
        yield (uid: uid, vault: vault, id: id);
      }
    }
  }

  static Future<void> checkIntegrity(Database db) async {
    final result = await db.rawQuery('PRAGMA quick_check');
    if (result.length != 1 || result.single.values.single != 'ok') {
      throw const FormatException('SQLite storage could not be verified.');
    }
  }

  static Future<_LegacyVaultSnapshot> read(File file) async {
    final db = await openReadOnlyDatabase(file.path, singleInstance: false);
    try {
      return await fromDatabase(db);
    } finally {
      await db.close();
    }
  }

  static Future<_LegacyVaultSnapshot> fromDatabase(Database db) async {
    await checkIntegrity(db);
    final names = (await db.query('sqlite_master',
            columns: ['name'], where: 'type = ?', whereArgs: ['table']))
        .map((row) => row['name'])
        .toSet();
    final entries = await db.query(DatabaseService._entries, orderBy: 'id');
    final outbox = names.contains(DatabaseService._outbox)
        ? await db.query(DatabaseService._outbox, orderBy: 'sequence')
        : const <Map<String, Object?>>[];
    final checkpoints = names.contains('entry_sync_checkpoints')
        ? await db.query('entry_sync_checkpoints',
            orderBy: 'accountUid, vaultId')
        : const <Map<String, Object?>>[];
    final sequences = await db.query('sqlite_sequence', orderBy: 'name');
    return _LegacyVaultSnapshot(
      [
        for (final row in entries)
          {
            'vaultId': null,
            'syncId': null,
            'syncUid': null,
            'revision': 0,
            'trashedAt': null,
            ...row
          }
      ],
      [
        for (final row in outbox) {'trash': 0, ...row}
      ],
      checkpoints,
      sequences,
    );
  }

  bool matches(_LegacyVaultSnapshot other) =>
      _sameRows(entries, other.entries) &&
      _sameRows(outbox, other.outbox) &&
      _sameRows(checkpoints, other.checkpoints) &&
      _sameRows(sequences, other.sequences);

  static bool _sameRows(_Rows first, _Rows second) {
    if (first.length != second.length) return false;
    for (var index = 0; index < first.length; index++) {
      final left = first[index];
      final right = second[index];
      if (left.length != right.length ||
          left.entries.any((item) =>
              !right.containsKey(item.key) || right[item.key] != item.value)) {
        return false;
      }
    }
    return true;
  }
}

extension _DatabaseMigration on DatabaseService {
  Future<void> _import(_LegacyVaultSnapshot snapshot) async {
    await _entryTransaction((txn, cipher) async {
      for (final row in snapshot.entries) {
        await txn.insert(
            DatabaseService._entries,
            await _sealEntry(cipher!, row, row['syncUid'] as String?,
                row['vaultId'] as String?, row['id'] as int));
      }
      for (final row in snapshot.outbox) {
        final payload = row['payload'] as String?;
        await txn.insert(DatabaseService._outbox, {
          ...row,
          if (payload != null)
            'payload': await cipher!.encrypt(utf8.encode(payload),
                purpose: VaultCipherPurpose.pendingChange,
                uid: row['accountUid'] as String,
                vaultId: row['vaultId'] as String,
                recordId: row['operationId'] as String),
        });
      }
      for (final row in snapshot.checkpoints) {
        await txn.insert('entry_sync_checkpoints', row);
      }
      await txn.delete('sqlite_sequence');
      for (final row in snapshot.sequences) {
        await txn.insert('sqlite_sequence', row);
      }
    });
  }

  Future<void> _verify(_LegacyVaultSnapshot original) async {
    final sealed = await _LegacyVaultSnapshot.fromDatabase(await _db);
    await _withCipher((cipher) async {
      final decrypted = _LegacyVaultSnapshot(
        [
          for (final row in sealed.entries)
            await _openEntry(cipher!, row, row['syncUid'] as String?,
                row['vaultId'] as String?)
        ],
        [for (final row in sealed.outbox) await _openPending(cipher!, row)],
        sealed.checkpoints,
        sealed.sequences,
      );
      if (!original.matches(decrypted)) {
        throw StateError('The encrypted vault did not match the legacy vault.');
      }
    });
  }
}
