# Journal backup format

A backup is one UTF-8 JSON object. Synthetic example:

```json
{
  "format": "changelog-backup",
  "version": 2,
  "exportedAt": 60,
  "volumeUnit": "milliliters",
  "growthUnits": "metric",
  "events": [
    {"v":2,"id":"00000000-0000-4000-8000-000000000001","at":978307200000,"by":null,"hlc":[978307200000,0],"type":"diaper","diaper":"wet"}
  ]
}
```

All six fields are required. `exportedAt` counts seconds since 2001-01-01 00:00 UTC
(Foundation `Date`). Event `at` counts **milliseconds since 1970**. Volume display
units are `milliliters` or `fluidOunces`; growth display units are `metric` or
`imperial`. Neither preference changes the units recorded in an event.

Version 2 supports gram weights, for example `{"value":4200,"unit":"grams"}`.
Export each quantity in its stored unit, including correction replacements.
New measurements use grams and centimeters. A backup can also contain
`kilograms`, `pounds` or `inches`. Restore preserves those units from both
v1 and v2 backups. The local growth upgrade is separate from restore.

`events` holds journal history in replay order, not visible Timeline rows. Each event
follows what it names: its start or stop, and what a correction had seen. IDs are
unique. An empty array is valid. See the [event field table](sync-design.md#2-event-format-v2)
for bottles, diapers, nursing, pumping, stop undos, growth, notes and corrections.
Keep correction targets, replacements, deletions, caregiver IDs and clocks.
Legacy events whose timestamps cannot round-trip through Unix milliseconds use
their original event shape: `id`, `date` (Foundation seconds) and tagged `kind`.

The preview counts events, including hidden history. Its range spans event dates,
not the time the backup was shared. For a shared ID, compare decoded events,
including the clock, stored value and unit. Skip exact matches. For example, a
pre-upgrade backup with `4.2 kilograms` conflicts with `4200 grams` under the same ID;
restoring that backup to an empty journal keeps `4.2 kilograms`. A restore never replaces the journal
with only the imported entries. The backup must replay on its own: a correction
cannot target an entry found only on the destination phone. A shared log can hold changes no
single phone allows: both phones delete one entry, or log overlapping sessions. If an event
doesn't fit the history before it, restore checks it against what its author had seen of that
entry. Kinds, times and targets must still be valid, and entries from an unrelated history still
can't overlap. Phones can store shared entries in different orders. Restore keeps each
history’s replay order, using shared IDs as anchors and local events first on
timestamp ties. Apply units only after the merge succeeds.

New event kinds require a new backup version and round-trip tests. Keep readers
for supported older versions. Reject unknown versions and kinds; never export a
partial history from a journal this build cannot fully read.

### Downgrade check

The pre-grams reader at `57258f3` skips a gram-weight row but preserves its bytes
across append and replay. While the row is present, that reader refuses backup
export and restore. Older readers cannot open a v2 backup. Update the app first.

To reproduce with the actual old reader, run from the repository root:

```sh
temp=$(mktemp -d)
git archive 57258f3817857336e989d1b81fcee6a2906df349 Packages/Core | tar -x -C "$temp"
cp tests/compatibility/GrowthDowngradeTests.swift "$temp/Packages/Core/Tests/CoreTests/"
swift test --package-path "$temp/Packages/Core" --filter preGramsReaderKeepsUnknownRowAndRefusesPartialBackup
```
