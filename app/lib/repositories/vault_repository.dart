import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/family_vault.dart';
import '../models/user_profile.dart';
import '../models/vault_join_request.dart';
import '../models/vault_member.dart';
import '../utils/vault_id_generator.dart';

/// Thrown internally when a generated Vault ID candidate already exists.
/// Never escapes [VaultRepository.createVault] — it's caught there and
/// triggers a retry with a fresh candidate.
class _VaultIdCollisionException implements Exception {}

/// Thrown when [VaultRepository.createVault] could not find a free
/// Vault ID within the retry budget.
class VaultIdExhaustedException implements Exception {
  const VaultIdExhaustedException(this.attempts);
  final int attempts;

  @override
  String toString() =>
      'Could not generate a unique Vault ID after $attempts attempts.';
}

/// Bundles a [FamilyVault] with the current user's own [VaultMember]
/// document for that vault. This is a query-result shape only.
class VaultMembership {
  const VaultMembership({required this.vault, required this.member});
  final FamilyVault vault;
  final VaultMember member;
}

/// Cloud data boundary for users / vaults / members / join requests.
class VaultRepository {
  VaultRepository({FirebaseFirestore? firestore})
      : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  Future<void> forgetVerifiedVaults(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('verified_vaults_$uid');
  }

  static const int _maxVaultIdAttempts = 5;
  static const int _maxBatchWrites = 450;

  CollectionReference<Map<String, dynamic>> get _users =>
      _firestore.collection('users');

  CollectionReference<Map<String, dynamic>> get _vaults =>
      _firestore.collection('vaults');

  // ---------------------------------------------------------------------
  // User profile
  // ---------------------------------------------------------------------

  Future<void> saveUserProfile(UserProfile profile) async {
    await _users.doc(profile.uid).set(
          profile.toMap(),
          SetOptions(merge: true),
        );
  }

  // ---------------------------------------------------------------------
  // Membership discovery
  // ---------------------------------------------------------------------

  Future<List<VaultMembership>> loadMemberships(String uid) async {
    final prefs = await SharedPreferences.getInstance();
    final key = 'verified_vaults_$uid';
    try {
      final memberships = await _loadServerMemberships(uid);
      await prefs.setString(
          key,
          jsonEncode([
            for (final membership in memberships)
              {
                'vault': membership.vault.toMap(),
                'member': membership.member.toMap()
              },
          ]));
      return memberships;
    } on FirebaseException catch (error) {
      if (!['unavailable', 'deadline-exceeded'].contains(error.code)) rethrow;
      final cached = prefs.getString(key);
      if (cached == null) rethrow;
      final records = jsonDecode(cached) as List;
      if (records.isEmpty) rethrow;
      return [
        for (final item in records)
          VaultMembership(
            vault: FamilyVault.fromMap(
                Map<String, Object?>.from(item['vault'] as Map)),
            member: VaultMember.fromMap(
                Map<String, Object?>.from(item['member'] as Map)),
          ),
      ];
    }
  }

  Future<List<VaultMembership>> _loadServerMemberships(String uid) async {
    final memberDocs = await _firestore
        .collectionGroup('members')
        .where('uid', isEqualTo: uid)
        .get(const GetOptions(source: Source.server));

    final memberships = <VaultMembership>[];
    for (final memberDoc in memberDocs.docs) {
      final vaultRef = memberDoc.reference.parent.parent;
      if (vaultRef == null) continue;

      final vaultSnap = await vaultRef.get(
        const GetOptions(source: Source.server),
      );
      final data = vaultSnap.data();
      if (data == null || data['deleted'] == true) continue;

      memberships.add(
        VaultMembership(
          vault: FamilyVault.fromMap(data),
          member: VaultMember.fromMap(memberDoc.data()),
        ),
      );
    }

    return memberships;
  }

  // ---------------------------------------------------------------------
  // Vault creation
  // ---------------------------------------------------------------------

