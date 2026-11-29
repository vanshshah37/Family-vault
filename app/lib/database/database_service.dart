import 'dart:io';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'database_constants.dart';
import '../services/local_attachment_store.dart';
import '../services/local_vault_cipher.dart';
import '../services/local_vault_key_store.dart';
import '../utils/credential_fields.dart';

part 'database_migration.dart';

/// Owns the SQLite [Database] lifecycle: resolving the file path, opening
/// it, and creating the schema on first run.
///
/// This is the only file in the project that imports `sqflite` directly.
/// UI code must never reach this class directly — always go through
/// [EntryRepository], per Phase 06's Architect Notes ("The repository is
/// the only layer allowed to communicate with the database").
///
/// Works on both Android and Windows because `main.dart` swaps in the
/// desktop FFI `databaseFactory` before `runApp()` on Windows/Linux/macOS;
/// this class itself is unaware of which backend is active — it only
/// calls the platform-agnostic `sqflite` API.
class DatabaseService {
  DatabaseService._internal()
      : _file = null,
        _keyStore = null;

  /// Opens a separate encrypted database. The caller provisions and supplies
  /// the key. Moving existing vault data into this database requires migration.
  DatabaseService.encrypted(File file, LocalVaultKeyStore keyStore)
      : _file = file,
        _keyStore = keyStore;

  static DatabaseService _instance = DatabaseService._internal();
  static DatabaseService get instance => _instance;

  static void activateEncrypted(File file, LocalVaultKeyStore keyStore) {
    _instance = DatabaseService.encrypted(file, keyStore);
  }

  final File? _file;
  final LocalVaultKeyStore? _keyStore;
  Future<Database>? _database;

  Future<Database> get _db =>
      _database ??= _open().onError<Object>((error, stack) {
        _database = null;
        Error.throwWithStackTrace(error, stack);
      });

  Future<void> close() async {
    final open = _database;
    if (open == null) return;
    try {
      await (await open).close();
    } finally {
      _database = null;
    }
  }

