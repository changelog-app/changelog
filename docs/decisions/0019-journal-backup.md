# Manual journal backup

Status: Accepted ([recorded choice A on #234](https://github.com/changelog-app/changelog/issues/234#issuecomment-7732021160)).

## Context
A caregiver needs to move the journal without restoring the whole phone.

## Decision
Share a [versioned JSON file](../backup-format.md) through the system share
sheet. Include every supported event kind and both units preferences. Each new
kind must extend the format. Preview imports from Files before merging them by
event ID under [ADR 0002](0002-storage.md). No scheduled export or app upload.

## Consequences
Backups include hidden and edited values. Anyone with the file can read them.
Conflicting histories require review; restore never chooses one payload over another.