  Future<FamilyVault> createVault({
    required String name,
    required String ownerUid,
    required String ownerDisplayName,
  }) async {
    for (var attempt = 1; attempt <= _maxVaultIdAttempts; attempt++) {
      final candidateId = VaultIdGenerator.generate();
      final vaultRef = _vaults.doc(candidateId);

      try {
        return await _firestore.runTransaction<FamilyVault>(
          (transaction) async {
            final DocumentSnapshot<Map<String, dynamic>> existing;
            try {
              existing = await transaction.get(vaultRef);
            } on FirebaseException catch (error) {
              if (error.code != 'permission-denied') rethrow;
              // A random candidate may already belong to another member.
              throw _VaultIdCollisionException();
            }
            if (existing.exists) {
              throw _VaultIdCollisionException();
            }

            final now = DateTime.now().toIso8601String();
            final vault = FamilyVault(
              vaultId: candidateId,
              name: name,
              ownerUid: ownerUid,
              createdAt: now,
            );
            final ownerMember = VaultMember(
              uid: ownerUid,
              displayName: ownerDisplayName,
              role: VaultRole.owner,
              joinedAt: now,
            );

            transaction.set(vaultRef, vault.toMap());
            transaction.set(
              vaultRef.collection('members').doc(ownerUid),
              ownerMember.toMap(),
            );

            return vault;
          },
        );
      } on _VaultIdCollisionException {
        continue;
      }
    }

    throw const VaultIdExhaustedException(_maxVaultIdAttempts);
  }

  // ---------------------------------------------------------------------
  // Vault lookup + join requests
  // ---------------------------------------------------------------------

  Future<FamilyVault?> findVaultById(String vaultId) async {
    final snap = await _vaults.doc(vaultId).get();
    final data = snap.data();
    if (data == null || data['deleted'] == true) return null;
    return FamilyVault.fromMap(data);
  }

  Future<VaultMember?> findMembership({
    required String vaultId,
    required String uid,
  }) async {
    final snap =
        await _vaults.doc(vaultId).collection('members').doc(uid).get();
    if (!snap.exists) return null;
    return VaultMember.fromMap(snap.data()!);
  }

  Future<VaultJoinRequest?> findOwnJoinRequest({
    required String vaultId,
    required String uid,
  }) async {
    final snap =
        await _vaults.doc(vaultId).collection('joinRequests').doc(uid).get();
    if (!snap.exists) return null;
    return VaultJoinRequest.fromMap(snap.data()!);
  }

  Future<void> submitJoinRequest({
    required String vaultId,
    required String uid,
    required String displayName,
  }) async {
    final request = VaultJoinRequest(
      uid: uid,
      displayName: displayName,
      status: JoinRequestStatus.pending,
      requestedAt: DateTime.now().toIso8601String(),
      resolvedAt: null,
    );

    await _vaults
        .doc(vaultId)
        .collection('joinRequests')
        .doc(uid)
        .set(request.toMap());
  }

  // ---------------------------------------------------------------------
  // Owner: pending requests + accept/reject
  // ---------------------------------------------------------------------

  Future<List<VaultJoinRequest>> loadPendingJoinRequests(String vaultId) async {
    final snap = await _vaults
        .doc(vaultId)
        .collection('joinRequests')
        .where('status', isEqualTo: JoinRequestStatus.pending)
        .get();
    return snap.docs.map((d) => VaultJoinRequest.fromMap(d.data())).toList();
  }

  Future<void> acceptJoinRequest({
    required String vaultId,
    required String requestUid,
    required String requestDisplayName,
  }) async {
    final vaultRef = _vaults.doc(vaultId);
    final memberRef = vaultRef.collection('members').doc(requestUid);
    final requestRef = vaultRef.collection('joinRequests').doc(requestUid);

    await _firestore.runTransaction((transaction) async {
      final requested = await transaction.get(requestRef);
      if (requested.data()?['status'] != JoinRequestStatus.pending) {
        throw StateError('This join request is no longer pending.');
      }
      final now = DateTime.now().toIso8601String();
      final newMember = VaultMember(
        uid: requestUid,
        displayName: requestDisplayName,
        role: VaultRole.member,
        joinedAt: now,
      );

      transaction.set(memberRef, newMember.toMap());
      transaction.update(requestRef, {
        'status': JoinRequestStatus.accepted,
        'resolvedAt': now,
      });
    });
  }

