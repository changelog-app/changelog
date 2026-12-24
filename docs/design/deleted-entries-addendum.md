# Pebble addendum: permanently remove deleted entries

**Approved design: Count first, round 1, variant 1.** [Factory pick on #657](https://github.com/changelog-app/changelog/issues/657#issuecomment-8011975508).
[ADR 0002](../decisions/0002-storage.md#timeline-corrections) still retains deleted data.
Before shipping, update that decision and the [threat model](../THREAT-MODEL.md) with the actual storage and recovery guarantees.

| Settings | Review | Count changed (AX5) | Confirmation (dark) |
|---|---|---|---|
| <img src="mockups/deleted-entries/data-light.png" width="180" alt="Deleted entries in Settings under Data"> | <img src="mockups/deleted-entries/count-light.png" width="180" alt="3 deleted entries and copies that may remain"> | <img src="mockups/deleted-entries/changed-ax5-light.png" width="180" alt="Review 4 entries after the count changed from 3"> | <img src="mockups/deleted-entries/count-confirm-dark.png" width="180" alt="Confirm permanent removal of 3 entries or cancel"> |

## A. Where to start

Place one Deleted entries row under Settings, Data, before Erase this iPhone.
Use a neutral disclosure with a count, never a destructive shortcut.
Count distinct deleted entries in this journal, not edits, timer events or entries already undone.
Show no names, notes or entry previews. Keep ordinary Delete and its Undo.
Wait for an active Undo window to end before offering permanent removal.
No scheduled cleanup or individual selection.
Follow [Settings](settings-addendum.md), [Flat D](flat-addendum.md#decisions) and [Pebble §§8–10](pebble-spec.md#10-screens).

## B. Review and confirmation

Use the existing Settings detail navigation. Back or Cancel leaves the journal alone.
Center the count above “deleted entries” in a full-width band.
Explain that removal clears this iPhone’s journal of those entries and excludes them from new exports and phone backups.
Under “Copies that may remain”, list files already exported, older phone backups and another caregiver’s phone on separate lines.
Place “You can’t undo this.” directly above the action.

“Remove all 3 permanently…” opens a native confirmation dialog. Ask “Remove all 3 deleted entries?”
Explain “This permanently removes them from this iPhone’s journal. You can’t undo this.”
Offer destructive “Remove 3 permanently” and separate “Cancel”. Dismissal cancels. Never default to removal.
For one, use “Remove 1 permanently” and “Remove the deleted entry?”
No Undo on success. Follow [Pebble §§14–16](pebble-spec.md#14-copy).

## C. Review states

Replace the action in place with status and the next safe step.
Recheck the exact reviewed set and sync readiness before committing. Dismiss stale confirmations, even if the total stayed the same.

| State | Copy and behavior |
|---|---|
| Nothing to remove | Row value “None”. Keep review available. “No deleted entries to remove.” No action. |
| Ready | Show count, local scope, future exports and backups, existing copies and irreversibility before the action. |
| Count changed | “4 deleted entries. You reviewed 3. Nothing was removed.” “Review 4 entries” refreshes review only. For equal counts say “The deleted entries changed.” For zero, show empty state. |
| Waiting to sync | “Waiting for changes to sync. Review the entries again when sync finishes.” Allow Back. Never queue removal or require a connection for an unshared journal. |
| Working | Progress indicator and “Removing 3 deleted entries…” Block repeat taps and conflicting writes. Don’t offer Cancel once committed to the write. |
| Interrupted | Reopen and verify the journal first. Old journal: “Removal stopped. Nothing was removed.” Offer “Review again”. Completed write: show Done. Never retry automatically. |
| Done | “Removed 3 deleted entries from this iPhone. New exports and phone backups won’t include them.” Keep the limits visible. Refresh the row and offer Done. |
| Failed | Verified unchanged: “Couldn’t remove the entries. Your journal hasn’t changed.” Offer “Review again”. If unreadable, show the existing journal recovery screen instead of claiming success or failure. |
| Needs newer app | “Update Changelog to continue. This version can’t read the journal.” For an incompatible backup, name the backup instead. Block the unsafe operation. |

Shared logs must keep deletions effective on both phones through sync, replay and restore.
Never claim to erase another phone or server. Keep current sharing and restore restrictions.
Require an intact old or new journal after interruption, with surviving entries, order and totals unchanged.
Only report success once removed content cannot enter later exports or phone backups, including through recovery copies.

## D. Related copy

Name the same Settings row wherever a parent might expect deletion to erase a copy.
Use [Pebble §14](pebble-spec.md#14-copy).

- **Delete dialog:** Keep “Remove from timeline” and Cancel. “This hides the entry. It stays in your journal, exports and phone backups. To remove it permanently from this iPhone, open Settings, then Data, then Deleted entries.”
- **Export notice:** “Anyone with this file can read your journal, including notes.” When deleted content remains, add “This file includes deleted entries. To leave them out, remove them in Settings under Data, then Deleted entries, and start a new export.” Discard stale previews after removal. Never promise that existing files changed.
- **Restore result:** Count only events actually restored. Keep unit and reopen notices. When applicable: “Restored 2 events. Skipped 3 permanently removed entries. The backup file hasn’t changed.” If none restored, omit the restored count and avoid “Already up to date” when entries were skipped. Don’t imply a fresh phone can recognize removals absent from an old file.

## E. Reading and interaction

Use native SwiftUI controls and text styles ([Pebble §§6, 15](pebble-spec.md#15-accessibility)).
Keep 56 pt minimum Settings rows and 44 pt targets. At accessibility sizes stack each value below its label.
Wrap buttons and let the whole review scroll. Keep the destructive action after the warning.
VoiceOver reads “Deleted entries, 3 entries”, then on review reads the count, scope, limits, warning and action.
Focus the changed count or result and announce it once. Return focus to the row on exit.
Check every state in light, dark and AX5. Verify Cancel, long counts and a sync change during confirmation with VoiceOver and Switch Control.

## Rejected

- Round 1, variant 2, Copy by copy: two columns split the limits across several rows.
- Round 1, variant 3, Consequences first: long questions push the list of unaffected copies farther down the page.