  Future<Database> _open() async {
    final path = _file?.path ??
        '${(await getApplicationDocumentsDirectory()).path}'
            '${Platform.pathSeparator}${DatabaseConstants.databaseName}';

    return openDatabase(
      path,
      version: DatabaseConstants.databaseVersion,
      onConfigure: _keyStore == null
          ? null
          : (db) async {
              final mode = await db.rawQuery('PRAGMA journal_mode = DELETE');
              if (mode.single.values.single != 'delete') {
                throw StateError(
                    'Could not configure encrypted SQLite storage.');
              }
            },
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE ${DatabaseConstants.entriesTable} (
            ${DatabaseConstants.columnId} INTEGER PRIMARY KEY AUTOINCREMENT,
            ${DatabaseConstants.columnVaultId} TEXT,
            ${DatabaseConstants.columnCategory} TEXT NOT NULL,
            ${DatabaseConstants.columnOwner} TEXT NOT NULL,
            ${DatabaseConstants.columnCreatedAt} TEXT NOT NULL,
            ${DatabaseConstants.columnUpdatedAt} TEXT NOT NULL,
            ${DatabaseConstants.columnData} TEXT NOT NULL
          )
        ''');
        await _createSyncSchema(db);
        await _addSyncOwnership(db);
        await _createSyncCheckpoints(db);
        await _createTrashSchema(db);
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            'ALTER TABLE ${DatabaseConstants.entriesTable} '
            'ADD COLUMN ${DatabaseConstants.columnVaultId} TEXT',
          );
        }
        if (oldVersion < 3) {
          await _createSyncSchema(db);
        }
        if (oldVersion < 4) await _addSyncOwnership(db);
        if (oldVersion < 5) await _createSyncCheckpoints(db);
        if (oldVersion < 6) await _createTrashSchema(db);
      },
    );
  }

  Future<void> _createTrashSchema(Database db) async {
    await db.execute('ALTER TABLE entries ADD COLUMN trashedAt INTEGER');
    await db.execute(
      'ALTER TABLE entry_sync_outbox ADD COLUMN trash INTEGER NOT NULL DEFAULT 0',
    );
    await db.execute(
        'CREATE INDEX entry_trash_by_vault ON entries (vaultId, trashedAt)');
  }

  static const trashRetention = Duration(days: 30);

  Future<void> _createSyncCheckpoints(Database db) => db.execute('''
    CREATE TABLE entry_sync_checkpoints (
      accountUid TEXT NOT NULL,
      vaultId TEXT NOT NULL,
      seconds INTEGER NOT NULL,
      nanoseconds INTEGER NOT NULL,
      PRIMARY KEY (accountUid, vaultId)
    )
  ''');

  Future<({int seconds, int nanoseconds})?> syncCheckpoint(
      String uid, String vault) async {
    final rows = await (await _db).query(
      'entry_sync_checkpoints',
      where: 'accountUid = ? AND vaultId = ?',
      whereArgs: [uid, vault],
    );
    final row = rows.firstOrNull;
    if (row == null) return null;
    return (
      seconds: row['seconds'] as int,
      nanoseconds: row['nanoseconds'] as int
    );
  }

  Future<void> saveSyncCheckpoint(
      String uid, String vault, int seconds, int nanoseconds) async {
    await (await _db).transaction((txn) async {
      await txn.rawInsert('''
        INSERT OR IGNORE INTO entry_sync_checkpoints
          (accountUid, vaultId, seconds, nanoseconds) VALUES (?, ?, ?, ?)
      ''', [uid, vault, seconds, nanoseconds]);
      await txn.rawUpdate('''
        UPDATE entry_sync_checkpoints SET seconds = ?, nanoseconds = ?
        WHERE accountUid = ? AND vaultId = ?
          AND (seconds < ? OR (seconds = ? AND nanoseconds < ?))
      ''', [seconds, nanoseconds, uid, vault, seconds, seconds, nanoseconds]);
    });
  }

  Future<void> _addSyncOwnership(Database db) async {
    await db.execute('ALTER TABLE entries ADD COLUMN syncUid TEXT');
    await db.execute(
        'ALTER TABLE entries ADD COLUMN revision INTEGER NOT NULL DEFAULT 0');
    await db.execute('DROP INDEX entries_vault_sync_id');
    await db.execute('CREATE UNIQUE INDEX entries_account_vault_sync_id '
        'ON entries (syncUid, vaultId, syncId)');
  }

  static final _random = Random.secure();
  static String _newId() => List.generate(
        24,
        (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();

  static const _outbox = DatabaseConstants.syncOutboxTable;
  static const _entries = DatabaseConstants.entriesTable;

  Future<T> _withCipher<T>(
      Future<T> Function(LocalVaultCipher? cipher) action) async {
    final cipher = await _keyStore?.openExisting();
    try {
      return await action(cipher);
    } finally {
      cipher?.close();
    }
  }

  Future<Map<String, Object?>> _sealEntry(LocalVaultCipher cipher,
      Map<String, Object?> row, String? uid, String? vault, int id) async {
    final owned = (uid?.isNotEmpty ?? false) && (vault?.isNotEmpty ?? false);
    final data = await cipher.encrypt(
      utf8.encode(jsonEncode([row['owner'] as String, row['data'] as String])),
      purpose:
          owned ? VaultCipherPurpose.entry : VaultCipherPurpose.unassignedEntry,
      uid: owned ? uid! : 'unassigned',
      vaultId: owned ? vault! : 'unassigned',
      recordId: id.toString(),
    );
    return {...row, 'owner': '', 'data': data};
  }

  Future<Map<String, Object?>> _openEntry(LocalVaultCipher cipher,
      Map<String, Object?> row, String? uid, String? vault) async {
    final owned = (uid?.isNotEmpty ?? false) && (vault?.isNotEmpty ?? false);
    final data = await cipher.decrypt(
      row['data'] as Uint8List,
      purpose:
          owned ? VaultCipherPurpose.entry : VaultCipherPurpose.unassignedEntry,
      uid: owned ? uid! : 'unassigned',
      vaultId: owned ? vault! : 'unassigned',
      recordId: (row['id'] as int).toString(),
    );
    final fields = jsonDecode(utf8.decode(data)) as List<dynamic>;
    return {...row, 'owner': fields[0] as String, 'data': fields[1] as String};
  }

  Future<int> _insertEntryRow(Transaction txn, LocalVaultCipher? cipher,
      Map<String, Object?> row, String uid, String vault) async {
    if (cipher == null) return txn.insert(_entries, row);
    // Reserve the SQLite ID before binding the ciphertext to it. The insert
    // and update share one transaction, and the reservation holds no secrets.
    final id = await txn.insert(_entries, {...row, 'owner': '', 'data': ''});
    final encrypted = await _sealEntry(cipher, row, uid, vault, id);
    await txn.update(_entries, encrypted, where: 'id = ?', whereArgs: [id]);
    return id;
  }

  Future<T> _entryTransaction<T>(
      Future<T> Function(Transaction txn, LocalVaultCipher? cipher) action) {
    return _withCipher((cipher) async {
      return (await _db).transaction((txn) => action(txn, cipher));
    });
  }

  Future<List<Map<String, Object?>>> _openEntries(
      List<Map<String, Object?>> rows, String uid, String vault) async {
    if (rows.isEmpty) return rows;
    return _withCipher((cipher) async {
      if (cipher == null) return rows;
      return [
        for (final row in rows) await _openEntry(cipher, row, uid, vault)
      ];
    });
  }

  Future<void> _queue(
    Transaction txn,
    LocalVaultCipher? cipher,
    String uid,
    String vault,
    String syncId,
    int revision,
    Map<String, Object?>? row, {
    bool trash = false,
  }) async {
    final operationId = _newId();
    Object? payload;
    if (row != null) {
      final data =
          Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map);
      data.remove(CredentialFields.previousPasswordKey);
      final json = jsonEncode({
        for (final key in ['category', 'owner', 'createdAt', 'updatedAt'])
          key: row[key],
        'data': data,
      });
      payload = cipher == null
          ? json
          : await cipher.encrypt(utf8.encode(json),
              purpose: VaultCipherPurpose.pendingChange,
              uid: uid,
              vaultId: vault,
              recordId: operationId);
    }
    await txn.insert(_outbox, {
      'operationId': operationId,
      'accountUid': uid,
      'vaultId': vault,
      'syncId': syncId,
      'baseRevision': revision,
      'payload': payload,
      'trash': trash ? 1 : 0,
    });
  }

  Future<List<Map<String, Object?>>> pending(String uid, String vault) async {
    final rows = await (await _db).query(_outbox,
        where: 'accountUid = ? AND vaultId = ?',
        whereArgs: [uid, vault],
        orderBy: 'sequence');
    if (rows.isEmpty) return rows;
    return _withCipher((cipher) async {
      if (cipher == null) return rows;
      return [
        for (final row in rows) await _openPending(cipher, row),
      ];
    });
  }

  Future<Map<String, Object?>> _openPending(
      LocalVaultCipher cipher, Map<String, Object?> row) async {
    final payload = row['payload'];
    if (payload == null) return row;
    if (payload is! Uint8List) {
      throw const FormatException('Unencrypted pending vault change.');
    }
    return {
      ...row,
      'payload': utf8.decode(await cipher.decrypt(payload,
          purpose: VaultCipherPurpose.pendingChange,
          uid: row['accountUid'] as String,
          vaultId: row['vaultId'] as String,
          recordId: row['operationId'] as String)),
    };
  }

  Future<void> acknowledge(String operationId) async {
    await (await _db)
        .delete(_outbox, where: 'operationId = ?', whereArgs: [operationId]);
  }

  Future<bool> applyRemote(String uid, String vault, String syncId,
      int revision, Map<String, Object?>? payload,
      {int? trashedAt}) async {
    return _entryTransaction((txn, cipher) async {
      const scope = 'syncUid = ? AND vaultId = ? AND syncId = ?';
      final args = [uid, vault, syncId];
      if ((await txn.query(_outbox,
              columns: ['sequence'],
              where: 'accountUid = ? AND vaultId = ? AND syncId = ?',
              whereArgs: args,
              limit: 1))
          .isNotEmpty) {
        return false;
      }
      final rows =
          await txn.query(_entries, where: scope, whereArgs: args, limit: 1);
      final old = rows.firstOrNull;
      if (old?['category'] == 'Documents') return false;
      if (old != null) {
        final oldRevision = old['revision'] as int;
        if (oldRevision > revision) return false;
        if (oldRevision == revision) {
          if (trashedAt == null || old['trashedAt'] == trashedAt) return false;
          return await txn.update(_entries, {'trashedAt': trashedAt},
                  where: scope, whereArgs: args) >
              0;
        }
      }
      if (payload == null) {
        return await txn.delete(_entries, where: scope, whereArgs: args) > 0;
      }
      final data = Map<String, dynamic>.from(
          jsonDecode(payload['data'] as String) as Map);
      data.remove(CredentialFields.previousPasswordKey);
      if (old != null) {
        final previous =
            cipher == null ? old : await _openEntry(cipher, old, uid, vault);
        final history = (jsonDecode(previous['data'] as String)
            as Map)[CredentialFields.previousPasswordKey];
        if (history is String) {
          data[CredentialFields.previousPasswordKey] = history;
        }
      }
      final values = {
        ...payload,
        'data': jsonEncode(data),
        'syncUid': uid,
        'vaultId': vault,
        'syncId': syncId,
        'revision': revision,
        'trashedAt': trashedAt
      };
      if (old == null) {
        await _insertEntryRow(txn, cipher, values, uid, vault);
      } else {
        await txn.update(
            _entries,
            cipher == null
                ? values
                : await _sealEntry(
                    cipher, values, uid, vault, old['id'] as int),
            where: scope,
            whereArgs: args);
      }
      return true;
    });
  }

  Future<void> shareEntry(int id, String vault, String uid) async {
    await _entryTransaction((txn, cipher) async {
      const scope =
          'id = ? AND vaultId = ? AND syncUid = ? AND syncId IS NULL AND trashedAt IS NULL';
      final rows =
          await txn.query(_entries, where: scope, whereArgs: [id, vault, uid]);
      if (rows.isEmpty || rows.single['category'] == 'Documents') {
        throw StateError('Entry is already shared or unavailable.');
      }
      final syncId = _newId();
      await txn.update(
          _entries, {'syncId': syncId, 'syncUid': uid, 'revision': 1},
          where: scope, whereArgs: [id, vault, uid]);
      final row = rows.single;
      await _queue(txn, cipher, uid, vault, syncId, 0,
          cipher == null ? row : await _openEntry(cipher, row, uid, vault));
    });
  }

  Future<void> _createSyncSchema(Database db) async {
    await db.execute(
      'ALTER TABLE ${DatabaseConstants.entriesTable} '
      'ADD COLUMN ${DatabaseConstants.columnSyncId} TEXT',
    );
    await db.execute('''
      CREATE UNIQUE INDEX entries_vault_sync_id
      ON ${DatabaseConstants.entriesTable} (
        ${DatabaseConstants.columnVaultId},
        ${DatabaseConstants.columnSyncId}
      )
    ''');
    await db.execute('''
      CREATE TABLE ${DatabaseConstants.syncOutboxTable} (
        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
        operationId TEXT NOT NULL UNIQUE,
        accountUid TEXT NOT NULL,
        vaultId TEXT NOT NULL,
        syncId TEXT NOT NULL,
        baseRevision INTEGER NOT NULL CHECK (baseRevision >= 0),
        payload TEXT
      )
    ''');
    await db.execute('''
      CREATE INDEX entry_sync_outbox_account_vault
      ON ${DatabaseConstants.syncOutboxTable} (accountUid, vaultId, sequence)
    ''');
  }

  /// Inserts a raw row map (from `Entry.toMap()`) and returns the new
  /// auto-generated id.
  Future<int> insertEntry(Map<String, Object?> values,
      {String? uid, Future<void> Function(int id)? saveAttachment}) async {
    if (uid == null || uid.isEmpty) {
      throw StateError('Sign in to save vault entries.');
    }
    final vault = values['vaultId'] as String;
    if (values['category'] == 'Documents') {
      if (saveAttachment == null) {
        throw StateError('A local attachment is required.');
      }
      return _entryTransaction((txn, cipher) async {
        final id = await _insertEntryRow(
            txn, cipher, {...values, 'syncUid': uid}, uid, vault);
        await saveAttachment(id);
        return id;
      });
    }
    return _entryTransaction((txn, cipher) async {
      final syncId = _newId();
      final id = await _insertEntryRow(
          txn,
          cipher,
          {...values, 'syncId': syncId, 'syncUid': uid, 'revision': 1},
          uid,
          vault);
      await _queue(txn, cipher, uid, vault, syncId, 0, values);
      return id;
    });
  }

  /// Returns only rows belonging to [vaultId].
  Future<List<Map<String, Object?>>> queryEntries(String vaultId,
      {String? uid}) async {
    if (uid == null || uid.isEmpty) return [];
    final db = await _db;
    final rows = await db.query(
      DatabaseConstants.entriesTable,
      where: 'vaultId = ? AND syncUid = ? AND trashedAt IS NULL',
      whereArgs: [vaultId, uid],
    );
    return _openEntries(rows, uid, vaultId);
  }

  /// Updates the row with the given [id] only when it belongs to [vaultId].
  Future<int> updateEntry(int id, String vaultId, Map<String, Object?> values,
      {String? uid, int? expectedRevision}) async {
    return _mutate(id, vaultId, uid, values,
        expectedRevision: expectedRevision);
  }

  /// Moves the entry to the Recycle Bin.
  Future<int> deleteEntry(int id, String vaultId, {String? uid}) async {
    return _mutate(id, vaultId, uid, null);
  }

  Future<int> _mutate(
      int id, String vault, String? uid, Map<String, Object?>? values,
      {int? expectedRevision}) {
    if (uid == null || uid.isEmpty) return Future.value(0);
    return _entryTransaction((txn, cipher) async {
      const scope =
          'id = ? AND vaultId = ? AND syncUid = ? AND trashedAt IS NULL';
      final args = [id, vault, uid];
      final rows = await txn.query(_entries, where: scope, whereArgs: args);
      if (rows.isEmpty) return 0;
      final row = rows.single;
      final syncId = row['syncId'] as String?;
      final revision = row['revision'] as int;
      if (expectedRevision != null && expectedRevision != revision) {
        throw StateError('The entry changed. Reopen it before editing.');
      }
      if (syncId != null && row['category'] != 'Documents') {
        final payload = values ??
            (cipher == null ? row : await _openEntry(cipher, row, uid, vault));
        await _queue(txn, cipher, uid, vault, syncId, revision, payload,
            trash: values == null);
      }
      if (values == null) {
        return txn.update(
            _entries,
            {
              'trashedAt': DateTime.now().millisecondsSinceEpoch,
              'revision': revision + 1,
            },
            where: scope,
            whereArgs: args);
      }
      final saved = cipher == null
          ? values
          : await _sealEntry(cipher, values, uid, vault, id);
      return txn.update(_entries, {...saved, 'revision': revision + 1},
          where: scope, whereArgs: args);
    });
  }

  Future<List<Map<String, Object?>>> queryTrash(String vault, String uid,
      {required bool expired}) async {
    final cutoff =
        DateTime.now().subtract(trashRetention).millisecondsSinceEpoch;
    final rows = await (await _db).query(_entries,
        where: 'vaultId = ? AND syncUid = ? '
            'AND trashedAt ${expired ? '<=' : '>'} ?',
        whereArgs: [vault, uid, cutoff],
        orderBy: 'trashedAt DESC');
    return _openEntries(rows, uid, vault);
  }

  Future<void> restoreEntry(int id, String vault, String uid) async {
    await _entryTransaction((txn, cipher) async {
      final cutoff =
          DateTime.now().subtract(trashRetention).millisecondsSinceEpoch;
      const scope = 'id = ? AND vaultId = ? AND syncUid = ? AND trashedAt > ?';
      final args = [id, vault, uid, cutoff];
      final row = (await txn.query(_entries, where: scope, whereArgs: args))
          .firstOrNull;
      if (row == null) throw StateError('This entry is no longer recoverable.');
      final revision = row['revision'] as int;
      final syncId = row['syncId'] as String?;
      if (syncId != null && row['category'] != 'Documents') {
        await _queue(txn, cipher, uid, vault, syncId, revision,
            cipher == null ? row : await _openEntry(cipher, row, uid, vault));
      }
      await txn.update(_entries, {'trashedAt': null, 'revision': revision + 1},
          where: scope, whereArgs: args);
    });
  }

  Future<void> purgeExpiredLocalEntry(int id, String vault, String uid) async {
    final cutoff =
        DateTime.now().subtract(trashRetention).millisecondsSinceEpoch;
    await (await _db).delete(_entries,
        where: 'id = ? AND vaultId = ? AND syncUid = ? '
            'AND trashedAt <= ? AND (syncId IS NULL OR category = ?)',
        whereArgs: [id, vault, uid, cutoff, 'Documents']);
  }
}