  Future<void> rejectJoinRequest({
    required String vaultId,
    required String requestUid,
  }) async {
    await _vaults
        .doc(vaultId)
        .collection('joinRequests')
        .doc(requestUid)
        .update({
      'status': JoinRequestStatus.rejected,
      'resolvedAt': DateTime.now().toIso8601String(),
    });
  }

  // ---------------------------------------------------------------------
  // Members
  // ---------------------------------------------------------------------

  Future<List<VaultMember>> loadMembers(String vaultId) async {
    final snap = await _vaults.doc(vaultId).collection('members').get();
    return snap.docs.map((d) => VaultMember.fromMap(d.data())).toList();
  }

  Future<void> removeMember({
    required String vaultId,
    required String memberUid,
  }) async {
    await _vaults.doc(vaultId).collection('members').doc(memberUid).delete();
  }

  // ---------------------------------------------------------------------
  // Leave / delete vault
  // ---------------------------------------------------------------------

  /// Removes the signed-in user's membership from a vault.
  /// Owners cannot use this operation; ownership must remain with the vault
  /// or the vault must be deleted by the owner.
  Future<void> leaveVault({
    required String vaultId,
    required String uid,
  }) async {
    final membershipRef = _vaults.doc(vaultId).collection('members').doc(uid);
    final membership = await membershipRef.get();

    if (!membership.exists) {
      throw StateError('You are not a member of this vault.');
    }

    final data = membership.data();
    if (data?['role'] == 'owner') {
      throw StateError(
        'The vault owner cannot leave the vault. Delete the vault instead.',
      );
    }

    await membershipRef.delete();
  }

  /// Permanently deletes a vault and all of its member/request documents.
  /// Firestore does not cascade-delete subcollections, so the child
  /// documents are removed explicitly before the top-level vault document.
  Future<void> deleteVault({
    required String vaultId,
    required String ownerUid,
  }) async {
    final vaultRef = _vaults.doc(vaultId);
    final ownerMemberRef = vaultRef.collection('members').doc(ownerUid);

    final ownerMember = await ownerMemberRef.get();
    if (!ownerMember.exists || ownerMember.data()?['role'] != 'owner') {
      throw StateError('Only the vault owner can delete this vault.');
    }
    await vaultRef.update({'deleting': true});

    const server = GetOptions(source: Source.server);
    final membersSnap = await vaultRef.collection('members').get(server);
    final requestsSnap = await vaultRef.collection('joinRequests').get(server);
    final entriesSnap = await vaultRef.collection('entries').get(
          const GetOptions(source: Source.server),
        );

    // Keep the owner's membership until the top-level vault is deleted.
    // That membership is what authorizes the owner-only child cleanup.
    final refsToDelete = <DocumentReference<Map<String, dynamic>>>[
      ...membersSnap.docs
          .where((doc) => doc.id != ownerUid)
          .map((doc) => doc.reference),
      ...requestsSnap.docs.map((doc) => doc.reference),
      ...entriesSnap.docs.map((doc) => doc.reference),
    ];

    for (var start = 0; start < refsToDelete.length; start += _maxBatchWrites) {
      final end =
          (start + _maxBatchWrites).clamp(0, refsToDelete.length).toInt();
      final batch = _firestore.batch();
      for (final ref in refsToDelete.sublist(start, end)) {
        batch.delete(ref);
      }
      await batch.commit();
    }

    final finish = _firestore.batch();
    finish.set(vaultRef, {'vaultId': vaultId, 'deleted': true});
    finish.delete(ownerMemberRef);
    await finish.commit();
  }
}
