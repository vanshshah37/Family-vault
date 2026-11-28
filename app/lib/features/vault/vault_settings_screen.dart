import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../features/auth/auth_gate_screen.dart';
import '../entries/recycle_bin_screen.dart';
import '../../models/family_vault.dart';
import '../../models/vault_join_request.dart';
import '../../models/vault_member.dart';
import '../../navigation/app_router.dart';
import '../../repositories/vault_repository.dart';
import '../../services/auth_service.dart';
import '../../services/vault_lock_controller.dart';
import 'join_vault_screen.dart';
import 'vault_gate_screen.dart';

/// Single vault-management surface reached via the one approved
/// Dashboard AppBar action (final design item 4 — renamed from
/// "Members" to "Vault Settings"). Combines:
///
/// - Vault Name + Vault ID + Copy
/// - Members (owner sees Remove per row)
/// - Pending Join Requests (owner only, Accept/Reject)
/// - Sign Out
class VaultSettingsScreen extends StatefulWidget {
  const VaultSettingsScreen({super.key, required this.vaultId});

  final String vaultId;

  @override
  State<VaultSettingsScreen> createState() => _VaultSettingsScreenState();
}

class _VaultSettingsScreenState extends State<VaultSettingsScreen> {
  final VaultRepository _vaultRepository = VaultRepository();
  final AuthService _authService = AuthService();

  bool _isLoading = true;
  String? _errorMessage;

