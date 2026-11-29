import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:family_vault/database/database_service.dart';
import 'package:family_vault/services/local_attachment_store.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _user = 'fixture-account';
const _vault = 'fixture-vault';
const _password = 'FV-PLAINTEXT-PASSWORD';
const _previous = 'FV-PLAINTEXT-PREVIOUS';
const _note = 'FV-PLAINTEXT-NOTE';
const _owner = 'FV-PLAINTEXT-OWNER';
const _queue = 'FV-PLAINTEXT-PENDING';
const _pdf = 'FV-PLAINTEXT-PDF';
const _unassigned = 'FV-PLAINTEXT-LEGACY';
const _stamp = '2026-01-01T00:00:00.000';

String _path(Directory directory, String name) =>
    '${directory.path}${Platform.pathSeparator}$name';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (Platform.isWindows) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  var status = 'Vault migration and offline previews passed.';
  try {
    final root =
        await (await getTemporaryDirectory()).createTemp('fv-upgrade-');
    try {
      await _check(root);
    } finally {
      await root.delete(recursive: true);
    }
  } catch (error, stack) {
    status = 'Vault migration check failed: $error';
    debugPrintStack(stackTrace: stack);
  }
  debugPrint(status);
  runApp(MaterialApp(home: Scaffold(body: Center(child: Text(status)))));
}

