import 'dart:io';
import 'dart:convert';
import 'dart:math';

import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import 'database_constants.dart';
import '../utils/credential_fields.dart';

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
  DatabaseService._internal();

  static final DatabaseService instance = DatabaseService._internal();

  Database? _database;

  Future<Database> get _db async {
    _database ??= await _open();
    return _database!;
  }

  Future<Database> _open() async {
    final directory = await getApplicationDocumentsDirectory();
    final path =
        '${directory.path}${Platform.pathSeparator}${DatabaseConstants.databaseName}';

    return openDatabase(
      path,
      version: DatabaseConstants.databaseVersion,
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

  Future<void> _queue(
    Transaction txn,
    String uid,
    String vault,
    String syncId,
    int revision,
    Map<String, Object?>? row, {
    bool trash = false,
  }) async {
    String? payload;
    if (row != null) {
      final data =
          Map<String, dynamic>.from(jsonDecode(row['data'] as String) as Map);
      data.remove(CredentialFields.previousPasswordKey);
      payload = jsonEncode({
        for (final key in ['category', 'owner', 'createdAt', 'updatedAt'])
          key: row[key],
        'data': data,
      });
    }
    await txn.insert(_outbox, {
      'operationId': _newId(),
      'accountUid': uid,
      'vaultId': vault,
      'syncId': syncId,
      'baseRevision': revision,
      'payload': payload,
      'trash': trash ? 1 : 0,
    });
  }

  Future<List<Map<String, Object?>>> pending(String uid, String vault) async =>
      (await _db).query(_outbox,
          where: 'accountUid = ? AND vaultId = ?',
          whereArgs: [uid, vault],
          orderBy: 'sequence');

  Future<void> acknowledge(String operationId) async {
    await (await _db)
        .delete(_outbox, where: 'operationId = ?', whereArgs: [operationId]);
  }

  Future<bool> applyRemote(String uid, String vault, String syncId,
      int revision, Map<String, Object?>? payload,
      {int? trashedAt}) async {
    return (await _db).transaction((txn) async {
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
        final history = (jsonDecode(old['data'] as String)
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
        await txn.insert(_entries, values);
      } else {
        await txn.update(_entries, values, where: scope, whereArgs: args);
      }
      return true;
    });
  }

  Future<void> shareEntry(int id, String vault, String uid) async {
    await (await _db).transaction((txn) async {
      const scope =
          'id = ? AND vaultId = ? AND syncId IS NULL AND trashedAt IS NULL';
      final rows =
          await txn.query(_entries, where: scope, whereArgs: [id, vault]);
      if (rows.isEmpty || rows.single['category'] == 'Documents') {
        throw StateError('Entry is already shared or unavailable.');
      }
      final syncId = _newId();
      await txn.update(
          _entries, {'syncId': syncId, 'syncUid': uid, 'revision': 1},
          where: scope, whereArgs: [id, vault]);
      await _queue(txn, uid, vault, syncId, 0, rows.single);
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

  /// Assigns legacy entries created before vault-scoped storage to the
  /// first vault opened after this migration. Existing rows have no
  /// historical vault ID, so this is the only deterministic, non-duplicating
  /// migration policy available.
  Future<void> assignLegacyEntriesToVault(String vaultId) async {
    final db = await _db;
    await db.update(
      DatabaseConstants.entriesTable,
      {DatabaseConstants.columnVaultId: vaultId},
      where: '${DatabaseConstants.columnVaultId} IS NULL',
    );
  }

  /// Inserts a raw row map (from `Entry.toMap()`) and returns the new
  /// auto-generated id.
  Future<int> insertEntry(Map<String, Object?> values,
      {String? uid, Future<void> Function(int id)? saveAttachment}) async {
    final db = await _db;
    if (values['category'] == 'Documents') {
      if (uid == null || saveAttachment == null) {
        throw StateError('A local attachment is required.');
      }
      return db.transaction((txn) async {
        final id = await txn.insert(_entries, {...values, 'syncUid': uid});
        await saveAttachment(id);
        return id;
      });
    }
    if (uid == null) return db.insert(_entries, values);
    return db.transaction((txn) async {
      final syncId = _newId();
      final id = await txn.insert(_entries,
          {...values, 'syncId': syncId, 'syncUid': uid, 'revision': 1});
      await _queue(txn, uid, values['vaultId'] as String, syncId, 0, values);
      return id;
    });
  }

  /// Returns only rows belonging to [vaultId].
  Future<List<Map<String, Object?>>> queryEntries(String vaultId,
      {String? uid}) async {
    final db = await _db;
    return db.query(
      DatabaseConstants.entriesTable,
      where:
          'vaultId = ? AND (syncUid IS NULL OR syncUid = ?) AND trashedAt IS NULL',
      whereArgs: [vaultId, uid ?? ''],
    );
  }

  /// Updates the row with the given [id] only when it belongs to [vaultId].
  Future<int> updateEntry(int id, String vaultId, Map<String, Object?> values,
      {String? uid, int? expectedRevision}) async {
    final db = await _db;
    return _mutate(db, id, vaultId, uid, values,
        expectedRevision: expectedRevision);
  }

  /// Moves the entry to the Recycle Bin.
  Future<int> deleteEntry(int id, String vaultId, {String? uid}) async {
    final db = await _db;
    return _mutate(db, id, vaultId, uid, null);
  }

  Future<int> _mutate(Database db, int id, String vault, String? uid,
      Map<String, Object?>? values,
      {int? expectedRevision}) {
    return db.transaction((txn) async {
      const scope =
          'id = ? AND vaultId = ? AND (syncUid IS NULL OR syncUid = ?) AND trashedAt IS NULL';
      final args = [id, vault, uid ?? ''];
      final rows = await txn.query(_entries, where: scope, whereArgs: args);
      if (rows.isEmpty) return 0;
      final row = rows.single;
      final syncId = row['syncId'] as String?;
      final revision = row['revision'] as int;
      if (expectedRevision != null && expectedRevision != revision) {
        throw StateError('The entry changed. Reopen it before editing.');
      }
      if (syncId != null && row['category'] != 'Documents') {
        await _queue(txn, uid!, vault, syncId, revision, values ?? row,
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
      return txn.update(_entries, {...values, 'revision': revision + 1},
          where: scope, whereArgs: args);
    });
  }

  Future<List<Map<String, Object?>>> queryTrash(String vault, String uid,
      {required bool expired}) async {
    final cutoff =
        DateTime.now().subtract(trashRetention).millisecondsSinceEpoch;
    return (await _db).query(_entries,
        where: 'vaultId = ? AND (syncUid IS NULL OR syncUid = ?) '
            'AND trashedAt ${expired ? '<=' : '>'} ?',
        whereArgs: [vault, uid, cutoff],
        orderBy: 'trashedAt DESC');
  }

  Future<void> restoreEntry(int id, String vault, String uid) async {
    await (await _db).transaction((txn) async {
      final cutoff =
          DateTime.now().subtract(trashRetention).millisecondsSinceEpoch;
      const scope =
          'id = ? AND vaultId = ? AND (syncUid IS NULL OR syncUid = ?) AND trashedAt > ?';
      final args = [id, vault, uid, cutoff];
      final row = (await txn.query(_entries, where: scope, whereArgs: args))
          .firstOrNull;
      if (row == null) throw StateError('This entry is no longer recoverable.');
      final revision = row['revision'] as int;
      final syncId = row['syncId'] as String?;
      if (syncId != null && row['category'] != 'Documents') {
        await _queue(txn, uid, vault, syncId, revision, row);
      }
      await txn.update(_entries, {'trashedAt': null, 'revision': revision + 1},
          where: scope, whereArgs: args);
    });
  }

  Future<void> purgeExpiredLocalEntry(int id, String vault, String uid) async {
    final cutoff =
        DateTime.now().subtract(trashRetention).millisecondsSinceEpoch;
    await (await _db).delete(_entries,
        where: 'id = ? AND vaultId = ? AND (syncUid IS NULL OR syncUid = ?) '
            'AND trashedAt <= ? AND (syncId IS NULL OR category = ?)',
        whereArgs: [id, vault, uid, cutoff, 'Documents']);
  }
}