  FamilyVault? _vault;
  bool _isOwner = false;
  List<VaultMember> _members = const [];
  List<VaultJoinRequest> _pendingRequests = const [];
  bool _isVaultActionInProgress = false;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    if (!mounted) return;
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) {
      setState(() {
        _isLoading = false;
        _errorMessage = 'Sign in to load vault members and requests.';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final (vault, members, isOwner, pendingRequests) =
          await _loadCloudSettings(uid).timeout(const Duration(seconds: 6));

      if (!mounted) return;
      setState(() {
        _vault = vault;
        _members = members;
        _isOwner = isOwner;
        _pendingRequests = pendingRequests;
        _isLoading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        final connectionIssue = error is TimeoutException ||
            (error is FirebaseException &&
                const ['unavailable', 'deadline-exceeded']
                    .contains(error.code));
        _errorMessage = connectionIssue
            ? 'Connect to the internet to load members and requests.'
            : "Couldn't load members and requests.";
      });
    }
  }

  Future<(FamilyVault?, List<VaultMember>, bool, List<VaultJoinRequest>)>
      _loadCloudSettings(String uid) async {
    final (vault, members) = await (
      _vaultRepository.findVaultById(widget.vaultId),
      _vaultRepository.loadMembers(widget.vaultId),
    ).wait;
    final ownMembership = members.where((m) => m.uid == uid).firstOrNull;
    final isOwner = ownMembership?.isOwner ?? false;
    final requests = isOwner
        ? await _vaultRepository.loadPendingJoinRequests(widget.vaultId)
        : const <VaultJoinRequest>[];
    return (vault, members, isOwner, requests);
  }

  void _copyVaultId() {
    Clipboard.setData(ClipboardData(text: widget.vaultId));
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Vault ID copied')),
    );
  }

  Future<void> _acceptRequest(VaultJoinRequest request) async {
    try {
      await _vaultRepository.acceptJoinRequest(
        vaultId: widget.vaultId,
        requestUid: request.uid,
        requestDisplayName: request.displayName,
      );
      if (mounted) _loadAll();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't accept the request.")),
      );
    }
  }

  Future<void> _rejectRequest(VaultJoinRequest request) async {
    try {
      await _vaultRepository.rejectJoinRequest(
        vaultId: widget.vaultId,
        requestUid: request.uid,
      );
      if (mounted) _loadAll();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't reject the request.")),
      );
    }
  }

  Future<void> _removeMember(VaultMember member) async {
    try {
      await _vaultRepository.removeMember(
        vaultId: widget.vaultId,
        memberUid: member.uid,
      );
      if (mounted) _loadAll();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text("Couldn't remove that member.")),
      );
    }
  }

  /// Bug fix: restores the ability to reach vault selection again from
  /// inside an active vault — no path back to [VaultGateScreen] existed
  /// anywhere except signing out entirely. Re-runs the membership query
  /// fresh (so a newly created/joined vault, or a newly accepted join
  /// request, is picked up immediately) without touching Firebase auth
  /// state at all — signing out and this are two distinct actions.
  void _handleSwitchVault() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => VaultGateScreen(
          uid: user.uid,
          displayName: user.displayName ?? 'Family Member',
          showSelection: true,
        ),
      ),
      (route) => false,
    );
  }

  Future<void> _handleLeaveVault() async {
    if (_isOwner || _isVaultActionInProgress) return;

    final shouldLeave = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Leave Vault?'),
        content: const Text(
          'You will lose access to this vault. The vault and its other members '
          'will not be affected. Your local credentials will not be deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Leave Vault'),
          ),
        ],
      ),
    );

    if (shouldLeave != true || !mounted) return;

    setState(() => _isVaultActionInProgress = true);

    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) {
        throw StateError('You are not signed in.');
      }

      await _vaultRepository.leaveVault(
        vaultId: widget.vaultId,
        uid: uid,
      );

      if (!mounted) return;
      _returnToVaultGate();
    } catch (error) {
      if (!mounted) return;
      setState(() => _isVaultActionInProgress = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Couldn\'t leave this vault: $error')),
      );
    }
  }

  Future<void> _handleDeleteVault() async {
    if (!_isOwner || _isVaultActionInProgress) return;

    final controller = TextEditingController();

    final shouldDelete = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            title: const Text('Delete Entire Vault?'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'This permanently deletes the vault, its members, and '
                  'pending join requests. This action cannot be undone.',
                ),
                const SizedBox(height: 16),
                const Text('Type DELETE to confirm.'),
                const SizedBox(height: 8),
                TextField(
                  controller: controller,
                  autofocus: true,
                  textCapitalization: TextCapitalization.characters,
                  onChanged: (_) => setDialogState(() {}),
                  decoration: const InputDecoration(
                    border: OutlineInputBorder(),
                    hintText: 'DELETE',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: controller.text.trim() == 'DELETE'
                    ? () => Navigator.of(dialogContext).pop(true)
                    : null,
                child: const Text('Delete Vault'),
              ),
            ],
          ),
        );
      },
    );

    controller.dispose();

    if (shouldDelete != true || !mounted) return;

    setState(() => _isVaultActionInProgress = true);

    try {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (uid == null) {
        throw StateError('You are not signed in.');
      }

      await _vaultRepository.deleteVault(
        vaultId: widget.vaultId,
        ownerUid: uid,
      );

      if (!mounted) return;
      _returnToVaultGate();
    } catch (error) {
      if (!mounted) return;
      setState(() => _isVaultActionInProgress = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Couldn\'t delete this vault: $error')),
      );
    }
  }

  void _returnToVaultGate() {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(
        builder: (_) => VaultGateScreen(
          uid: user.uid,
          displayName: user.displayName ?? 'Family Member',
        ),
      ),
      (route) => false,
    );
  }

  Future<void> _signOut() async {
    await _authService.signOut();
    // Phase 13: explicit safety net alongside VaultSecurityOverlay's
    // own authStateChanges listener (which also calls lock() when it
    // observes a sign-out) — per the approved decision that logging
    // out of Firebase must always clear the unlocked session. Belt
    // and suspenders: harmless if VaultSecurityOverlay's listener
    // already handled it by the time this line runs.
    VaultLockController.instance.lock();
    if (!mounted) return;
    // Bug fix: this previously pushed a bare SignInScreen() directly.
    // SignInScreen does nothing itself after a successful sign-in — it
    // relies entirely on AuthGateScreen's StreamBuilder reacting to the
    // auth-state change and swapping to VaultGateScreen. But
    // AuthGateScreen only ever exists once, as the app's initial route
    // (MaterialApp's `home:`) — VaultGateScreen's own earlier
    // pushReplacement() already replaced it with HomeScreen the first
    // time this vault was opened. Combined with `(route) => false`
    // here removing every remaining route, AuthGateScreen ends up gone
    // from the Navigator entirely, leaving a "dead" SignInScreen that
    // nothing can ever navigate away from on a later sign-in — the
    // user would appear permanently stuck outside any vault. Pushing
    // AuthGateScreen itself (instead of SignInScreen directly) restores
    // that reactive listener, so signing back in correctly reaches
    // VaultGateScreen again.
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const AuthGateScreen()),
      (route) => false,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Vault Settings')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            _buildVaultInfoCard(),
            const SizedBox(height: 24),
            if (_isLoading)
              const LinearProgressIndicator()
            else if (_errorMessage != null)
              ListTile(
                title: Text(_errorMessage!),
                trailing: TextButton(
                  onPressed: _loadAll,
                  child: const Text('Retry'),
                ),
              )
            else ...[
              _buildMembersSection(),
              if (_isOwner) ...[
                const SizedBox(height: 24),
                _buildPendingRequestsSection(),
              ],
            ],
            const SizedBox(height: 24),
            Card(
              child: ListTile(
                leading: const Icon(Icons.swap_horiz_rounded),
                title: const Text('Switch Vault'),
                subtitle: const Text('Choose a vault you already belong to'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: _handleSwitchVault,
              ),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.group_add_outlined),
                title: const Text('Join another vault'),
                subtitle: const Text('Send a request using its Vault ID'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(builder: (_) => const JoinVaultScreen()),
                ),
              ),
            ),
            const SizedBox(height: 24),
            Card(
              child: ListTile(
                leading: const Icon(Icons.security_rounded),
                title: const Text('Security'),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => AppRouter.openSecuritySettings(context),
              ),
            ),
            Card(
              child: ListTile(
                leading: const Icon(Icons.restore_from_trash_outlined),
                title: const Text('Recycle Bin'),
                subtitle:
                    const Text('Restore entries deleted in the last 30 days'),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                      builder: (_) =>
                          RecycleBinScreen(vaultId: widget.vaultId)),
                ),
              ),
            ),
            const SizedBox(height: 24),
            if (!_isLoading && _errorMessage == null)
              Card(
                child: Column(
                  children: [
                    if (!_isOwner)
                      ListTile(
                        leading: const Icon(Icons.exit_to_app_rounded),
                        title: const Text('Leave Vault'),
                        subtitle: const Text(
                          'Remove your access to this vault',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        enabled: !_isVaultActionInProgress,
                        onTap: _handleLeaveVault,
                      ),
                    if (_isOwner)
                      ListTile(
                        leading: Icon(
                          Icons.delete_forever_rounded,
                          color: Theme.of(context).colorScheme.error,
                        ),
                        title: Text(
                          'Delete Vault',
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                        subtitle: const Text(
                          'Permanently delete this entire vault',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        enabled: !_isVaultActionInProgress,
                        onTap: _handleDeleteVault,
                      ),
                  ],
                ),
              ),
            if (_isVaultActionInProgress)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: Center(child: CircularProgressIndicator()),
              ),
            const SizedBox(height: 32),
            OutlinedButton.icon(
              onPressed: _signOut,
              icon: const Icon(Icons.logout_rounded),
              label: const Text('Sign Out'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildVaultInfoCard() {
    final vault = _vault;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              vault?.name ?? '—',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            Text('Vault ID', style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: SelectableText(
                    widget.vaultId,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.copy_rounded),
                  tooltip: 'Copy Vault ID',
                  onPressed: _copyVaultId,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMembersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Members', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 12),
        for (final member in _members)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text(member.displayName),
              subtitle: Text(member.isOwner ? 'Owner' : 'Member'),
              trailing: (_isOwner && !member.isOwner)
                  ? IconButton(
                      icon: const Icon(Icons.person_remove_rounded),
                      tooltip: 'Remove member',
                      onPressed: () => _removeMember(member),
                    )
                  : null,
            ),
          ),
      ],
    );
  }

  Widget _buildPendingRequestsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Pending Join Requests',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 12),
        if (_pendingRequests.isEmpty)
          Text(
            'No pending requests.',
            style: Theme.of(context).textTheme.bodyMedium,
          )
        else
          for (final request in _pendingRequests)
            Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(request.displayName),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      icon: const Icon(Icons.check_rounded),
                      tooltip: 'Accept',
                      onPressed: () => _acceptRequest(request),
                    ),
                    IconButton(
                      icon: const Icon(Icons.close_rounded),
                      tooltip: 'Reject',
                      onPressed: () => _rejectRequest(request),
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
