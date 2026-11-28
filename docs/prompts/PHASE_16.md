# Phase 16 — Change-Only Vault Sync

---

## Phase Status

**Status:** Implementation and verification.

**Previous Phase:** Phase 15 — Local Documents & Practical Entry Forms.

---

# Objective

Keep shared vaults up to date without rereading the whole vault every 15 seconds.

# Current Application State

SQLite keeps local entries and pending uploads. Firestore stores one record for each shared entry. The active vault repeatedly downloads the entire entry collection. Documents are local only.

# Scope

## Included

- One initial server load for each account and vault on a device.
- Automatic delivery of changes while the vault is open and unlocked.
- Catch-up after reopening, retry for offline uploads, and a Sync Now button.

## Explicitly Excluded

- Moving the vault into one record, adding entry quotas, or sending local Documents to the cloud.
- Recycle Bin and attachment-size limits remain follow-up work. Existing deletion markers are preserved.

# User Flow

Save an entry normally. It is available locally right away. Online devices see the changed entry automatically. Offline devices catch up on reconnect or when the vault opens again. Sync Now is an optional manual retry.

# Core Architecture

- Every shared entry write and deletion includes a server-generated change timestamp.
- The first server snapshot includes legacy records without timestamps. After applying it, store a timestamp checkpoint in SQLite per account and vault.
- Listen from the saved timestamp on subsequent opens. Include ties and discard duplicate revisions. Cached or unconfirmed snapshots do not advance the checkpoint.
- Cancel the listener on lock, sign-out, or vault switch. Retry pending writes independently of incoming changes.

# Files Expected To Be Modified

- SQLite migration and checkpoint storage.
- Entry sync service and dashboard sync controls.
- Firestore rules enforcing server timestamps.

# Dependencies & Rollout

Uses the existing SQLite and Firebase packages. Test with isolated accounts. Deploy the rules and update all writing devices together because older builds cannot write timestamped records.

# Acceptance Criteria

- Idle devices do not repeat full vault reads.
- Edits and deletes arrive automatically while open and catch up after reopening.
- Offline changes remain queued across restart. Document files and previous passwords stay local.
- Reconnecting or retrying does not undo a newer revision or lose an unsent draft.

# Manual Testing Checklist

1. Open a test vault on two devices, including legacy entries without timestamps. Confirm all entries appear.
2. Edit and delete an entry on the first device. Verify the other device updates automatically.
3. Close the second device, make a change, and reopen it. Verify catch-up and check that Sync Now still works.
4. Save offline, close the app, reopen with internet, and confirm one cloud result. Repeat while leaving the vault open.
5. Lock, switch vaults, and sign out during sync. Confirm no changes leak between sessions.
6. Compare Firestore reads for the same idle interval before and after. Allow for initial loads, reconnects, and permission checks.

# Risks

Legacy builds must upgrade before making shared changes. A first load or reconnect can still use Firestore reads. Review measured usage before claiming a specific reduction.

# Exit Criteria

Static analysis and the two-device smoke test pass. Verify the Firestore rules in a test project before live deployment.
