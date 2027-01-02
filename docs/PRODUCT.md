# Product

## Goals and principles

Routine care fast to record, easy to understand across two caregivers. One
glance should answer last feed, side or amount, estimated next feed. Minimize time
from locked device to verified save. Log now, fix later; timers are stored
events. Design for one hand, darkness, quiet. Never say item logged until
saved. Label estimates as estimates, never alarms. No ads or third-party SDKs
beyond selected backend dependencies and Sentry, which starts only after a yes
([ADR 0029](decisions/0029-crash-and-usage-reports.md)).

## MVP checklist

- [x] Quick log: bottle, nursing timer with optional side and mid-feed switching, wet/dirty/mixed diaper. Finished feeds show time per side in one entry.
- [x] Siri App Shortcuts: log a bottle, diaper or pump; start or stop nursing; ask when the last feed was. Locked-phone execution and the unlock-once reply are not yet verified on a device.
- [x] Care times widgets: feed and diaper times on small Home and opt-in Lock Screen widgets; feed details on medium, plus daily totals and recent entries on large.
- [x] Editable timeline with delete and undo: swipe an entry, or tap it and Delete; both at once with Undo ([owner choice A on #770](https://github.com/changelog-app/changelog/issues/770), [owner on #882](https://github.com/changelog-app/changelog/issues/882)). An entry opens in the drawer that logs it. Closing saves a valid change, with Undo; a wrong value is never saved.
- [x] Next-feed estimate using a parent-set interval.
- [ ] First run on a phone without a log: welcome, practice with the real ring, sample day and widgets, then start, join or bring a log and pick units. Skip on every page after Welcome. Settings › About shows the introduction again ([design](design/first-run-addendum.md)).
- [x] Raw growth measurements in metric or imperial units. Free-text notes among Today's entries.
- [ ] Trends: feeding, diapers, pumping and growth by week or month, growth also over all time ([design](design/trends-addendum.md)). Recorded values, plus WHO growth percentiles for the first two years once birth date and sex are set in Settings; both optional ([#884](https://github.com/changelog-app/changelog/issues/884), [design](design/growth-percentiles-addendum.md)). Weight also shows the measured gain per day and, inside strict limits, a soft shade for where it may be today, never a number ([ADR 0027](decisions/0027-weight-band.md)).
- [ ] Two-caregiver sync.
- [ ] Live Activity: partner's running feed on both Lock Screens.
- [x] Pumping (amount, duration, time; no timer) and bottle milk type (breast milk / formula).
- [x] Huckleberry CSV import.
- [x] JSON backup and restore. [The format](backup-format.md) covers every current event kind, including corrections, growth and notes, plus volume and growth units, birth date and sex. Each new event kind must extend the format and pass a round-trip test.

## Non-goals

Sleep tracking out of scope. Diaper size, color and consistency out of scope.
Estimates not medical advice or alarms. The [pump reminder](design/pump-reminder-addendum.md) (approved, not
built yet) is the only notification, off until someone switches it on.
No advertising. No third-party analytics SDKs except Sentry for crashes, problems, speed and feature use
([owner, 2027-01-01](decisions/0029-crash-and-usage-reports.md)): off until a yes. They name the kind of entry, never what it says.
No feedback form, no session replay.
