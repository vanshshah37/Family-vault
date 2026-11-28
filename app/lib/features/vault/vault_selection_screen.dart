import 'package:flutter/material.dart';

import '../../features/home/home_screen.dart';
import '../../repositories/vault_repository.dart';
import 'join_vault_screen.dart';

/// Shown for multiple memberships or when switching vaults from Settings.
class VaultSelectionScreen extends StatelessWidget {
  const VaultSelectionScreen({super.key, required this.memberships});

  final List<VaultMembership> memberships;

  void _openVault(BuildContext context, VaultMembership membership) {
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => HomeScreen(vaultId: membership.vault.vaultId),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Select Vault')),
      body: SafeArea(
        child: ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: memberships.length + 1,
          itemBuilder: (context, index) {
            if (index == memberships.length) {
              return Card(
                child: ListTile(
                  leading: const Icon(Icons.group_add_outlined),
                  title: const Text('Join another vault'),
                  onTap: () => Navigator.of(context).push<void>(
                    MaterialPageRoute(builder: (_) => const JoinVaultScreen()),
                  ),
                ),
              );
            }
            final membership = memberships[index];
            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: ListTile(
                title: Text(membership.vault.name),
                subtitle: Text(
                  membership.member.isOwner ? 'Owner' : 'Member',
                ),
                trailing: const Icon(Icons.chevron_right_rounded),
                onTap: () => _openVault(context, membership),
              ),
            );
          },
        ),
      ),
    );
  }
}
