# Journal backup format

A backup is one UTF-8 JSON object. Synthetic example:

```json
{
  "format": "changelog-backup",
  "version": 1,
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

`events` holds journal history in replay order, not visible Timeline rows. IDs are
unique. An empty array is valid. See the [event field table](sync-design.md#2-event-format-v2)
for bottles, diapers, nursing, pumping, stop undos, growth, notes and corrections.
Keep correction targets, replacements, deletions, caregiver IDs and clocks.
Legacy events whose timestamps cannot round-trip through Unix milliseconds use
their original event shape: `id`, `date` (Foundation seconds) and tagged `kind`.

The preview counts events, including hidden history. Its range spans event dates,
not the time the backup was shared. Importing matching IDs skips them; reusing an
ID for different content rejects the merge. A restore never replaces the journal
with only the imported entries. The backup must replay on its own: a correction
cannot target an entry found only on the destination phone. Restore keeps each
history’s replay order, using shared IDs as anchors and local events first on
timestamp ties. Apply units only after the merge succeeds.

New event kinds require a new backup version and round-trip tests. Keep readers
for supported older versions. Reject unknown versions and kinds; never export a
partial history from a journal this build cannot fully read.
