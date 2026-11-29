import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../../services/vault_lock_controller.dart';
import '../../utils/member_display_name.dart';
import '../vault/vault_gate_screen.dart';
import 'sign_in_screen.dart';

/// The new `home:` of [FamilyVaultApp] (Phase 11 design item 15).
///
/// Listens to `FirebaseAuth.instance.authStateChanges()` to decide, on
/// launch, whether to show [SignInScreen] or [VaultGateScreen]. Deeper
/// navigation (into a vault's Dashboard, vault selection, etc.)
/// deliberately replaces this screen's route entirely via
/// `pushReplacement`/`pushAndRemoveUntil` rather than relying on this
/// StreamBuilder to keep reacting once inside the app — sign-out is
/// always an explicit user action (from [VaultSettingsScreen]) that
/// explicitly navigates back to a fresh [SignInScreen], consistent with
/// this project's exclusive `Navigator.push`/`pop` navigation pattern
/// (no named routes, no ambient global auth listener driving navigation
/// deep in the stack).
class AuthGateScreen extends StatefulWidget {
  const AuthGateScreen({super.key});

  @override
  State<AuthGateScreen> createState() => _AuthGateScreenState();
}

class _AuthGateScreenState extends State<AuthGateScreen> {
  final _users = FirebaseAuth.instance.userChanges();
  String? _skipNameForUid;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: _users,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        final user = snapshot.data;
        if (user == null) {
          return const SignInScreen();
        }

        return ValueListenableBuilder<VaultLockState>(
          valueListenable: VaultLockController.instance.state,
          builder: (context, lockState, _) {
            if (lockState != VaultLockState.unlocked) return const Scaffold();
            if ((user.displayName?.trim().isEmpty ?? true) &&
                _skipNameForUid != user.uid) {
              return _ChooseDisplayName(
                key: ValueKey(user.uid),
                user: user,
                onContinue: () => setState(() => _skipNameForUid = user.uid),
              );
            }
            return VaultGateScreen(
              uid: user.uid,
              displayName: memberDisplayName(user.displayName),
            );
          },
        );
      },
    );
  }
}

class _ChooseDisplayName extends StatefulWidget {
  const _ChooseDisplayName({
    super.key,
    required this.user,
    required this.onContinue,
  });

  final User user;
  final VoidCallback onContinue;

  @override
  State<_ChooseDisplayName> createState() => _ChooseDisplayNameState();
}

class _ChooseDisplayNameState extends State<_ChooseDisplayName> {
  final _name = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter your name.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.user.updateDisplayName(name);
      if (mounted) widget.onContinue();
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not save your name. Try again when online.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Your name')),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.all(24),
              children: [
                const Text('This name appears on entries you create or edit.'),
                const SizedBox(height: 12),
                TextField(
                  controller: _name,
                  enabled: !_saving,
                  maxLength: 80,
                  textCapitalization: TextCapitalization.words,
                  decoration:
                      InputDecoration(labelText: 'Name', errorText: _error),
                  onSubmitted: (_) => _save(),
                ),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: Text(_saving ? 'Saving…' : 'Save name'),
                ),
                TextButton(
                  onPressed: _saving ? null : widget.onContinue,
                  child: const Text('Continue as Family Member'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
