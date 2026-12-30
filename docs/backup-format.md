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

All six fields are required. Version 3 adds `birthDetails`, see below. `exportedAt` counts seconds since 2001-01-01 00:00 UTC
(Foundation `Date`). Event `at` counts **milliseconds since 1970**. Volume display
units are `milliliters` or `fluidOunces`; growth display units are `metric` or
`imperial`. Neither preference changes the units recorded in an event.

Version 2 supports gram weights, for example `{"value":4200,"unit":"grams"}`.
Export each quantity in its stored unit, including correction replacements.
New measurements use grams and centimeters. A backup can also contain
`kilograms`, `pounds` or `inches`. Restore preserves those units from both
v1, v2 and v3 backups. The local growth upgrade is separate from restore.

`events` holds journal history in replay order, not visible Timeline rows. IDs are
unique. An empty array is valid. See the [event field table](sync-design.md#2-event-format-v2)
for bottles, diapers, nursing, pumping, stop undos, growth, notes and corrections.
Keep correction targets, replacements, deletions, caregiver IDs and clocks.
Legacy events whose timestamps cannot round-trip through Unix milliseconds use
their original event shape: `id`, `date` (Foundation seconds) and tagged `kind`.

Version 3 is version 2 plus the birth date and sex saved on this phone or in its shared log:

```json
"birthDetails": {
  "birthDate": {"id":"00000000-0000-4000-8000-000000000002","value":"2026-08-06","stamp":{"wall":1785974400000,"counter":0}},
  "sex": {"id":"00000000-0000-4000-8000-000000000003","stamp":{"wall":1785974400000,"counter":0}}
}
```

Each field is optional. No `value`: removed; the removal travels too, so an old backup can't undo it.
`sex` is `female` or `male`. `seen`, if present, is the removal this value came after. Export writes version 3 only
if a field was ever set, else version 2: older builds then still read the file. Restore takes both fields as a set,
only on a phone that never had either and shares no log. Otherwise its own values and removals stay.

The preview counts events, including hidden history. Its range spans event dates,
not the time the backup was shared. Shared IDs must match in content and clock,
with two exceptions:

- Compare growth in canonical units without rounding. Under the same ID and
  clock, `4.2 kilograms` matches `4200 grams`. Keep the destination's stored unit.
  Restore to an empty journal keeps the backup's unit.
- Independent Huckleberry imports get different clocks. Match only importer
  records with the same ID and payload, including their timestamps. Keep the
  local clock unless an added correction has empty `observed`. Then keep the
  earlier clock on matching records for that entry, including its imported stop.

Restore checks references across the whole backup. A target missing from both
journals stays held and invisible until it arrives, as in sync. Export writes such held
events too; it is never refused because a referenced entry is missing. Refuse a backup
whose follow-up targets or `observed` list names a record found only on the destination phone. Keep
concurrent corrections and overlapping or open sessions from both journals.

Restore uses shared IDs as anchors and puts local events first on timestamp ties.
When arrival orders disagree or an insertion would split a legacy line, append
only missing records in backup order. Apply units only after the merge succeeds.

New event kinds require a new backup version and round-trip tests. Keep readers
for supported older versions. Reject unknown versions and kinds; never export a
partial history from a journal this build cannot fully read.
If unsupported history blocks export, archived export, restore or import,
show the [update notice](design/newer-entries-addendum.md) for the affected
journal or archive. If only removed entries are affected, say so. Leave
the source unchanged. A newer backup file has its own version error.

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
