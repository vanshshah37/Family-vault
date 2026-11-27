import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:open_file/open_file.dart';
import 'package:path_provider/path_provider.dart';

/// Stores a single attachment outside entry JSON and the sync database.
class LocalAttachmentStore {
  const LocalAttachmentStore();

  static const _extensions = ['pdf', 'png', 'jpg', 'jpeg'];

  Future<Directory> _directory(String uid, String vaultId, int entryId) async {
    final root = await getApplicationSupportDirectory();
    final key =
        sha256.convert(utf8.encode(jsonEncode([uid, vaultId, entryId])));
    return Directory('${root.path}${Platform.pathSeparator}attachments'
        '${Platform.pathSeparator}$key');
  }

  Stream<File> _files(Directory directory) async* {
    for (final extension in _extensions) {
      final file = File(
          '${directory.path}${Platform.pathSeparator}attachment.$extension');
      if (await file.exists()) yield file;
    }
  }

  Future<File?> find(String uid, String vaultId, int entryId) async {
    final directory = await _directory(uid, vaultId, entryId);
    File? latest;
    DateTime? timestamp;
    await for (final file in _files(directory)) {
      final modified = await file.lastModified();
      if (timestamp == null || modified.isAfter(timestamp)) {
        latest = file;
        timestamp = modified;
      }
    }
    return latest;
  }

  Future<bool> pick(String uid, String vaultId, int entryId) async {
    final selected = await select();
    if (selected == null) return false;
    await save(selected, uid, vaultId, entryId);
    return true;
  }

  Future<XFile?> select() async {
    final selected = await openFile(acceptedTypeGroups: const [
      XTypeGroup(label: 'PDF and images', extensions: _extensions),
    ]);
    if (selected != null) _extensionOf(selected);
    return selected;
  }

  String _extensionOf(XFile selected) {
    final extension = selected.name.split('.').last.toLowerCase();
    if (!_extensions.contains(extension)) {
      throw const FormatException('Select a PDF, PNG, or JPEG file.');
    }
    return extension;
  }

  Future<void> save(
      XFile selected, String uid, String vaultId, int entryId) async {
    final extension = _extensionOf(selected);
    final directory = await _directory(uid, vaultId, entryId);
    await directory.create(recursive: true);
    final target =
        '${directory.path}${Platform.pathSeparator}attachment.$extension';
    final staging = File('$target.part');
    try {
      final sink = staging.openWrite();
      try {
        await sink.addStream(selected.openRead());
      } finally {
        await sink.close();
      }
      await staging.rename(target);
      await for (final file in _files(directory)) {
        if (file.path != target) await file.delete();
      }
    } finally {
      if (await staging.exists()) await staging.delete();
    }
  }

  Future<void> open(String uid, String vaultId, int entryId) async {
    final file = await find(uid, vaultId, entryId);
    if (file == null) throw StateError('The attachment is missing.');
    final result = await OpenFile.open(file.path);
    if (result.type != ResultType.done) {
      throw StateError('No viewer could open the attachment.');
    }
  }

  Future<void> remove(String uid, String vaultId, int entryId) async {
    await for (final file in _files(await _directory(uid, vaultId, entryId))) {
      await file.delete();
    }
  }
}
