# Phase 14 — Continuous SQLite ↔ Firestore Entry Synchronization

---

## Phase Status

**Status:** Implementation under verification. Android and Windows sign-off pending.

**Previous Phase:** Phase 13 — Vault Security

**Next Phase:** To be defined after Phase 14 verification.

---

# Objective

Synchronize entries between authorized members and devices of the same Family Vault while keeping SQLite as the source for daily use. Saving an entry must work offline and must never depend on a successful cloud write.

---

# Current Application State

- Phase 11 established Google sign-in, Firestore vault memberships, and owner-approved join requests.
- Phase 12 added credential metadata and one previous password, currently stored with the local entry.
- Phase 13 added PIN lock, biometrics, and auto-lock. The current SQLite schema is version 2 and scopes entries by vault ID.
- Entry screens read through `EntryRepository`. Vault discovery currently queries the server at startup. There is no shared entry sync yet.

---

# Scope

## Included

- Local-first create, edit, and delete with a durable queue and automatic retry.
- Per-entry Firestore sync, conflict handling, and visible sync status.
- Offline reopening for previously verified vaults on the same signed-in account.
- Explicit sharing of selected pre-existing entries, with a safe SQLite migration.
- Server-side membership authorization and verification on Android and Windows.

## Explicitly Excluded

- Whole-database uploads, Google Drive sync, backup and restore, and attachment sync.
- Sync while the app is fully closed, device approval, recovery codes, and end-to-end encryption.
- A read-only role, a recycle-bin feature, and UI redesign.

---

# User Flow

Sign in with Google, choose an existing vault, or create or request to join one. When you save an entry, Family Vault saves it on this device first. The entry shows Pending sync until Firestore confirms receipt. Authorized family devices receive the change when they sync.

If you save offline and close the app, reopen it when you have internet and it will retry automatically. Reconnecting with the app open also triggers a retry. Sync after the app fully exits is outside this phase on Android and Windows.

---

# Core Architecture

```text
Entry screen → EntryRepository → SQLite entry + pending operation
                                      ↕
                              Vault sync service
                                      ↕
                            Firestore vault entries
```

- Keep the existing SQLite database and local integer IDs. Add a stable sync ID and an outbox, a SQLite table of changes waiting to be sent. Commit each local change and its outbox record in one transaction.
- Store individual entries under their vault in Firestore, with encryption in transit and at rest provided by the service. This replaces the older whole-database Google Drive design for shared entry sync.
- Use stable operation IDs for retry safety and server revisions for conflict detection. If the server revision changed, keep the local draft and show a conflict. Never silently discard either edit. Use deletion markers so a deletion can reach a device that was offline.
- Bind sync to the signed-in account and selected vault. Stop processing on lock, sign-out, or vault switch. Check current membership and write access on the server before accepting writes. Tie owner authorization to the parent vault's recorded owner.
- Keep pre-existing entries local until an authorized user explicitly opts to share them. Assigning a legacy row to a vault locally is insufficient consent to publish it.
- Owners and approved members can read and edit shared entries. Membership management remains owner-only. Phase 14 adds no read-only role.
- Keep the previous password on the device where it was saved. Exclude it from cloud payloads and preserve the local history when applying incoming updates.
- Refresh the dashboard, entry lists, and search when remote updates are applied. Preserve existing entry forms, vault navigation, and lock behavior.

---

# Data Model & Migration

Keep existing local row IDs and add a stable sync ID for shared entries. Record the account, vault, operation ID, entry ID, and expected server revision in the pending queue. Store cloud entries under `vaults/{vaultId}/entries/{entryId}`. A deletion marker must carry enough information to reconcile an offline device without retaining the deleted credential payload.

Verify both fresh database creation and upgrade from version 2. Existing entries must remain readable and editable after migration. Local-only entries enter the queue only after an explicit share action.

---

# Authorization & New Device Access

Google sign-in is the only new-device enrollment step. Firebase Authentication establishes the user's identity, and Firestore rules enforce current vault membership and permissions. The local PIN continues to lock the app. Device approval, recovery codes, and end-to-end encryption are outside Phase 14. Cloud operators with sufficient privileges can access the server-side data. Verify that a fresh device signed in to an existing member's Google account can load the vault and its synced entries.

After confirmed membership removal, stop sync for that account and vault and hide cached shared entries. Vault deletion must account for cloud entries and deletion markers as well as memberships and requests.

---

# Offline Behavior & Error Handling

