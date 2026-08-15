import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../features/auth/auth_gate_screen.dart';
import '../../models/family_vault.dart';
import '../../models/vault_join_request.dart';
import '../../models/vault_member.dart';
import '../../navigation/app_router.dart';
import '../../repositories/vault_repository.dart';
import '../../services/auth_service.dart';
import '../../services/vault_lock_controller.dart';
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

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  Future<void> _loadAll() async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    if (uid == null) return;

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final vault = await _vaultRepository.findVaultById(widget.vaultId);
      final members = await _vaultRepository.loadMembers(widget.vaultId);
      final ownMembership = members.where((m) => m.uid == uid).firstOrNull;
      final isOwner = ownMembership?.isOwner ?? false;

      final pendingRequests = isOwner
          ? await _vaultRepository.loadPendingJoinRequests(widget.vaultId)
          : const <VaultJoinRequest>[];

      if (!mounted) return;
      setState(() {
        _vault = vault;
        _members = members;
        _isOwner = isOwner;
        _pendingRequests = pendingRequests;
        _isLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
        _errorMessage = "Couldn't load vault settings. Please try again.";
      });
    }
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
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_errorMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        _errorMessage!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  _buildVaultInfoCard(),
                  const SizedBox(height: 24),
                  _buildMembersSection(),
                  if (_isOwner) ...[
                    const SizedBox(height: 24),
                    _buildPendingRequestsSection(),
                  ],
                  const SizedBox(height: 24),
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.swap_horiz_rounded),
                      title: const Text('Switch Vault'),
                      subtitle: const Text('Create, join, or select a different vault'),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: _handleSwitchVault,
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
