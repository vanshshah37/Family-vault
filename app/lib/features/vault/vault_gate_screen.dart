import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../features/home/home_screen.dart';
import '../../models/user_profile.dart';
import '../../repositories/vault_repository.dart';
import 'create_vault_screen.dart';
import 'join_vault_screen.dart';
import 'vault_selection_screen.dart';

/// Resolves how many vaults the signed-in user belongs to and routes
/// accordingly:
///
/// - 0 memberships → shows Create/Join.
/// - 1 membership → opens that vault directly.
/// - 2+ memberships → shows vault selection.
///
/// Membership discovery is intentionally performed against Firestore's
/// server through [VaultRepository.loadMemberships]. A failed query is
/// treated as an error, NOT as "zero vaults", so the user can never
/// accidentally create a duplicate vault because of a network/index/rules
/// problem.
class VaultGateScreen extends StatefulWidget {
  const VaultGateScreen({
    super.key,
    required this.uid,
    required this.displayName,
    this.showSelection = false,
  });

  final String uid;
  final String displayName;
  final bool showSelection;

  @override
  State<VaultGateScreen> createState() => _VaultGateScreenState();
}

class _VaultGateScreenState extends State<VaultGateScreen> {
  final VaultRepository _vaultRepository = VaultRepository();

  bool _isLoading = true;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadMemberships();
  }

  Future<void> _loadMemberships() async {
    if (!mounted) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    // Profile data is not required for vault discovery.
    // Save it independently so a profile-write failure can never prevent
    // the membership query from running.
    unawaited(_saveUserProfileBestEffort());

    try {
      final memberships = await _vaultRepository.loadMemberships(widget.uid);

      if (!mounted) return;

      if (memberships.length == 1 && !widget.showSelection) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => HomeScreen(
              vaultId: memberships.first.vault.vaultId,
            ),
          ),
        );
        return;
      }

      if (memberships.isNotEmpty) {
        Navigator.of(context).pushReplacement(
          MaterialPageRoute(
            builder: (_) => VaultSelectionScreen(
              memberships: memberships,
            ),
          ),
        );
        return;
      }

      // IMPORTANT:
      // Only this path means the query successfully returned zero
      // memberships. An exception must never reach this UI.
      setState(() {
        _isLoading = false;
        _errorMessage = null;
      });
    } catch (error, stackTrace) {
      debugPrint('Family Vault: membership query failed.');
      debugPrint('UID: ${widget.uid}');
      debugPrint('Error: $error');
      debugPrint('$stackTrace');

      if (!mounted) return;

      setState(() {
        _isLoading = false;
        _errorMessage = 'Couldn\'t load your vault memberships.\n\n$error';
      });
    }
  }

  Future<void> _saveUserProfileBestEffort() async {
    try {
      final user = FirebaseAuth.instance.currentUser;
      if (user == null) return;

      await _vaultRepository.saveUserProfile(
        UserProfile.fromFirebaseUser(
          uid: user.uid,
          displayName: user.displayName,
          email: user.email,
          photoUrl: user.photoURL,
        ),
      );
    } catch (error) {
      debugPrint(
        'Family Vault: failed to save user profile — $error',
      );
    }
  }

  Future<void> _openCreateVault() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => CreateVaultScreen(
          ownerUid: widget.uid,
          ownerDisplayName: widget.displayName,
        ),
      ),
    );

    if (mounted) {
      _loadMemberships();
    }
  }

  Future<void> _openJoinVault() async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const JoinVaultScreen(),
      ),
    );

    if (mounted) {
      _loadMemberships();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        body: SafeArea(
          child: Center(
            child: CircularProgressIndicator(),
          ),
        ),
      );
    }

    // NEVER show Create/Join when membership discovery failed.
    if (_errorMessage != null) {
      return Scaffold(
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.cloud_off_rounded,
                    size: 48,
                    color: Theme.of(context).colorScheme.error,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'Unable to load your vaults',
                    style: Theme.of(context).textTheme.titleLarge,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _errorMessage!,
                    style: Theme.of(context).textTheme.bodyMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 24),
                  ElevatedButton(
                    onPressed: _loadMemberships,
                    child: const Text('Try Again'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    // We reach this section ONLY when Firestore successfully returned
    // zero memberships.
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Welcome to Family Vault',
                  style: Theme.of(context).textTheme.titleLarge,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 8),
                Text(
                  "You're not part of a vault yet.",
                  style: Theme.of(context).textTheme.bodyMedium,
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 24),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    onPressed: _openCreateVault,
                    child: const Text('Create New Vault'),
                  ),
                ),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton(
                    onPressed: _openJoinVault,
                    child: const Text('Join Existing Vault'),
                  ),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _loadMemberships,
                  child: const Text('Refresh'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
