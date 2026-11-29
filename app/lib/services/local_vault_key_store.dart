import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';

import 'local_vault_cipher.dart';

/// Stores only a platform-wrapped key. Creation is an explicit provisioning
/// step. Opening an existing store never creates or replaces its key.
final class LocalVaultKeyStore {
  const LocalVaultKeyStore(this.wrappedKeyFile);

  final File wrappedKeyFile;
  static const _platform = MethodChannel('family_vault/device_key');
  static const _version = 1;
  static const _keySize = 32;
  static const _maxWrappedSize = 16384;

  Future<void> provisionNew() async {
    final random = Random.secure();
    final bytes = Uint8List.fromList(
      List.generate(_keySize, (_) => random.nextInt(256)),
    );
    try {
      if (await wrappedKeyFile.exists()) {
        throw StateError('The local vault key already exists.');
      }
      final wrapped = await _platform.invokeMethod<Uint8List>('wrap', bytes);
      if (wrapped == null ||
          wrapped.isEmpty ||
          wrapped.length > _maxWrappedSize) {
        throw StateError('The device could not protect the local vault key.');
      }
      await wrappedKeyFile.parent.create(recursive: true);
      // Reserve the path exclusively. An interrupted write leaves an invalid
      // file and fails closed instead of silently replacing another key.
      await wrappedKeyFile.create(exclusive: true);
      await wrappedKeyFile.writeAsBytes([_version, ...wrapped], flush: true);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<LocalVaultCipher> openExisting() async {
    final size = await wrappedKeyFile.length();
    if (size < 2 || size > _maxWrappedSize + 1) {
      throw const FormatException('Invalid local vault key file.');
    }
    final stored = await wrappedKeyFile.readAsBytes();
    if (stored.length != size || stored.first != _version) {
      throw const FormatException('Invalid local vault key file.');
    }
    final bytes = await _platform.invokeMethod<Uint8List>(
      'unwrap',
      Uint8List.sublistView(stored, 1),
    );
    if (bytes == null) {
      throw StateError('The device could not open the local vault key.');
    }
    // Platform replies can be read-only. The cipher owns a separate copy and
    // clears that copy when closed.
    return LocalVaultCipher(bytes);
  }
}
