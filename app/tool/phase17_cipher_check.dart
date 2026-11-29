import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:family_vault/services/local_vault_cipher.dart';

Future<void> verifyCipher(LocalVaultCipher cipher) async {
  const purpose = VaultCipherPurpose.entry;
  final message = utf8.encode('disposable-vault-test-password');
  const uid = 'test-user';
  const vault = 'test-vault';
  const id = 'test-entry';
  Future<Uint8List> seal() => cipher.encrypt(message,
      purpose: purpose, uid: uid, vaultId: vault, recordId: id);
  Future<List<int>> open(Uint8List data,
          {String account = uid,
          String vaultId = vault,
          String recordId = id,
          VaultCipherPurpose kind = purpose}) =>
      cipher.decrypt(data,
          purpose: kind, uid: account, vaultId: vaultId, recordId: recordId);

  final first = await seal();
  final second = await seal();
  if (base64.encode(first) == base64.encode(second)) {
    throw StateError('Ciphertext was repeated.');
  }
  if (utf8.decode(await open(first)) != utf8.decode(message)) {
    throw StateError('Round-trip failed.');
  }
  final damaged = Uint8List.fromList(first)..[20] ^= 1;
  for (final failure in <Future<List<int>> Function()>[
    () => open(damaged),
    () => open(first, account: 'other-account'),
    () => open(first, vaultId: 'other-vault'),
    () => open(first, recordId: 'other-record'),
    () => open(first, kind: VaultCipherPurpose.pendingChange),
  ]) {
    try {
      await failure();
    } on SecretBoxAuthenticationError {
      continue;
    }
    throw StateError('Ciphertext was accepted outside its original context.');
  }
}

Future<void> main() async {
  final cipher = LocalVaultCipher(Uint8List.fromList(List.filled(32, 42)));
  try {
    await verifyCipher(cipher);
    stdout.writeln('Phase 17 cipher check passed.');
  } finally {
    cipher.close();
  }
}
