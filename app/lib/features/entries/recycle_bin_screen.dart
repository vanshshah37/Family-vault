import 'dart:convert';

import 'package:flutter/material.dart';

import '../../core/constants/categories.dart';
import '../../models/entry.dart';
import '../../repositories/entry_repository.dart';
import '../../services/entry_sync_service.dart';

class RecycleBinScreen extends StatefulWidget {
  const RecycleBinScreen({super.key, required this.vaultId});

  final String vaultId;

  @override
  State<RecycleBinScreen> createState() => _RecycleBinScreenState();
}

class _RecycleBinScreenState extends State<RecycleBinScreen> {
  late final _repository = EntryRepository(vaultId: widget.vaultId);
  late var _entries = _repository.loadTrash();
  int? _restoring;

  @override
  void initState() {
    super.initState();
    EntrySyncService.changes.addListener(_onRemoteChange);
  }

  @override
  void dispose() {
    EntrySyncService.changes.removeListener(_onRemoteChange);
    super.dispose();
  }

  void _onRemoteChange() {
    if (EntrySyncService.changes.value == widget.vaultId) _reload();
  }

  void _reload() => setState(() => _entries = _repository.loadTrash());

  String _title(Entry entry) {
    try {
      final data = jsonDecode(entry.data) as Map;
      for (final key in const [
        'Bank Name',
        'Name',
        'Company Name',
        'Broker',
        'Document Name',
        'Title',
        'Primary Holder',
      ]) {
        final value = data[key];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
    } on FormatException {
      // Older malformed entries can still be restored by category.
    } on TypeError {
      // An older payload may not be a field map.
    }
    return entry.personalAccountName ?? categoryDisplayLabel(entry.category);
  }

  Future<void> _restore(int id) async {
    if (_restoring != null) return;
    setState(() => _restoring = id);
    try {
      await _repository.restoreEntry(id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Entry restored.')),
      );
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not restore this entry.')),
      );
    } finally {
      if (mounted) {
        setState(() {
          _restoring = null;
          _entries = _repository.loadTrash();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Recycle Bin')),
      body: SafeArea(
        child: FutureBuilder<List<({Entry entry, DateTime trashedAt})>>(
          future: _entries,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(
                child: TextButton(
                    onPressed: _reload,
                    child: const Text('Could not load entries. Retry')),
              );
            }
            final entries = snapshot.data;
            if (entries == null) {
              return const Center(child: CircularProgressIndicator());
            }
            if (entries.isEmpty) {
              return const Center(child: Text('The Recycle Bin is empty.'));
            }
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('Deleted entries can be restored for 30 days.'),
                const SizedBox(height: 12),
                for (final item in entries)
                  Card(
                    child: ListTile(
                      title: Text(_title(item.entry)),
                      subtitle: Text(
                          '${categoryDisplayLabel(item.entry.category)} · Deleted '
                          '${MaterialLocalizations.of(context).formatMediumDate(item.trashedAt)}'),
                      trailing: TextButton(
                        onPressed: _restoring == null
                            ? () => _restore(item.entry.id!)
                            : null,
                        child: const Text('Restore'),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}
