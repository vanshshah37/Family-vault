import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file_selector/file_selector.dart';
import 'package:path_provider/path_provider.dart';

import 'local_vault_cipher.dart';
import 'local_vault_key_store.dart';

typedef AttachmentOwner = ({String uid, String vault, int id});
typedef AttachmentPreview = ({String extension, Uint8List bytes});

/// Stores a single attachment outside entry JSON and the sync database.
class LocalAttachmentStore {
  const LocalAttachmentStore({this.support, this.keyStore});

  static LocalAttachmentStore _instance = const LocalAttachmentStore();
  static LocalAttachmentStore get instance => _instance;

  static void activateEncrypted(
      Directory support, LocalVaultKeyStore keyStore) {
    _instance = LocalAttachmentStore(support: support, keyStore: keyStore);
  }

  final Directory? support;
  final LocalVaultKeyStore? keyStore;

  static const _extensions = ['pdf', 'png', 'jpg', 'jpeg'];
  static const _sealedFile = 'attachment.vault';

  Future<Directory> _root({required bool encrypted}) async {
    final root = support ?? await getApplicationSupportDirectory();
    return Directory(
        _join(root.path, encrypted ? 'attachments-encrypted' : 'attachments'));
  }

  static String _join(String parent, String name) =>
      '$parent${Platform.pathSeparator}$name';
  static String _bucket(AttachmentOwner owner) => sha256
      .convert(utf8.encode(jsonEncode([owner.uid, owner.vault, owner.id])))
      .toString();

  Future<Directory> _directory(String uid, String vaultId, int entryId) async {
    final root = await _root(encrypted: keyStore != null);
    return Directory(
        _join(root.path, _bucket((uid: uid, vault: vaultId, id: entryId))));
  }

  Stream<File> _files(Directory directory,
      {bool includeRecoveredParts = false}) async* {
    for (final name in keyStore == null
        ? [for (final extension in _extensions) 'attachment.$extension']
        : [
            _sealedFile,
            for (var index = 0;
                index < _extensions.length * (includeRecoveredParts ? 2 : 1);
                index++)
              'attachment.$index.vault'
          ]) {
      final file = File(_join(directory.path, name));
      if (await file.exists()) yield file;
    }
  }

