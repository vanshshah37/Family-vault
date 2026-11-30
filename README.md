<p align="center">
  <img src="app/android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png" width="96" height="96" alt="Family Vault icon with two people inside a shield">
</p>

<h1 align="center">Family Vault</h1>

<p align="center"><strong>An offline-first family records vault for Android and Windows.</strong></p>

Store the family information you might need when you have no signal. Save bank and account details, organize records across vaults, and share selected kinds of records with approved family members. Keep PDFs and images in a device-only Documents area with offline preview.

[How it works](#how-it-works) · [Firestore efficiency](#firestore-efficiency) · [Security design](#security-design) · [Build and verify](#build-and-verify)

## How it works

| In the app | What happens underneath |
| --- | --- |
| **Sign in and choose a vault** | Google sign-in establishes a Firebase identity. Create a vault, open an existing one, or request access with a Vault ID. An owner approves membership before private records become available. |
| **Add a record while offline** | A category-driven form guides entry creation. SQLite commits the record and its queued sync operation together. The dashboard and search work from the device’s copy. |
| **Reconnect and share the update** | Firestore receives the queued change. Other devices in the vault pick it up through a listener. The dashboard shows pending changes, sync failures, and conflicts, with a **Sync Now** control. |
| **Attach a PDF or image** | Documents require an attachment when created. Files stay on that device and open inside the app. In encrypted mode, previews decode directly from memory. |
| **Undo a deletion** | The Recycle Bin provides a 30-day restore window. Shared entries use deletion markers so an offline device can learn that an entry was removed when it reconnects. |

The Flutter interface uses Material 3, a dashboard that adapts to phone and desktop widths, and reusable form definitions for Personal Info, Personal Accounts, Corporate, Share Market, Joint, Documents, and Information entries. Personal Info holds a person's details. Personal Accounts holds website or app logins and syncs them to members of the selected vault. Search runs locally and excludes password fields and internal password-history metadata. [Dashboard](app/lib/features/home/home_screen.dart) · [Form definitions](app/lib/core/constants/form_definitions.dart) · [Search](app/lib/features/search/search_screen.dart)

```mermaid
sequenceDiagram
    participant A as Device A
    participant L as SQLite and sync queue
    participant F as Firestore
    participant B as Device B
    A->>L: Save a record and queue the change in one transaction
    L-->>A: Show the saved record immediately
    Note over A,L: Save works offline
    A->>F: Reconnect and submit the pending operation
    F->>F: Check membership, operation ID and revision
    F-->>A: Confirm the committed revision
    A->>L: Remove the acknowledged operation
    F-->>B: Deliver the changed document to the vault listener
    B->>B: Apply the revision to local SQLite
```

## Firestore efficiency

The sync unit is **one shared entry per Firestore document** under `vaults/{vaultId}/entries/{entryId}`. A bank record’s fields travel together, and editing it targets that entry. SQLite owns the durable offline copy and sync queue. Firestore disk persistence is disabled in the app. [Sync service](app/lib/services/entry_sync_service.dart) · [Database service](app/lib/database/database_service.dart) · [Phase 16 notes](docs/prompts/PHASE_16.md)

| Decision | Effect on reads and writes |
| --- | --- |
| **Serve the UI from SQLite** | Browsing a loaded vault, opening entries, and searching locally avoid Firestore queries for those actions. Initial vault discovery still checks membership on the server. Previously verified memberships can be used when the server is temporarily unreachable. |
| **Resume from a saved checkpoint** | SQLite stores the latest applied server timestamp per account and vault. The first sync can read the full vault. Later subscriptions query documents at or after the checkpoint, including the boundary so entries with the same timestamp can be replayed. Revisions help the local store handle overlap. |
| **Listen while the vault is active and unlocked** | A live listener handles changes for the selected vault. After each server snapshot is established, the app processes document changes. Locking the vault, signing out, or leaving the active vault stops its listener. |
| **Commit by revision and operation ID** | Each upload reads its target in a transaction and checks the expected revision. A retry that sees the same operation ID already committed can acknowledge it without another write. Stale edits remain queued and surface as conflicts. |

**Example.** Suppose a vault has 500 entry documents. If four documents changed after the last checkpoint and one matches the checkpoint timestamp, a resumed entry query can return five candidates instead of 500. That’s an illustration of the query shape. Actual billing depends on listener behavior, reconnects, transaction reads, and documents Firestore Security Rules read during authorization. A normal accepted edit still takes a transaction read and a document write, and multiple queued edits can produce multiple writes. [Cloud Firestore billing](https://firebase.google.com/docs/firestore/pricing)

**Conflict handling.** Entries carry a revision, operation ID, and server-managed change timestamp. The Firestore transaction checks the base revision before writing, and incoming changes avoid overwriting entries with pending local operations. The current app reports conflicts and preserves the local queue. Field-level merging and a conflict-resolution editor are outside the current implementation. [Sync service](app/lib/services/entry_sync_service.dart) · [Firestore rules](app/firestore.rules)

## Security design

### Google identity, vault access, and device unlock

- **Google OAuth.** Android uses native Google Sign-In and passes the resulting Google ID token to Firebase Auth. Windows uses a desktop WebView OAuth flow with a web client and Firebase redirect handler, then exchanges the Google access token for a Firebase credential. Both use the Firebase UID for account-scoped storage and membership. The Android release includes a resource keep rule for the OAuth web client ID that the sign-in plugin looks up at runtime. [Auth service](app/lib/services/auth_service.dart) · [Android release resource](app/android/app/src/main/res/raw/family_vault_sign_in_keep.xml) · [Firebase Google sign-in](https://firebase.google.com/docs/auth/android/google-signin)
- **Server-side authorization.** Firestore rules check vault membership, reserve approval and removal actions for the owner, and validate entry shape, revision increments, and server timestamps. The rules reject Documents and previous-password fields from shared entry payloads. Local queries scope records by Firebase UID and vault ID. [Firestore rules](app/firestore.rules) · [Entry repository](app/lib/repositories/entry_repository.dart)
- **Device unlock.** The app uses a PIN, optional platform biometrics, and auto-lock. It stores a salted SHA-256 PIN verifier and applies a 30-second cooldown after five failed attempts. This controls access through the UI. A separate random key protects data on disk. Android also disables app-data backup and sets the secure-window flag. [PIN verifier](app/lib/utils/pin_hasher.dart) · [Retry handling](app/lib/services/security_preferences_store.dart) · [Android manifest](app/android/app/src/main/AndroidManifest.xml) · [Secure window](app/android/app/src/main/kotlin/com/example/app/MainActivity.kt)

### Local encryption

Phase 17 uses **AES-256-GCM**, an authenticated encryption mode. The format is a version byte followed by a fresh 96-bit nonce, ciphertext, and a 128-bit authentication tag. The authentication tag covers both the encrypted content and its associated data, which binds the content to its purpose, account UID, vault ID, and stable record or file identifier. A damaged ciphertext or a ciphertext copied into another record’s context fails authentication. [Cipher implementation](app/lib/services/local_vault_cipher.dart) · [Cipher check](app/tool/phase17_cipher_check.dart)

| Layer | Protection |
| --- | --- |
| **Entry and queue storage** | Encrypts the entry owner and fields, including credentials, notes, and previous-password history, plus pending sync payloads and entries in the Recycle Bin. SQLite keeps routing metadata such as IDs, categories, timestamps, and revisions readable. |
| **Local documents** | Encrypts PDFs and images. In-app previews pass decrypted bytes directly to the PDF or image renderer in memory. |
| **Android wrapping key** | An AES-256-GCM key in Android Keystore wraps the random 256-bit data key. [Android implementation](app/android/app/src/main/kotlin/com/example/app/VaultKeyChannel.kt) · [Android Keystore](https://developer.android.com/privacy-and-security/keystore) |
| **Windows key protection** | A native Flutter channel calls current-user Windows DPAPI to protect the data key. [Windows implementation](app/windows/runner/vault_key_channel.cpp) · [Windows DPAPI](https://learn.microsoft.com/en-us/windows/win32/api/dpapi/nf-dpapi-cryptprotectdata) |

**Migration and recovery.** The upgrade stages a new database and encrypted attachments, reopens the database, and compares the decrypted content with the original. It preserves IDs, revisions, sync checkpoints, the pending queue, and attachment links. Cleanup can resume after an interruption. If an existing key cannot be opened, the upgrade stops and preserves the files. [Migration implementation](app/lib/database/database_migration.dart) · [Phase 17 notes](docs/prompts/PHASE_17.md)

**Where protection ends.** Device encryption covers local content after Phase 17 is enabled. Shared Firestore fields are readable by parties with sufficient backend access. An unlocked app has access to the decrypted data it displays. Device-only documents and unsynced edits can be lost if the device key is lost. Cross-device sync requires the app to be running with an active, unlocked vault. [Phase 17 scope and recovery](docs/prompts/PHASE_17.md)

## Build and verify

**Setup.** Install Flutter and the Android or Windows toolchain. For your own Firebase project, configure the Android and Windows clients, enable Google sign-in, register the Android signing SHA-1, and configure the Windows OAuth web client and redirect. Deploy the repository’s Firestore rules and indexes to that project. [Firebase for Flutter](https://firebase.google.com/docs/flutter/setup) · [Android Google sign-in setup](https://firebase.google.com/docs/auth/android/google-signin) · [Firestore configuration](app/firebase.json)

Run from the repository root in PowerShell. Replace `ANDROID_DEVICE_ID` with the ID shown by `flutter devices` and launch one target at a time. The build flag enables first-time encrypted storage and starts the migration on installations with legacy data.

```powershell
cd app
flutter pub get
flutter devices
flutter run -d windows --dart-define=FV_ENABLE_LOCAL_ENCRYPTION=true
flutter run -d ANDROID_DEVICE_ID --dart-define=FV_ENABLE_LOCAL_ENCRYPTION=true
```

To build an Android release APK for an ARM64 phone, run the following command from `app`.

```powershell
flutter build apk --release --target-platform=android-arm64 --split-per-abi --dart-define=FV_ENABLE_LOCAL_ENCRYPTION=true
```

The APK is generated under `app/build/app/outputs/flutter-apk/`. The repository’s release configuration currently uses debug signing for development. [Android build configuration](app/android/app/build.gradle.kts) · [Flutter Android release guide](https://docs.flutter.dev/deployment/android)

In one inspected universal build, the APK was **81.2 MB** across three processor architectures. The ARM64 libraries and shared files accounted for **about 30 MB** before packaging overhead. That breakdown explains the size difference and why the offline PDF engine matters to the download size. A build targeting one architecture keeps the same app features. [Flutter app size guide](https://docs.flutter.dev/perf/app-size)

### Try the migration with disposable data

```powershell
flutter run -d windows -t tool/phase17_migration_check.dart
flutter run -d ANDROID_DEVICE_ID -t tool/phase17_migration_check.dart
```

The migration check passed on Windows and Android. It creates a temporary vault, interrupts the upgrade before and after cutover, verifies that retry preserves the data, renders a PDF and image offline, and scans the resulting storage for readable sample secrets. The repository also includes focused checks for ciphertext tampering, device key protection, and encrypted database writes. [Migration check](app/tool/phase17_migration_check.dart) · [Device-key check](app/tool/phase17_device_key_check.dart) · [Database check](app/tool/phase17_database_check.dart)

## Explore the code

| Start here | Responsibility |
| --- | --- |
| [Flutter screens and features](app/lib/features) | Sign-in, vault selection, dashboard, forms, search, and the Recycle Bin |
| [Entry repository](app/lib/repositories/entry_repository.dart) and [database service](app/lib/database/database_service.dart) | Account-scoped entries, SQLite transactions, and the durable sync queue |
| [Sync service](app/lib/services/entry_sync_service.dart) and [Firestore rules](app/firestore.rules) | Incremental replication, conflict reporting, and authorization |
| [Local cipher](app/lib/services/local_vault_cipher.dart) and [migration](app/lib/database/database_migration.dart) | Authenticated encryption, verified cutover, and recovery after interruption |
| [Design system](docs/design/DESIGN_SYSTEM.md) and [phase notes](docs/prompts) | Product decisions and the implementation trail |