Use cached, previously verified vaults only for the same signed-in account. Treat a failed server lookup separately from a successful result with zero memberships.

Show Pending sync after the local save, Syncing during transfer, and Synced after server acknowledgment. Keep unsuccessful operations queued for retry. Show permission failures and conflicts separately so the user knows whether waiting will help. Keep the local draft on conflict. Never include credential values in logs or sync errors.

---

# Files Expected To Be Modified

- SQLite schema and migration in `lib/database/`.
- Entry model and repository in `lib/models/` and `lib/repositories/`.
- Vault discovery and deletion paths, relevant entry screens, and `firestore.rules`.
- Architecture and schema documentation where the older Google Drive design conflicts with the Phase 14 design.

# Files Expected To Be Created

- A focused sync service in `lib/services/`.
- Verification files for migration, retry safety, conflicts, and authorization where existing checks cannot cover them.

# Dependencies

Requires completed Phases 11–13. Start with the existing SQLite and Firebase dependencies. Any new package must have a documented reason and Android and Windows compatibility.

---

# Acceptance Criteria

- Local saves remain available through offline reopening and upload after reconnect or reopen.
- Retries do not create duplicates. Concurrent edits preserve the local draft, and deletes reach offline devices after reconnect.
- Only authorized vault members can read or write shared entries. Previous passwords remain local.
- Existing entries, vault switching, PIN lock, and auto-lock continue to work.
- Static analysis and the Android and Windows verification checklist pass.

---

# Manual Testing Checklist

Use two test accounts and sample data with the Firebase Emulator Suite or an isolated test Firebase project. Run desktop and Android builds against the same test backend. Do not use private entries during testing.

For a device test, use a separate development checkout and configure both targets for the same **test** Firebase project with Google sign-in enabled, including the Android debug signing fingerprint and the Windows OAuth configuration in `lib/services/auth_service.dart`. Deploy the checked-in Firestore rules and indexes to that test project only. From `app/`, run `flutter pub get`, then `flutter run -d windows` and `flutter run -d <android-device-id>`. Use `flutter devices` to find the Android ID.

Use a separate Windows user profile and a fresh Android emulator for test data. The Windows build locates SQLite in the current user's Documents folder, so copying the source alone does not isolate the database. To verify upgrades, use a synthetic Phase 13 database in that isolated profile.

1. Create an entry online on one device. Confirm the other authorized device receives it and the originating device reports Synced only after acknowledgment.
2. Save offline, close the app, reconnect, and reopen. Confirm the pending entry uploads once. Repeat with the app kept open.
3. Edit the same entry offline on two devices. Confirm a conflict preserves the unsent edit. Verify a deletion reaches an offline device after reconnect.
4. Confirm an approved member can read and edit shared entries. Confirm the backend denies reads and writes to nonmembers. Remove a member and confirm new access is stopped.
5. Switch vaults or sign out with pending changes. Confirm those changes cannot go to a different account or vault. Verify PIN and auto-lock still work.
6. Upgrade a test database from Phase 13. Confirm existing entries remain accessible locally and only explicitly approved entries become eligible for upload.
7. Change a password on one device. Confirm its previous value remains available locally and is absent from the cloud record and the second device.

8. Open an already verified vault while offline. Confirm the dashboard loads. Repeat with a different account and confirm the prior account's cached vaults are unavailable.
9. Delete a test vault containing synced entries. Confirm its cloud entries and deletion markers are handled and another device can no longer sync that vault.

---

# Risks

- A stale offline edit must not overwrite a newer server revision.
- An interrupted upload may succeed on the server before the client receives confirmation. Retrying the same operation must be safe.
- Cached membership cannot prove current cloud authorization. Revalidate before sync and handle confirmed removal.
- An automatic upload of legacy rows could share data with the wrong vault. Require explicit selection.

---

# Deliverables & Exit Criteria

Record the final files changed, packages and setup, and test results after implementation. Commit and push only after device testing and review.

The implementation uses only existing packages. SQLite schema version 4 adds account ownership and revision tracking to the sync schema. Sync runs on open, unlock, resume, shortly after a local change, and on a 15-second retry while the vault is active. Conflicts are reported on the dashboard and remain queued with the local change preserved. Closing the app leaves the queue on disk.

---

# Architect Notes

Preserve the existing form and repository boundaries. Treat per-entry sync, authorization, and migration as one coordinated feature. Keep Phase 14 focused on entry synchronization and defer UI polish to its own phase.
