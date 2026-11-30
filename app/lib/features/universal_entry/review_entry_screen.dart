import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/material.dart';

import '../../core/constants/categories.dart';
import '../../core/constants/form_definitions.dart';
import '../../core/models/entry_value.dart';
import '../../models/entry.dart';
import '../../repositories/entry_repository.dart';
import '../../utils/credential_fields.dart';

/// Review Entry — final step of the Universal Entry wizard.
///
/// Displays the selected category, selected owner, and every entered
/// value (via [values], received in the exact order they were entered).
///
/// Phase 06: "Finish" now saves the entry via [EntryRepository] (the only
/// persistence boundary this screen is allowed to use — it never talks to
/// the database directly) before returning to the Dashboard. "Finish"
/// remains the one approved exception to the push/pop-only guideline: on
/// success it uses [Navigator.popUntil] to return directly to the
/// Dashboard, since repeatedly popping through 4 screens behind a single
/// "Finish" tap would be an unusual UX for what is meant to read as one
/// decisive action completing the wizard.
class ReviewEntryScreen extends StatefulWidget {
  const ReviewEntryScreen({
    super.key,
    required this.category,
    required this.owner,
    required this.vaultId,
    required this.values,
    this.attachment,
  });

  final String category;
  final String owner;
  final String vaultId;
  final List<EntryValue> values;
  final XFile? attachment;

  @override
  State<ReviewEntryScreen> createState() => _ReviewEntryScreenState();
}

class _ReviewEntryScreenState extends State<ReviewEntryScreen> {
  bool _saving = false;
  String get category => widget.category;
  String get owner => widget.owner;
  String get vaultId => widget.vaultId;
  List<EntryValue> get values => widget.values;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;

    return Scaffold(
      appBar: AppBar(title: const Text('Review')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ListView(
                  children: [
                    Text('Category', style: textTheme.bodySmall),
                    const SizedBox(height: 4),
                    Text(categoryDisplayLabel(category),
                        style: textTheme.bodyLarge),
                    if (category == kPersonalAccountsCategory) ...[
                      const SizedBox(height: 8),
                      Text(
                        'Members of this vault can view this account after it syncs.',
                        style: textTheme.bodyMedium,
                      ),
                    ],
                    const SizedBox(height: 16),
                    Text('Owner', style: textTheme.bodySmall),
                    const SizedBox(height: 4),
                    Text(owner, style: textTheme.bodyLarge),
                    if (widget.attachment case final attachment?)
                      ListTile(
                        leading: const Icon(Icons.attach_file),
                        title: Text(attachment.name),
                        subtitle: const Text('Only on this device'),
                      ),
                    const SizedBox(height: 24),
                    Text('Entered Values', style: textTheme.titleMedium),
                    const SizedBox(height: 12),
                    for (final entry in values) ...[
                      Text(entry.field, style: textTheme.bodySmall),
                      const SizedBox(height: 2),
                      Text(
                        entry.value.isEmpty
                            ? '—'
                            : entry.field ==
                                    CredentialFields.passwordField(category)
                                        ?.label
                                ? '••••••••'
                                : entry.value,
                        style: textTheme.bodyLarge,
                      ),
                      const SizedBox(height: 16),
                    ],
                    Text(
                      'This information has not been saved yet.',
                      style: textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      child: const Text('Back'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _saving ||
                              (category == 'Documents' &&
                                  widget.attachment == null)
                          ? null
                          : () => _handleFinish(context),
                      child: Text(_saving ? 'Saving…' : 'Finish'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Saves the entry via [EntryRepository] and returns to the Dashboard
  /// on success. On failure, shows a SnackBar and stays on this screen so
  /// nothing is silently lost — per 02_MASTER_RULES.md's error-handling
  /// requirement.
  Future<void> _handleFinish(BuildContext context) async {
    if (_saving || (category == 'Documents' && widget.attachment == null)) {
      return;
    }
    setState(() => _saving = true);
    final fieldValues = {
      for (final entry in values) entry.field: entry.value,
    };
    final entry = Entry.create(
      vaultId: vaultId,
      category: category,
      owner: owner,
      values: fieldValues,
    );

    try {
      await EntryRepository(vaultId: vaultId)
          .saveEntry(entry, attachment: widget.attachment);
      if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) return;
      Navigator.popUntil(context, (route) => route.isFirst);
    } catch (_) {
      if (!context.mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save this entry. Please try again.'),
        ),
      );
    }
  }
}
