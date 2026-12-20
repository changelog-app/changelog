# Product

## Goals and principles

Routine care fast to record, easy to understand across two caregivers. One
glance should answer last feed, side or amount, estimated next feed. Minimize time
from locked device to verified save. Log now, fix later; timers are stored
events. Design for one hand, darkness, quiet. Never say item logged until
saved. Label estimates as estimates, never alarms. No ads or third-party SDKs
beyond selected backend dependencies.

## MVP checklist

- [x] Quick log: bottle, nursing timer with optional side and mid-feed side switching, wet/dirty/mixed diaper.
- [x] Siri App Shortcuts: log a bottle, diaper or pump; start or stop nursing or pumping; ask when the last feed was. Locked-phone execution and the unlock-once reply are not yet verified on a device.
- [ ] Control Center and Action-button log controls: Log bottle, Nursing and Log diaper. Included in internal TestFlight builds; [unverified on a locked iPhone](ARCHITECTURE.md#locked-device-check-for-controls) until the owner reports the check.
- [x] Care times widgets: feed and diaper times on small Home and opt-in Lock Screen widgets; feed details on medium, plus daily totals and recent entries on large.
- [x] Editable timeline with confirmed delete and undo.
- [x] Next-feed estimate using a parent-set interval.
- [x] Raw growth measurements in metric or imperial units. Free-text notes in Timeline.
- [ ] Two-caregiver sync.
- [ ] Live Activity: partner's running feed on both Lock Screens.
- [x] Pumping (timer or past entry, amount) and bottle milk type (breast milk / formula).
- [x] Huckleberry CSV import.
- [x] JSON backup and restore. [Version 1](backup-format.md) covers every current event kind, including corrections, growth and notes, plus volume and growth units. Each new event kind must extend the format and pass a round-trip test.

## Non-goals

Sleep tracking out of scope. Diaper size, color and consistency out of scope.
Estimates not medical advice or alarms.
No advertising or unrelated third-party analytics SDKs.