Future<void> _check(Directory root) async {
  final docs = await Directory(_path(root, 'documents')).create();
  final support = await Directory(_path(root, 'support')).create();
  final migration = LocalVaultMigration(docs, support);
  final legacy = await openDatabase(migration.legacyFile.path, version: 6,
      onCreate: (db, version) async {
    await db.execute('''CREATE TABLE entries (
      id INTEGER PRIMARY KEY AUTOINCREMENT, vaultId TEXT, category TEXT NOT NULL,
      owner TEXT NOT NULL, createdAt TEXT NOT NULL, updatedAt TEXT NOT NULL,
      data TEXT NOT NULL, syncId TEXT, syncUid TEXT, revision INTEGER NOT NULL,
      trashedAt INTEGER)''');
    await db.execute('''CREATE TABLE entry_sync_outbox (
      sequence INTEGER PRIMARY KEY AUTOINCREMENT, operationId TEXT NOT NULL,
      accountUid TEXT NOT NULL, vaultId TEXT NOT NULL, syncId TEXT NOT NULL,
      baseRevision INTEGER NOT NULL, payload TEXT, trash INTEGER NOT NULL)''');
    await db.execute('''CREATE TABLE entry_sync_checkpoints (
      accountUid TEXT NOT NULL, vaultId TEXT NOT NULL, seconds INTEGER NOT NULL,
      nanoseconds INTEGER NOT NULL, PRIMARY KEY (accountUid, vaultId))''');
  });
  const template = <String, Object?>{
    'vaultId': _vault,
    'owner': _owner,
    'createdAt': _stamp,
    'updatedAt': _stamp,
    'category': 'Personal',
    'syncUid': _user,
    'revision': 5,
  };
  try {
    await legacy.insert('entries', {
      ...template,
      'id': 12,
      'syncId': 'shared-1',
      'data': jsonEncode(
          {'Password': _password, 'Previous': _previous, 'Note': _note})
    });
    await legacy.insert('entries', {
      ...template,
      'id': 21,
      'category': 'Documents',
      'data': '{}',
      'trashedAt': DateTime.now().millisecondsSinceEpoch
    });
    await legacy.insert('entries',
        {...template, 'id': 22, 'category': 'Documents', 'data': '{}'});
    await legacy.insert('entries', {
      ...template,
      'id': 24,
      'syncUid': null,
      'vaultId': null,
      'data': jsonEncode({'Note': _unassigned})
    });
    await legacy.update('sqlite_sequence', {'seq': 70},
        where: 'name = ?', whereArgs: ['entries']);
    await legacy.insert('entry_sync_outbox', {
      'sequence': 91,
      'operationId': 'pending-1',
      'accountUid': _user,
      'vaultId': _vault,
      'syncId': 'shared-1',
      'baseRevision': 4,
      'trash': 0,
      'payload': jsonEncode({'Note': _queue})
    });
    await legacy.insert('entry_sync_checkpoints', {
      'accountUid': _user,
      'vaultId': _vault,
      'seconds': 42,
      'nanoseconds': 900
    });
  } finally {
    await legacy.close();
  }
  final pdfSource =
      await File(_path(root, 'fixture.pdf')).writeAsBytes(_pdfBytes());
  final png = await _pngBytes();
  final pngSource = await File(_path(root, 'fixture.png')).writeAsBytes(png);
  final oldAttachments = LocalAttachmentStore(support: support);
  await oldAttachments.save(XFile(pdfSource.path), _user, _vault, 21);
  await oldAttachments.save(XFile(pngSource.path), _user, _vault, 22);

  final obstacle =
      await File(_path(Directory(_path(support, 'attachments')), 'unexpected'))
          .writeAsString('temporary test obstacle');
  try {
    await migration.prepare();
    throw StateError('An interrupted staging attempt was accepted.');
  } on FormatException {
    _require(await migration.legacyFile.exists(),
        'Failed staging removed the source database.');
    _require(await oldAttachments.find(_user, _vault, 21) != null,
        'Failed staging removed a source attachment.');
    _require(!await migration.encryptedFile.exists(),
        'Failed staging published the database.');
  } finally {
    await obstacle.delete();
  }

  try {
    await migration.prepare(onProgress: (stage) {
      if (stage == LocalVaultMigrationStage.cleaning) {
        throw const _InterruptedMigration();
      }
    });
    throw StateError('The cleanup interruption did not run.');
  } on _InterruptedMigration {
    _require(
        await migration.legacyFile.exists() &&
            await migration.encryptedFile.exists(),
        'An interrupted cutover did not retain both databases.');
    _require(await oldAttachments.find(_user, _vault, 21) != null,
        'An interrupted cutover removed the source attachment.');
  }
  await migration.prepare();
  final database =
      DatabaseService.encrypted(migration.encryptedFile, migration.keyStore);
  try {
    _require(!await migration.legacyFile.exists(),
        'The plaintext source database remains.');
    _require(await oldAttachments.find(_user, _vault, 21) == null,
        'The plaintext attachment remains.');
    final rows = await database.queryEntries(_vault, uid: _user);
    final account = rows.singleWhere((row) => row['id'] == 12);
    _require(
        rows.length == 2 &&
            account['owner'] == _owner &&
            account['revision'] == 5 &&
            (account['data'] as String).contains(_previous),
        'Entry values or ownership changed.');
    _require(
        (await database.queryTrash(_vault, _user, expired: false))
                .single['id'] ==
            21,
        'The trashed document link changed.');
    final pending = (await database.pending(_user, _vault)).single;
    _require(
        pending['operationId'] == 'pending-1' &&
            pending['sequence'] == 91 &&
            (pending['payload'] as String).contains(_queue),
        'The pending queue changed.');
    _require((await database.syncCheckpoint(_user, _vault))?.seconds == 42,
        'The sync checkpoint changed.');
    final id =
        await database.insertEntry({...template, 'data': '{}'}, uid: _user);
    _require(id == 71, 'The next entry ID was lost.');

    final attachments =
        LocalAttachmentStore(support: support, keyStore: migration.keyStore);
    final pdf = await attachments.read(_user, _vault, 21);
    final picture = await attachments.read(_user, _vault, 22);
    await pdfrxFlutterInitialize();
    final document = await PdfDocument.openData(pdf.bytes,
        sourceName: 'migration-fixture.pdf');
    try {
      final rendered = await document.pages.single.render();
      _require(rendered != null, 'The migrated PDF did not render.');
      rendered?.dispose();
    } finally {
      await document.dispose();
    }
    final codec = await ui.instantiateImageCodec(picture.bytes);
    try {
      final frame = await codec.getNextFrame();
      _require(frame.image.width == 1, 'The migrated image did not render.');
      frame.image.dispose();
    } finally {
      codec.dispose();
    }
    for (final location in [docs, support]) {
      await for (final file
          in location.list(recursive: true, followLinks: false)) {
        if (file is! File || file.path.endsWith('storage.lock')) continue;
        final contents = latin1.decode(await file.readAsBytes());
        for (final marker in [
          _password,
          _previous,
          _note,
          _owner,
          _queue,
          _pdf,
          _unassigned,
          latin1.decode(png)
        ]) {
          _require(!contents.contains(marker),
              'Readable test data remains on disk.');
        }
      }
    }
  } finally {
    await database.close();
    await migration.close();
  }

  final key = migration.keyStore.wrappedKeyFile;
  final hidden = await key.rename('${key.path}.held');
  try {
    var refused = false;
    try {
      await migration.prepare();
    } on StateError {
      refused = true;
    }
    _require(refused, 'An upgrade opened without its device key.');
    _require(!await key.exists() && await migration.encryptedFile.exists(),
        'A missing key changed encrypted storage.');
    _require(!await migration.legacyFile.exists(),
        'A missing key created legacy storage.');
  } finally {
    await hidden.rename(key.path);
    await migration.close();
  }
  await migration.prepare();
  await migration.close();
}

List<int> _pdfBytes() {
  const stream = 'BT /F1 12 Tf 5 40 Td ($_pdf) Tj ET';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 250 100] '
        '/Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Length ${stream.length} >>\nstream\n$stream\nendstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var index = 0; index < objects.length; index++) {
    offsets.add(pdf.length);
    pdf.writeln('${index + 1} 0 obj\n${objects[index]}\nendobj');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.writeln('${offset.toString().padLeft(10, '0')} 00000 n ');
  }
  pdf.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xref\n%%EOF\n');
  return utf8.encode(pdf.toString());
}

Future<List<int>> _pngBytes() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawColor(const ui.Color(0xff285752), ui.BlendMode.src);
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(1, 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

void _require(bool condition, String failure) {
  if (!condition) throw StateError(failure);
}

class _InterruptedMigration implements Exception {
  const _InterruptedMigration();
}
