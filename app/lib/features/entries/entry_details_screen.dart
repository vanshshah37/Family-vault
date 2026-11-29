import 'dart:io';
import 'dart:convert';
import 'package:firebase_auth/firebase_auth.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;

import '../../core/constants/form_definitions.dart';
import '../../models/entry.dart';
import '../../repositories/entry_repository.dart';
import '../../services/local_attachment_store.dart';
import '../../services/vault_lock_controller.dart';
import '../../utils/credential_fields.dart';
import 'edit_entry_screen.dart';
import 'local_attachment_preview_screen.dart';

/// Entry Details — displays every stored field of one [Entry], with Edit
/// and Delete actions.
///
/// A [StatefulWidget] so it can show the freshly updated entry in place
/// after [EditEntryScreen] returns, without needing to pop all the way
/// back to [EntryListScreen] first (per decision: "After Edit → Save:
/// Return to the updated EntryDetailsScreen").
///
/// Phase 12 adds, all conditional on the category actually having a
/// password-marked field (see [CredentialFields.passwordField] — today
/// only 'Share Market'; every other category renders exactly as before):
/// - An "Updated By" metadata row alongside the existing Created/Last
///   Updated rows (reads a reserved key from `Entry.data`; missing on
///   older entries reads back as "—", never a crash).
/// - A "Login Details" section showing Username (with Copy) and
///   Current/Previous Password (masked, independently revealable, with
///   Copy on the current one) — pulled out of the generic field loop so
///   they aren't shown twice.
/// - A polished delete-confirmation dialog naming the entry, plus a
///   success Snackbar before popping.
class EntryDetailsScreen extends StatefulWidget {
  const EntryDetailsScreen({super.key, required this.entry});

  final Entry entry;

  @override
  State<EntryDetailsScreen> createState() => _EntryDetailsScreenState();
}

class _EntryDetailsScreenState extends State<EntryDetailsScreen> {
  late Entry _entry = widget.entry;
  bool _isDeleting = false;
  bool _attachmentBusy = false;
  final _attachmentStore = LocalAttachmentStore.instance;
  Future<File?>? _attachment;

  @override
  void initState() {
    super.initState();
    VaultLockController.instance.state.addListener(_hidePasswordsOnLock);
  }

  @override
  void dispose() {
    VaultLockController.instance.state.removeListener(_hidePasswordsOnLock);
    super.dispose();
  }

  void _hidePasswordsOnLock() {
    if (VaultLockController.instance.state.value == VaultLockState.unlocked ||
        (!_currentPasswordVisible && !_previousPasswordVisible)) {
      return;
    }
    setState(() {
      _currentPasswordVisible = false;
      _previousPasswordVisible = false;
    });
  }

  String? get _attachmentUid => FirebaseAuth.instance.currentUser?.uid;

  Future<File?> _loadAttachment() async {
    final uid = _attachmentUid;
    final id = _entry.id;
    if (uid == null || id == null) return null;
    return _attachmentStore.find(uid, _entry.vaultId, id);
  }

