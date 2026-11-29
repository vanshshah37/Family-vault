import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

enum VaultCipherPurpose {
  entry,
  pendingChange,
  attachment,
  unassignedEntry,
  unassignedAttachment,
}

/// A short-lived cipher for data persisted locally. The caller closes it
/// after the storage operation and must not reuse it after locking.
final class LocalVaultCipher {
  LocalVaultCipher(Uint8List key) : _key = _copyKey(key);

  static const _version = 1;
  static const _nonceLength = 12;
  static const _tagLength = 16;
  static final _algorithm = AesGcm.with256bits(nonceLength: _nonceLength);
  final SecretKeyData _key;

  static SecretKeyData _copyKey(Uint8List key) {
    if (key.length != 32) throw ArgumentError('Invalid local encryption key.');
    return SecretKeyData(Uint8List.fromList(key), overwriteWhenDestroyed: true);
  }

  List<int> _associatedData(
      VaultCipherPurpose purpose, String uid, String vaultId, String recordId) {
    if (uid.isEmpty || vaultId.isEmpty || recordId.isEmpty) {
      throw ArgumentError('Encryption requires an account, vault, and record.');
    }
    return utf8.encode(jsonEncode(
      ['family-vault-local', _version, purpose.name, uid, vaultId, recordId],
    ));
  }

  Future<Uint8List> encrypt(
    List<int> plaintext, {
    required VaultCipherPurpose purpose,
    required String uid,
    required String vaultId,
    required String recordId,
  }) async {
    final box = await _algorithm.encrypt(
      plaintext,
      secretKey: _key,
      aad: _associatedData(purpose, uid, vaultId, recordId),
    );
    final output = Uint8List(
        1 + box.nonce.length + box.cipherText.length + box.mac.bytes.length);
    output[0] = _version;
    output.setAll(1, box.nonce);
    output.setAll(1 + box.nonce.length, box.cipherText);
    output.setAll(1 + box.nonce.length + box.cipherText.length, box.mac.bytes);
    return output;
  }

  Future<List<int>> decrypt(
    Uint8List encrypted, {
    required VaultCipherPurpose purpose,
    required String uid,
    required String vaultId,
    required String recordId,
  }) {
    if (encrypted.length < 1 + _nonceLength + _tagLength ||
        encrypted.first != _version) {
      throw const FormatException(
          'Unknown or incomplete encrypted vault data.');
    }
    final box = SecretBox.fromConcatenation(
      Uint8List.sublistView(encrypted, 1),
      nonceLength: _nonceLength,
      macLength: _tagLength,
      copy: false,
    );
    return _algorithm.decrypt(
      box,
      secretKey: _key,
      aad: _associatedData(purpose, uid, vaultId, recordId),
    );
  }

  void close() => _key.destroy();
}
