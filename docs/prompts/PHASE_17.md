# Phase 17 — Local Vault Encryption

---

## Phase Status

**Status:** Device key protection and the disposable vault migration and offline preview check passed on Windows and Android. The initial upgrade of an existing vault is enabled by the build flag documented below.

**Previous Phase:** Phase 16 — Change-Only Vault Sync and Recycle Bin, followed by vault permission and device security fixes.

---

# Objective

Encrypt sensitive data stored on Android and Windows. Preserve Google sign-in, offline use, sync, and the Recycle Bin.

# Current Application State

- Before upgrade, SQLite version 6 stores entry contents and pending sync payloads as readable text, including trashed entries.
- After upgrade, the encrypted database and wrapped key live in the application support folder under `vault-storage`. PDFs and images live under `attachments-encrypted` and stay on the device.
- The PIN locks the app screen. The encryption key is protected separately by the device.
- Older rows without a verified account are retained but hidden.

---

# Scope

## Included

- Encrypt saved credentials, previous passwords, notes, owner names, deleted entry contents, and pending sync payloads.
- Encrypt local PDFs and images. Keep file names and contents out of sync and logs.
- Protect keys using Android Keystore and current-user Windows DPAPI.
- Upgrade existing data safely and verify both platforms with disposable test data before touching a real vault.

## Explicitly Excluded

- Changes to Google sign-in or end-to-end encryption of shared Firestore data.
- Portable backups, recovery codes, and cloud backup of Documents.
- Protection against malware that can control the unlocked device or read the running app's memory.

---

# User Flow

1. On upgrade, show migration progress. Open the vault after the protected key and migrated data have been verified.
2. Keep normal unlock, search, edit, restore, and sync behavior. Open attachments offline from Details.
3. If the app cannot open the existing key, explain the error and preserve the data. Never silently create a replacement key, reset the vault, or erase files.

# Core Architecture

- Use a maintained authenticated-encryption library or platform primitive, fresh nonces, and versioned ciphertext. Bind encrypted content to the account, vault, and stable record or file ID to prevent swapping ciphertext between records.
- Generate a random key. The short PIN stays separate from the encryption key. Protect key material via Android Keystore and current-user DPAPI on Windows. Do not use machine-wide DPAPI or save a raw key beside the database.
- Encrypt at the persistence boundary. Keep only necessary routing and state metadata in clear form, such as internal IDs, category, timestamps, and revisions. Search and display decrypt inside the unlocked app.
- Keep the Firestore format unchanged. Decrypt queued data only to send an authorized upload. Previous passwords and local Documents stay out of cloud payloads.
- Do not leave a readable attachment copy on disk after preview. Choose a safe viewer path before claiming PDF support complete. Clear sensitive views and release available key references on lock or sign-out.

---

# Migration & Recovery

- Stage the encrypted database and attachments. Keep the old data intact until the staged result is verified. Test interrupted migration and rollback before a real upgrade.
- The app verifies the staged database by closing it, reopening it, and comparing the decrypted data to the original. Once published, the upgrade can resume cleanup after interruption. Before publishing, closing the app leaves the legacy files available.
- Preserve local IDs, account ownership, revisions, queue operations, trash dates, and attachment links. Keep unassigned legacy entries hidden.
- After successful cutover, check old database, WAL, journal, and attachment artifacts for leftover plaintext. Clean up only verified migration artifacts. Existing external backups may still contain old readable data.
- A normal update should retain access. If the key is lost after a device reset, app reinstall, or device loss, Google sign-in can retrieve shared entries already synced to Firestore. Pending edits and local-only Documents may be unrecoverable without a future encrypted backup feature.

---

# Files Expected To Be Modified

- SQLite, the entry repository, and the pending sync queue.
- Local attachment storage and preview.
- Android and Windows key protection and the lock/sign-out lifecycle.

# Files Expected To Be Created

- A local encryption service with platform key providers.
- Migration and regression tests for existing data, tampering, and missing keys.

# Dependencies

Verify a maintained encryption or secure-storage dependency on both Android and Windows before adding it. Reuse the current SQLite and Firebase integrations.

The first implementation uses Dart cryptography for AES-256-GCM. A small Flutter platform channel wraps the data key using Android Keystore or current-user Windows DPAPI. This avoids a secure-storage wrapper that may replace a missing key automatically.

`pdfrx` renders PDFs from memory on Android and Windows. It replaces the external file opener, which required a readable file path. Flutter renders images from memory with the existing SDK.

---

# Acceptance Criteria

- Raw files reveal no sample passwords, notes, pending payloads, or attachment contents after migration.
- Entries, documents, and their trash copies remain accessible offline to their intended user.
- A copied encrypted file cannot be opened on another device or by a different Windows user.
- An interrupted upgrade, missing key, or corrupt ciphertext cannot silently erase any existing data.
- Offline saves, search, Recycle Bin, and cross-device sync continue working.

# Manual Testing Checklist

Before testing migrations, run the standalone device check from the app folder:

```powershell
flutter run -d windows -t tool/phase17_device_key_check.dart
flutter run -d RZCY31GXLZM -t tool/phase17_device_key_check.dart
```

Run one target at a time. The check creates a temporary wrapped key and encrypts only synthetic data. It never opens the vault database or connects to Firestore. Expect **Device key and encryption checks passed**. Running the check temporarily installs or starts the test entry point. Run Flutter normally again to reopen the regular app.

To verify database writes using the same storage code as the migration will use, run:

```powershell
flutter run -d windows -t tool/phase17_database_check.dart
flutter run -d RZCY31GXLZM -t tool/phase17_database_check.dart
```

Expect **Encrypted database checks passed**. The check creates and removes its own database and key file. It verifies that test secrets are absent from SQLite files, entries can be reopened and restored, sync payloads still decode, and a missing key prevents writes.

Run the full upgrade check on both devices before enabling the regular app upgrade:

```powershell
flutter run -d windows -t tool/phase17_migration_check.dart
flutter run -d RZCY31GXLZM -t tool/phase17_migration_check.dart
```

Expect **Vault migration and offline previews passed**. This check creates and upgrades its own temporary vault. It interrupts staging and cleanup, checks that retry preserves the entries, trash, pending changes and checkpoints, renders a PDF and image from memory, and scans the resulting storage for the sample secrets.

The Windows check passed using a temporary Windows runner and a separately compiled test. Standard Windows packaging stopped with an `Invalid handle` error in the verification environment. The main Dart entry point compiled separately. The Android check passed on the phone after updating `url_launcher_android` to 6.3.3.

1. Create a disposable vault with fake credentials, an offline edit, a deleted entry, a PDF, and an image.
2. Upgrade a copy. Verify the data and queue are preserved. Interrupt migration at several points and restart.
3. Verify PIN, fingerprint, account switching, search, and attachment preview offline.
4. Test edit, delete, restore, reconnect, and sync across Android and Windows.
5. On disposable data only, test a missing key and a different OS account or test device.

# Risks

Device-key loss can make unsynced data unrecoverable. Older backups may contain readable copies. Firebase administrators with sufficient privileges can still read shared cloud payloads.

# Exit Criteria

Pass automated and device tests with a disposable vault and document a tested rollback before migrating real vault data.

After verification, close any older running copy of Family Vault. Run the regular app with `--dart-define=FV_ENABLE_LOCAL_ENCRYPTION=true` to start the first real upgrade. A device that has started an upgrade continues to use encrypted storage on later builds.

# References

- [Android Keystore system](https://developer.android.com/privacy-and-security/keystore)
- [Windows DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata)
- [pdfrx viewer documentation](https://pub.dev/documentation/pdfrx/2.4.8/)
