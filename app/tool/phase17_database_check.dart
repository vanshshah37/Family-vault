import 'dart:convert';
import 'dart:io';

import 'package:family_vault/core/constants/form_definitions.dart';
import 'package:family_vault/database/database_service.dart';
import 'package:family_vault/services/local_vault_key_store.dart';
import 'package:family_vault/utils/credential_fields.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _uid = 'test-account';
const _vault = 'test-vault';
const _owner = 'FV-SYNTHETIC-OWNER';
const _password = 'FV-SYNTHETIC-PASSWORD';
const _previous = 'FV-SYNTHETIC-PREVIOUS';
const _edited = 'FV-SYNTHETIC-EDIT';
const _downloaded = 'FV-SYNTHETIC-DOWNLOAD';
const _date = '2026-01-01T00:00:00.000';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  String status;
  try {
    final temporary = await getTemporaryDirectory();
    final directory = await temporary.createTemp('family-vault-db-check-');
    try {
      await _checkDatabase(directory);
    } finally {
      await directory.delete(recursive: true);
    }
    status = 'Encrypted database checks passed.';
  } catch (error, stack) {
    status = 'Encrypted database check failed: $error';
    debugPrintStack(stackTrace: stack);
  }
  debugPrint(status);
  runApp(MaterialApp(home: Scaffold(body: Center(child: Text(status)))));
}

Future<void> _checkDatabase(Directory directory) async {
  final path = '${directory.path}${Platform.pathSeparator}';
  final file = File('${path}fixture.db');
  final keyFile = File('${path}fixture.key');
  final store = LocalVaultKeyStore(keyFile);
  await store.provisionNew();
  final database = DatabaseService.encrypted(file, store);
  const row = <String, Object?>{
    'vaultId': _vault,
    'category': kPersonalAccountsCategory,
    'owner': _owner,
    'createdAt': _date,
    'updatedAt': _date,
  };
  final original = jsonEncode({
    kPersonalAccountNameField: 'Disposable website',
    'Password': _password,
    CredentialFields.previousPasswordKey: _previous,
  });
  final edited = jsonEncode({
    kPersonalAccountNameField: 'Disposable website',
    'Password': _edited,
    CredentialFields.previousPasswordKey: _password,
  });
  try {
    final id =
        await database.insertEntry({...row, 'data': original}, uid: _uid);
    await database.close();
    final saved = (await database.queryEntries(_vault, uid: _uid)).single;
    _require(
        saved['id'] == id &&
            saved['owner'] == _owner &&
            saved['data'] == original,
        'Reopened entry did not match.');
    _require((await database.queryEntries(_vault, uid: 'another-user')).isEmpty,
        'Another account could read the entry.');

    await database.updateEntry(id, _vault, {...row, 'data': edited},
        uid: _uid, expectedRevision: 1);
    await database.deleteEntry(id, _vault, uid: _uid);
    final trashed = await database.queryTrash(_vault, _uid, expired: false);
    _require(trashed.single['data'] == edited, 'Trash lost the entry data.');
    await database.restoreEntry(id, _vault, _uid);
    final pending = await database.pending(_uid, _vault);
    _require(pending.length == 4 && pending[2]['trash'] == 1,
        'Pending changes were lost or reordered.');
    final payload = jsonDecode(pending.last['payload'] as String) as Map;
    final sharedFields = payload['data'] as Map;
    _require(
        payload['category'] == kPersonalAccountsCategory &&
            sharedFields[kPersonalAccountNameField] == 'Disposable website' &&
            sharedFields['Password'] == _edited &&
            !sharedFields.containsKey(CredentialFields.previousPasswordKey),
        'The sync payload did not preserve the existing password-history rule.');

    final remote = {...row};
    remote.remove('vaultId');
    _require(
        await database.applyRemote(
            _uid, _vault, 'remote-id', 1, {...remote, 'data': original}),
        'Remote insert failed.');
    _require(
        await database.applyRemote(_uid, _vault, 'remote-id', 2, {
          ...remote,
          'data': jsonEncode({'Password': _downloaded})
        }),
        'Remote update failed.');
    final visible = await database.queryEntries(_vault, uid: _uid);
    _require(
        visible.length == 2 &&
            visible.any((r) => r['data'] == edited) &&
            visible.any((r) => (r['data'] as String).contains(_downloaded)),
        'Restored or downloaded entries could not be opened.');

    await for (final artifact in directory.list()) {
      if (artifact is! File || !artifact.path.startsWith(file.path)) continue;
      final bytes = latin1.decode(await artifact.readAsBytes());
      for (final marker in [
        _owner,
        _password,
        _previous,
        _edited,
        _downloaded
      ]) {
        _require(
            !bytes.contains(marker), 'SQLite contains readable test data.');
      }
    }

    final held = await keyFile.rename('${keyFile.path}.held');
    try {
      try {
        await database.insertEntry({...row, 'data': original}, uid: _uid);
        throw StateError('The database accepted a write without the key.');
      } on FileSystemException {
        _require(!await keyFile.exists(), 'The app replaced the missing key.');
      }
    } finally {
      await held.rename(keyFile.path);
    }
    _require((await database.queryEntries(_vault, uid: _uid)).length == 2,
        'Losing access to the key changed stored data.');
  } finally {
    await database.close();
  }
}

void _require(bool condition, String failure) {
  if (!condition) throw StateError(failure);
}
