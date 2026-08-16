# Family Vault — Final Vault-Scoped Entry Fix

This patch modifies only the existing files required to make local SQLite
entries belong to the currently selected vault.

## Files
- lib/database/database_constants.dart
- lib/database/database_service.dart
- lib/models/entry.dart
- lib/repositories/entry_repository.dart
- lib/navigation/app_router.dart
- lib/features/home/home_screen.dart
- lib/features/search/search_screen.dart
- lib/features/entries/entry_list_screen.dart
- lib/features/entries/entry_details_screen.dart
- lib/features/entries/edit_entry_screen.dart
- lib/features/universal_entry/universal_entry_screen.dart
- lib/features/universal_entry/category_selection_screen.dart
- lib/features/universal_entry/owner_selection_screen.dart
- lib/features/universal_entry/dynamic_entry_screen.dart
- lib/features/universal_entry/review_entry_screen.dart

## Migration
SQLite database version changes from 1 to 2.
The new `vaultId` column is initially nullable so existing databases can
upgrade safely.

Existing legacy entries have no historical vault ID. On the first vault
that loads entries after the migration, all legacy rows with NULL vaultId
are assigned to that vault exactly once. They are never copied to other
vaults.

All newly created entries require the active vaultId.

## Verification
Static delimiter-balance and stale-call checks were run on all modified
files. A Flutter SDK is not available in this execution environment, so
`flutter analyze` and `flutter run` must still be run on the development
machine.
