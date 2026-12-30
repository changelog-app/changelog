# Manual journal backup

Status: Accepted ([recorded choice A on #234](https://github.com/changelog-app/changelog/issues/234#issuecomment-7732021160)).

## Context
A caregiver needs to move the journal without restoring the whole phone.

## Decision
Share a [versioned JSON file](../backup-format.md) through the system share
sheet. Include every supported event kind, both units preferences and, since version 3, birth date and
sex with their removals. Each new kind must extend the format. Preview imports from Files before merging them by
event ID under [ADR 0002](0002-storage.md). No scheduled export or app upload.

## Consequences
Backups include hidden and edited values. Anyone with the file can read them.
Conflicting payloads under the same ID require review. Restore compares growth
in canonical units without rewriting it. Matching Huckleberry records can
differ in clock; keep the earlier clock only to preserve added legacy corrections.
Keep overlaps from both histories and hold follow-ups with missing targets.
A backup cannot use destination-only records to resolve its follow-ups.