  Future<void> _attachmentAction(String action) async {
    final uid = _attachmentUid;
    final id = _entry.id;
    if (uid == null || id == null || _attachmentBusy || _isDeleting) return;
    setState(() => _attachmentBusy = true);
    try {
      switch (action) {
        case 'open':
          final preview = await _attachmentStore.read(uid, _entry.vaultId, id);
          if (!mounted ||
              FirebaseAuth.instance.currentUser?.uid != uid ||
              VaultLockController.instance.state.value !=
                  VaultLockState.unlocked) {
            preview.bytes.fillRange(0, preview.bytes.length, 0);
            return;
          }
          await Navigator.of(context).push<void>(MaterialPageRoute(
              builder: (_) => LocalAttachmentPreviewScreen(preview: preview)));
        case 'remove':
          await _attachmentStore.remove(uid, _entry.vaultId, id);
        default:
          await _attachmentStore.pick(uid, _entry.vaultId, id);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Could not complete the attachment action.')),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _attachmentBusy = false;
          _attachment = _loadAttachment();
        });
      }
    }
  }

  Widget _buildLocalAttachment() {
    return FutureBuilder<File?>(
      future: _attachment ??= _loadAttachment(),
      builder: (context, snapshot) {
        final ready = !_attachmentBusy &&
            !_isDeleting &&
            snapshot.connectionState == ConnectionState.done;
        final hasFile = snapshot.data != null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Attachment · Only on this device'),
            if (snapshot.hasError) const Text('Could not load the attachment.'),
            Wrap(
              spacing: 8,
              children: [
                if (hasFile)
                  TextButton(
                      onPressed: ready ? () => _attachmentAction('open') : null,
                      child: const Text('Open file')),
                TextButton(
                    onPressed: ready ? () => _attachmentAction('pick') : null,
                    child:
                        Text(hasFile ? 'Replace file' : 'Attach PDF or image')),
                if (hasFile)
                  TextButton(
                      onPressed:
                          ready ? () => _attachmentAction('remove') : null,
                      child: const Text('Remove file')),
              ],
            ),
          ],
        );
      },
    );
  }

  // Phase 12: always starts hidden, and is never persisted anywhere —
  // reopening this screen (a fresh State) always starts hidden again,
  // matching the same "never carry over" rule used by PasswordFormField.
  bool _currentPasswordVisible = false;
  bool _previousPasswordVisible = false;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    final values = _decodedValues();
    final allFields = kFormDefinitions[_entry.category] ?? const [];

    final passwordField = CredentialFields.passwordField(_entry.category);
    final usernameField = CredentialFields.usernameField(_entry.category);

    // The generic "Details" loop below shows every field EXCEPT the
    // username/password fields, which get their own dedicated Login
    // Details section further down — this avoids showing either twice.
    final genericFields = allFields.where((field) {
      return field.label != passwordField?.label &&
          field.label != usernameField?.label;
    }).toList();

    return Scaffold(
      appBar: AppBar(title: Text(_entry.category)),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: ListView(
                children: [
                  if (_entry.category == 'Documents') _buildLocalAttachment(),
                  Text('Owner', style: textTheme.bodySmall),
                  const SizedBox(height: 4),
                  Text(_entry.owner, style: textTheme.bodyLarge),
                  const SizedBox(height: 16),
                  Text('Created', style: textTheme.bodySmall),
                  const SizedBox(height: 4),
                  Text(_entry.createdAt.split('T').first,
                      style: textTheme.bodyLarge),
                  const SizedBox(height: 16),
                  Text('Last Updated', style: textTheme.bodySmall),
                  const SizedBox(height: 4),
                  Text(_entry.updatedAt.split('T').first,
                      style: textTheme.bodyLarge),
                  const SizedBox(height: 16),
                  Text('Updated By', style: textTheme.bodySmall),
                  const SizedBox(height: 4),
                  Text(
                    _valueOrDash(values[CredentialFields.updatedByKey]),
                    style: textTheme.bodyLarge,
                  ),
                  if (passwordField != null) ...[
                    const SizedBox(height: 24),
                    Text('Login Details', style: textTheme.titleMedium),
                    const SizedBox(height: 12),
                    if (usernameField != null)
                      _buildUsernameRow(context, usernameField.label, values),
                    const SizedBox(height: 16),
                    _buildPasswordRow(
                      context,
                      label: 'Current Password',
                      value: values[passwordField.label],
                      visible: _currentPasswordVisible,
                      onToggleVisibility: () {
                        setState(() {
                          _currentPasswordVisible = !_currentPasswordVisible;
                        });
                      },
                      showCopyAction: true,
                    ),
                    const SizedBox(height: 16),
                    _buildPasswordRow(
                      context,
                      label: 'Previous Password',
                      value: values[CredentialFields.previousPasswordKey],
                      visible: _previousPasswordVisible,
                      onToggleVisibility: () {
                        setState(() {
                          _previousPasswordVisible = !_previousPasswordVisible;
                        });
                      },
                      showCopyAction: false,
                    ),
                  ],
                  const SizedBox(height: 24),
                  Text('Details', style: textTheme.titleMedium),
                  const SizedBox(height: 12),
                  for (final field in genericFields) ...[
                    Text(field.label, style: textTheme.bodySmall),
                    const SizedBox(height: 2),
                    Text(
                      _valueOrDash(values[field.label]),
                      style: textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 16),
                  ],
                ],
              ),
            ),
            if (_entry.category != 'Documents' &&
                _entry.syncId == null &&
                _entry.id != null)
              ListTile(
                title: const Text('Only on this device'),
                subtitle: const Text('Share this entry with the vault'),
                trailing: const Icon(Icons.cloud_upload_outlined),
                onTap: _shareLocalEntry,
              ),
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed:
                        _isDeleting || _attachmentBusy ? null : _handleEdit,
                    child: const Text('Edit'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Theme.of(context).colorScheme.error,
                    ),
                    onPressed:
                        _isDeleting || _attachmentBusy ? null : _handleDelete,
                    child: const Text('Delete'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildUsernameRow(
    BuildContext context,
    String usernameLabel,
    Map<String, String> values,
  ) {
    final textTheme = Theme.of(context).textTheme;
    final resolvedValue = values[usernameLabel] ?? '';
    final hasValue = resolvedValue.isNotEmpty;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(usernameLabel, style: textTheme.bodySmall),
              const SizedBox(height: 2),
              Text(hasValue ? resolvedValue : '—', style: textTheme.bodyLarge),
            ],
          ),
        ),
        IconButton(
          icon: const Icon(Icons.copy_rounded),
          tooltip: 'Copy $usernameLabel',
          onPressed: hasValue
              ? () => _copyToClipboard(resolvedValue, '$usernameLabel copied')
              : null,
        ),
      ],
    );
  }

  Widget _buildPasswordRow(
    BuildContext context, {
    required String label,
    required String? value,
    required bool visible,
    required VoidCallback onToggleVisibility,
    required bool showCopyAction,
  }) {
    final textTheme = Theme.of(context).textTheme;
    // Resolved to a non-null local immediately — type promotion from a
    // separately-computed bool (`hasValue`) doesn't carry over to a
    // different variable's nullability in Dart, so every later use in
    // this function reads `resolvedValue`, never the nullable `value`.
    final resolvedValue = value ?? '';
    final hasValue = resolvedValue.isNotEmpty;
    final dotCount = hasValue ? resolvedValue.length.clamp(6, 12).toInt() : 0;
    final displayText =
        !hasValue ? '—' : (visible ? resolvedValue : '•' * dotCount);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(label, style: textTheme.bodySmall),
              const SizedBox(height: 2),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: Text(
                  displayText,
                  key: ValueKey(visible),
                  style: textTheme.bodyLarge,
                ),
              ),
            ],
          ),
        ),
        if (hasValue)
          IconButton(
            icon: Icon(
              visible ? Icons.visibility_off_rounded : Icons.visibility_rounded,
            ),
            tooltip: visible ? 'Hide $label' : 'Show $label',
            onPressed: onToggleVisibility,
          ),
        if (showCopyAction)
          IconButton(
            icon: const Icon(Icons.copy_rounded),
            tooltip: 'Copy $label',
            onPressed: hasValue
                ? () => _copyToClipboard(resolvedValue, '$label copied')
                : null,
          ),
      ],
    );
  }

  void _copyToClipboard(String value, String message) {
    Clipboard.setData(ClipboardData(text: value));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('✓ $message')),
    );
  }

  Map<String, String> _decodedValues() {
    final decoded = jsonDecode(_entry.data) as Map<String, dynamic>;
    return decoded.map((key, value) => MapEntry(key, value.toString()));
  }

  String _valueOrDash(String? value) {
    return (value == null || value.isEmpty) ? '—' : value;
  }

  Future<void> _handleEdit() async {
    final updated = await Navigator.push<Entry>(
      context,
      MaterialPageRoute(builder: (_) => EditEntryScreen(entry: _entry)),
    );
    if (updated != null && mounted) {
      setState(() => _entry = updated);
    }
  }

  Future<void> _shareLocalEntry() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Share this entry?'),
        content: const Text(
            'Approved vault members will be able to view and edit it.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Share')),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    try {
      final repository = EntryRepository(vaultId: _entry.vaultId);
      await repository.shareEntry(_entry.id!);
      final entries = await repository.loadEntries();
      if (!mounted) return;
      setState(
          () => _entry = entries.firstWhere((entry) => entry.id == _entry.id));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not share this entry.')),
        );
      }
    }
  }

  Future<void> _handleDelete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        title: const Text('Move to Recycle Bin?'),
        content: Text(
          _entry.category == 'Documents'
              ? 'Restore the document and its attachment on this device within 30 days.'
              : 'You can restore this entry within 30 days.',
        ),
        actionsPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Move to Bin'),
          ),
        ],
      ),
    );

    if (!mounted || confirmed != true || _entry.id == null) return;

    setState(() => _isDeleting = true);

    try {
      await EntryRepository(vaultId: _entry.vaultId).deleteEntry(_entry.id!);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Moved to Recycle Bin.')),
      );
      Navigator.pop(context);
    } catch (_) {
      if (!mounted) return;
      setState(() => _isDeleting = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not delete this entry. Please try again.'),
        ),
      );
    }
  }
}