  Future<File?> find(String uid, String vaultId, int entryId) async {
    final directory = await _directory(uid, vaultId, entryId);
    File? latest;
    DateTime? timestamp;
    await for (final file in _files(directory)) {
      if (file.uri.pathSegments.last == _sealedFile) return file;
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
    if (keyStore != null) {
      final file = File(_join(directory.path, _sealedFile));
      final owner = (uid: uid, vault: vaultId, id: entryId);
      await _withCipher((cipher) async {
        await _writeSealed(cipher, file, owner, '$entryId:new', extension,
            await selected.readAsBytes());
      });
      await for (final old in _files(directory, includeRecoveredParts: true)) {
        if (old.path != file.path) await old.delete();
      }
      return;
    }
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

  Future<AttachmentPreview> read(
      String uid, String vaultId, int entryId) async {
    final file = await find(uid, vaultId, entryId);
    if (file == null) throw StateError('The attachment is missing.');
    final name = file.uri.pathSegments.last;
    if (keyStore == null) {
      return (extension: name.split('.').last, bytes: await file.readAsBytes());
    }
    final slot = name == _sealedFile ? 'new' : name.split('.')[1];
    return _withCipher((cipher) => _readSealed(cipher, file,
        (uid: uid, vault: vaultId, id: entryId), '$entryId:$slot'));
  }

  Future<void> remove(String uid, String vaultId, int entryId) async {
    await for (final file in _files(await _directory(uid, vaultId, entryId),
        includeRecoveredParts: true)) {
      await file.delete();
    }
  }

  Future<T> _withCipher<T>(Future<T> Function(LocalVaultCipher) action) async {
    final cipher = await keyStore!.openExisting();
    try {
      return await action(cipher);
    } finally {
      cipher.close();
    }
  }

  Future<void> _writeSealed(
      LocalVaultCipher cipher,
      File file,
      AttachmentOwner? owner,
      String record,
      String extension,
      Uint8List bytes) async {
    final plain = Uint8List(bytes.length + 1)
      ..[0] = _extensions.indexOf(extension)
      ..setAll(1, bytes);
    final staging = File('${file.path}.part');
    try {
      final sealed = await cipher.encrypt(plain,
          purpose: owner == null
              ? VaultCipherPurpose.unassignedAttachment
              : VaultCipherPurpose.attachment,
          uid: owner?.uid ?? 'unassigned',
          vaultId: owner?.vault ?? 'unassigned',
          recordId: record);
      await staging.writeAsBytes(sealed, flush: true);
      await staging.rename(file.path);
    } finally {
      plain.fillRange(0, plain.length, 0);
      bytes.fillRange(0, bytes.length, 0);
      if (await staging.exists()) await staging.delete();
    }
  }

  Future<AttachmentPreview> _readSealed(LocalVaultCipher cipher, File file,
      AttachmentOwner? owner, String record) async {
    final plain = await cipher.decrypt(await file.readAsBytes(),
        purpose: owner == null
            ? VaultCipherPurpose.unassignedAttachment
            : VaultCipherPurpose.attachment,
        uid: owner?.uid ?? 'unassigned',
        vaultId: owner?.vault ?? 'unassigned',
        recordId: record);
    try {
      if (plain.isEmpty || plain.first >= _extensions.length) {
        throw const FormatException('Invalid encrypted attachment type.');
      }
      return (
        extension: _extensions[plain.first],
        bytes: Uint8List(plain.length - 1)
          ..setRange(0, plain.length - 1, plain, 1),
      );
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  /// Stages every recognized legacy file. On a later pass, remove each source
  /// only after decrypting its durable copy and checking the contents.
  Future<void> migrateLegacy(Iterable<AttachmentOwner> owners,
      {required bool removeVerifiedSources}) async {
    final legacy = await _root(encrypted: false);
    if (!await legacy.exists()) return;
    final encrypted = await _root(encrypted: true);
    final buckets = {for (final owner in owners) _bucket(owner): owner};
    final hashPattern = RegExp(r'^[a-f0-9]{64}$');
    await _withCipher((cipher) async {
      await for (final group in legacy.list(followLinks: false)) {
        final hash =
            group.uri.pathSegments.where((part) => part.isNotEmpty).last;
        if (group is! Directory || !hashPattern.hasMatch(hash)) {
          throw const FormatException('Unexpected item in legacy attachments.');
        }
        final owner = buckets[hash];
        final target = Directory(_join(encrypted.path, hash));
        await target.create(recursive: true);
        await for (final source in group.list(followLinks: false)) {
          if (source is! File) {
            throw const FormatException(
                'Unexpected item in legacy attachment folder.');
          }
          final name = source.uri.pathSegments.last;
          final part = name.endsWith('.part');
          final original = part ? name.substring(0, name.length - 5) : name;
          final index =
              _extensions.indexWhere((ext) => original == 'attachment.$ext');
          if (index < 0) {
            throw const FormatException('Unexpected legacy attachment name.');
          }
          final slot = index + (part ? _extensions.length : 0);
          final destination =
              File(_join(target.path, 'attachment.$slot.vault'));
          final record = '${owner?.id.toString() ?? hash}:$slot';
          final expected = (await _hashFile(source)).toString();
          if (!removeVerifiedSources) {
            await _writeSealed(cipher, destination, owner, record,
                _extensions[index], await source.readAsBytes());
            await destination.setLastModified(await source.lastModified());
          }
          final preview = await _readSealed(cipher, destination, owner, record);
          final matches = preview.extension == _extensions[index] &&
              sha256.convert(preview.bytes).toString() == expected;
          preview.bytes.fillRange(0, preview.bytes.length, 0);
          if (!matches) {
            throw StateError('Legacy attachment verification failed.');
          }
          if (removeVerifiedSources) await source.delete();
        }
        if (removeVerifiedSources) await group.delete();
      }
      if (removeVerifiedSources) await legacy.delete();
    });
  }

  Future<Digest> _hashFile(File file) => sha256.bind(file.openRead()).single;
}
