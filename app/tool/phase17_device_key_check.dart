import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:family_vault/services/local_vault_cipher.dart';
import 'package:family_vault/services/local_vault_key_store.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import 'phase17_cipher_check.dart' show verifyCipher;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String status;
  try {
    await _checkDeviceKey();
    status = 'Device key and encryption checks passed.';
  } catch (error, stack) {
    status = 'Device key check failed: ${error.runtimeType}.';
    debugPrintStack(stackTrace: stack);
  }
  debugPrint(status);
  runApp(MaterialApp(
    home: Scaffold(body: Center(child: Text(status))),
  ));
}

Future<void> _checkDeviceKey() async {
  final root = await getTemporaryDirectory();
  final scratch = await root.createTemp('family-vault-phase17-');
  final file = File('${scratch.path}${Platform.pathSeparator}test.key');
  final store = LocalVaultKeyStore(file);
  try {
    try {
      final unexpected = await store.openExisting();
      unexpected.close();
      throw StateError('Missing key was accepted.');
    } on FileSystemException {
      if (await file.exists()) throw StateError('Opening created a key.');
    }
    await store.provisionNew();
    final first = await store.openExisting();
    final List<int> encrypted;
    try {
      await verifyCipher(first);
      encrypted = await first.encrypt(utf8.encode('synthetic fixture'),
          purpose: VaultCipherPurpose.entry,
          uid: 'test-user',
          vaultId: 'test-vault',
          recordId: 'test-entry');
    } finally {
      first.close();
    }
    // The protector must return the same key after closing the cipher.
    final reopened = await store.openExisting();
    try {
      final result = await reopened.decrypt(Uint8List.fromList(encrypted),
          purpose: VaultCipherPurpose.entry,
          uid: 'test-user',
          vaultId: 'test-vault',
          recordId: 'test-entry');
      if (utf8.decode(result) != 'synthetic fixture') {
        throw StateError(
            'A reopened device key could not decrypt the fixture.');
      }
    } finally {
      reopened.close();
    }
  } finally {
    if (await file.exists()) await file.delete();
    await scratch.delete();
  }
}
