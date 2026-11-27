# Phase 15 — Local Documents & Practical Entry Forms

---

## Phase Status

**Status:** Implementation ready for device verification.

**Previous Phase:** Phase 14 — Continuous SQLite ↔ Firestore Entry Synchronization.

**Next Phase:** To be defined after verification.

---

# Objective

Let users attach and open documents on their own device. Make the six existing entry forms useful for real records, starting with Joint bank accounts. Preserve existing entries and the Phase 14 sync behavior for other categories.

---

# Current Application State

All six categories use one form renderer and shared field definitions. Joint currently has two holder names and a relationship. Share Market is the only category with dedicated username and password fields. Documents currently has name, type, and issue date, with no attached files.

---

# Scope

## Included

- Update the existing six forms with the fields below.
- Add, view, replace, and remove a local PDF or image attachment from a Documents entry.
- Keep Documents entries and attachments on the device where they were added. Apply this rule to metadata, filenames, paths, and file contents.
- Verify existing entries remain readable and editable on Android and Windows.

## Explicitly Excluded

- Cloud document backup or sharing, OCR, and attachment links in shared entries.
- New categories, banking integration, payment flows, and visual redesign.
- Deletion of local Documents as part of cloud cleanup. When the vault owner syncs, replace any legacy cloud Documents payload with a deletion marker and retain existing local copies.

---

# Field Audit & Requirements

| Category | What it has today | Proposed additions |
| --- | --- | --- |
| Personal | Name, email, phone, address | Date of birth, alternate contact, notes. Keep this a personal information record. |
| Corporate | Company name, GST number, registration number | Registered address, contact name, official email and phone, website, notes. |
| Share Market | Broker, Demat number, trading account, website, username, password, notes | Client ID and registered email or mobile. Keep identifiers separate from login credentials. |
| Joint | Primary holder, secondary holder, relationship | Bank name, account number, account type, branch, IFSC, login website, username, password, notes. |
| Documents | Name, type, issue date | Document number, notes, required local attachment when creating an entry. |
| Information | Title, description | Optional reference link. Keep the form short for general notes. |

# User Flow

1. To save a Joint account, choose Joint, enter the available bank and holder details, then review and save. Show masking for the password during entry and review. Reuse the existing credentials section on the details screen.
2. To save a document, choose Documents, enter its details, and attach a PDF or image directly in the form. The file is required before review and save. Show **Only on this device**. Open, replace, or remove the file from Details.
3. Only Joint opens the Primary/Secondary owner selection. Other categories open their form directly.

---

# Core Architecture

- Keep the existing form definitions, renderer, and repository boundary. Keep existing field labels as stored keys. Introduce new fields as optional so previously saved entries remain valid.
- Treat account numbers, IFSC, and government or brokerage IDs as strings. Preserve leading zeros. Apply email, date, and identifier validation only where it fits the field.
- Reuse the existing credential masking and previous-password handling for Joint. Keep previous passwords out of sync payloads and credentials out of search previews.
- Copy attachments into app-managed local storage. Store attachment references separately from the entry payload. A missing file must produce a clear message while leaving its entry readable.
- Enforce the local-only Documents rule in the repository and sync layer. Account for Documents operations already queued under Phase 14, including edits and deletes. Check compatibility with older clients before changing server policy.

---

# Files Expected To Be Modified

- Shared field definitions, form review, and entry details.
- Entry repository, local database schema, and sync service for the Documents boundary.
- Android and Windows configuration only if required by the selected file picker or opener.

# Files Expected To Be Created

- A local attachment storage component and focused verification coverage for the local-only boundary and attachment lifecycle.

# Dependencies

Requires Phases 10, 12, and 14. Use file_selector for native selection and open_file to hand a local attachment to the installed viewer. Flutter's core widgets do not provide either platform integration.

---

# Acceptance Criteria

- A Joint entry can hold realistic bank account details, including a masked login password, and a Phase 14 Joint entry can still be edited.
- New fields work consistently in create, edit, review, and details.
- Documents entries and files stay local across offline save, restart, and reconnect. Another approved account or device does not receive them.
- Users can open, replace, and remove local PDF and image files. Cancelled or failed selections leave the saved entry intact.
- Phase 14 syncing still works for non-Documents entries. No previous password is written to cloud data.

---

# Manual Testing Checklist

Run `flutter pub get` from `app/` and fully restart the app so the native plugins load. Deploy the updated Firestore rules to the intended test project before checking the cloud boundary. The app checks for legacy cloud Documents when an owner syncs that vault. It clears only confirmed Documents payloads and keeps local copies.

1. Create and edit a sample entry in each category on Windows and Android.
2. Open an old Joint entry, save without filling the new fields, then add an account number with leading zeros and a sample password. Verify correct display and masking.
3. Try creating a Documents entry without a file and confirm it cannot be saved. Attach a PDF and an image to separate entries. Open them offline, restart, replace one, and remove the other.
4. Reconnect and check a second approved account and the test Firestore project. Verify the document records and files did not upload while a non-Documents entry still syncs.
5. Check upgrade behavior with a pre-existing local document and a queued Phase 14 document operation. Verify local retention and no new upload.

---

# Risks

- Existing synced Documents records require an explicit cleanup decision. New local-only behavior does not recall data already received by another device.
- An external file picker path can become invalid. Use a managed copy and avoid deleting the old file before a replacement succeeds.
- Field labels are persisted as keys. Renaming them can hide previously saved values.

---

# Deliverables & Exit Criteria

Record files changed, dependencies, setup, and verification results. Complete static analysis and Android and Windows checks before committing.

---

# Architect Notes

Keep additions focused on fields users actually need. Make essential Joint account details easy to find while leaving credentials and other optional information clearly grouped. Preserve the existing design for the later UI phase.
