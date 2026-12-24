# Pebble addendum: entries that need a newer version

**Approved design: pending.** Draft round 1 for [#656](https://github.com/changelog-app/changelog/issues/656).
[Flat surfaces](flat-addendum.md) supersedes [Pebble](pebble-spec.md) on layout. Synthetic examples from [main run 51586388356](https://github.com/changelog-app/changelog/actions/runs/51586388356).

## A. Where should Timeline explain the gap?

| 1. Band, caught up | 2. Inline, sync off | 3. Leading count, catch-up failed |
|---|---|---|
| <img src="mockups/newer-entries/r1/band-light.png" width="200" alt="Update notice between All entries synced and the first day"> | <img src="mockups/newer-entries/r1/inline-light.png" width="200" alt="One unreadable entry below a running timer"> | <img src="mockups/newer-entries/r1/count-light.png" width="200" alt="Two unreadable entries separate from the sync retry action"> |

Recommend 1. The band separates a log-wide count from day totals and sync errors.
Inline saves height but blends into the summary. A large count competes with elapsed time.
Each layout works with sharing on or off. Keep the sync line, running timers and failed saves in their existing order.
Insert one scrolling notice before the first day. With no readable entries, replace “No entries yet.” with the notice alone.
Keep Add, edit, delete and sync available for supported entries. Keep Retry specific to sync.

Use `surfaceRecessed`, 24 pt reading insets, 12 pt vertical padding and 4 pt between headline and `meta`.
No dismiss control, store link or overlay. Follow [Pebble §§3, 6, 8, 10–11](pebble-spec.md).

## B. What does the count mean?

Recommend the current log’s count across all days. Use [Pebble §14](pebble-spec.md):

- “1 entry needs a newer version of Changelog.”
- “2 entries need a newer version of Changelog.” Substitute the actual count.
- “Some entries need a newer version of Changelog.” Use only when unsupported history is confirmed but the entry count is unknown.

Follow with “Update the app to see everything.” Count unreadable entries once, never pending uploads or repeated deliveries.
`Journal.skippedLineCount()` counts unsupported lines. Verify the mapping before labeling lines as entries.
Refresh from the selected log on launch, catch-up, restore and log switch. Never carry a count across logs.
Clear automatically when rereading finds zero, including after an update. A failed read is not zero.
Never infer a type, time or caregiver from unreadable data.

## C. Can a synced phone still have gaps?

<img src="mockups/newer-entries/r1/caregivers-dark.png" width="200" alt="Caregivers shows Synced and the update notice below last sync">

Recommend keeping [sharing status](sharing-addendum.md) intact. “Synced” describes delivery.
On Caregivers and Sync status, place the two sentences below last success and pending details, before actions.
In Settings, append them below the Caregivers value within the same link. Let the row grow.

| State | Keep alongside the notice |
|---|---|
| Caught up | Synced and last success where shown |
| Offline or failed | Actual status, unsent count and existing retry options |
| Sharing ended or off | Ended or local status. Keep the notice for retained entries. Don’t add a Sync status link. |

Recommend leaving Today unchanged per [sharing S3](sharing-addendum.md). No owner choice extends this round to Today.

## D. What happens when a backup stops?

<img src="mockups/newer-entries/r1/export-light.png" width="200" alt="Export backup explains the update and confirms no file was created">

Recommend an inline result instead of a partial preview or share action. Keep Back and unaffected archive choices.
For unsupported history only, use B’s first sentence for the affected log, then:

| Operation | Ending |
|---|---|
| Export backup | Update the app to export this backup. Your entries are still on this iPhone. No file was created. |
| Archived export | Update the app to export this archive. The archive hasn’t changed. |
| Restore | Update the app to restore this backup. Your log hasn’t changed. |
| Import | Update the app to import these entries. Your log hasn’t changed. |

Never substitute the active log’s count for a file or archive. Preserve the original data. Keep other failure messages distinct.

## E. How should VoiceOver read it?

<img src="mockups/newer-entries/r1/empty-ax5-dark.png" width="200" alt="At AX5 the explanation replaces the empty Timeline prompt">

Recommend one static text element in visual order, with the count in the sentence. In Settings, include it once in the link value.
Announce once when the notice first appears. Keep focus in place. Don’t repeat on refresh or count changes.
Read a blocked operation’s result in context. Keep Retry a separate 44 pt minimum target.

Follow [Pebble §15](pebble-spec.md). At accessibility sizes stack the text, return any leading count to the sentence and allow scrolling.
Check light and dark at default and AX5 across A–D, including zero, one and many entries. Verify VoiceOver order, sync retry and automatic clearing on device.
