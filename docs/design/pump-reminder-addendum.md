# Pebble addendum: pump reminder

**Approved design: two halves, round 1, variant 1.** Owner, chat 2027-01-01: "i like design 1".
**Not built yet.** Build after [#985](https://github.com/changelog-app/changelog/issues/985): a pump's time is its start.

One local notification, a set time after the last pump started. Off until someone switches it on.
While it is on, Today's estimate row also shows the next pump.

Owner, same chat: fixed interval first, Automatic as an option; count from the start of the last pump; exactly one
reminder per pump, never repeated, it stays in Notification Center. The coordinator and designer decided the rest.

## A. What does the row show?

| Board | Light | Dark |
|---|---|---|
| Today | <img src="mockups/pump-reminder/row-light.png" width="300" alt="Next feed and next pump side by side, the pump alone while nursing, and six more states, light"> | <img src="mockups/pump-reminder/row-dark.png" width="300" alt="Next feed and next pump side by side, the pump alone while nursing, and six more states, dark"> |
| Notification and Settings | <img src="mockups/pump-reminder/settings-light.png" width="300" alt="Pump reminder in Settings in four states and on the Lock Screen, light"> | <img src="mockups/pump-reminder/settings-dark.png" width="300" alt="Pump reminder in Settings in four states and on the Lock Screen, dark"> |

402 × 874 pt, [main captures](https://github.com/changelog-app/changelog/actions/runs/53173736243), synthetic log.
Clock, row, reminder section and notification are drawn. Pump and bottle trade places on the six-hour line to match the times.
Captions explain the samples, not app copy.

| Reminder | Feed estimate | Nursing | Row |
|---|---|---|---|
| Off | On or off | Any | Unchanged: [feed estimate](feed-estimate-addendum.md), [around now](around-now-addendum.md) |
| On | On | No | Two halves |
| On | Off | No | Pump alone. Leave out "Next feed estimate is off" |
| On | On or off | Yes | Pump alone. The feed estimate hides as before |

**Two halves.** Same place, gaps and 64 pt minimum height as the row today, no band or box.

- Feed left, pump right, even when the pump comes first.
- `glyph-bottle` for the next feed, whatever the last one was: a half circle would suggest a side. `glyph-pump` for the pump.
  28 pt, `logButtonGlyph`, 12 pt to the text, 12 pt between the halves. No clock, chevron or source line.
- Line 1: "Next feed around", "Next pump around", 13/18 Regular, `textSecondary`. Line 2: the time, 17/22 Bold, `textPrimary`.
- From the estimated minute, line 2 is "now". Never "due" or "late", no countdown, no color change.
- No start to count from: line 1 "Next feed" or "Next pump", line 2 "after the first", 16/22 Medium, `textSecondary`.
- Keep a time and its AM or PM together. Once either half would wrap, give each its own full-width line:
  "Next feed: around **10:45 PM**", then "Next pump: around **11:30 PM**". At the largest normal text size: 22/28, 10 pt apart,
  76 pt in all. Never shrink or cut text.

**Pump alone.** The row as it is today, with `glyph-pump` and the chevron: "Next pump: around **3:45 PM**".
Second line, by source: "Every 3h, from your setting.", "Based on recent pumps." or "Using 3h as a fallback."
Half an interval after the estimate: "No pump logged since 12:45 PM". No pump yet: "Next pump: after the first pump", one line.

**Tap.** Each half is its own button. Feed opens its [details](feed-estimate-addendum.md). Pump opens the same sheet about pumps:
start, interval, result, and "Reminder settings" in place of "Estimate settings". Fixed: "Your setting adds 3h to the last pump start."
Nursing closes only the feed's details. Switching the reminder off or erasing closes the pump's.

**Space.** While nursing, the row stands 16 pt above the log buttons and the [six-hour line](first-screen-addendum.md#b-what-fits)
centers in what remains. Measured in the captures: 185 pt for the full line (needs 122), 121 pt for the small one with five buttons
(needs 88). The 375 × 667 pt frame has no line and fits the row. A [saved message](saved-message-addendum.md) covers the row then,
as it covers the estimate at rest, so the line keeps no extra 76 pt free.

## B. When does it come?

- Start of the newest pump plus the interval, as elapsed time. Row and reminder use one result, so "now" and the reminder share their minute.
- At most one pending request. Plan again when a pump is saved, edited, removed or restored, on sync, and when the interval or the log changes.
- A newer pump removes the delivered reminder and plans the next one, whichever iPhone logged it. The other iPhone's pump counts
  once this iPhone has received it. Until then the old reminder can still arrive: background sync is best effort.
- Time already past when planning (a pump logged late, the switch turned on later, a shorter interval): no notification. The row says "now".
- A pump that had its reminder gets no second one, also after an edit or another interval.
- Nights too. Default sound, interruption level `active`, never Time Sensitive, no badge: Focus decides. It also shows while the app is open.
- **Automatic** uses the [feed rules](feed-estimate-addendum.md#c-which-numbers) on pump starts, with one difference: always add the gap to
  the newest pump's start, never to a group's first. Fallback: the last fixed pump interval, 3h at first. Fewer than three pumps a day never
  teach it, so it stays on the fallback and says so. Feeds and pumps never share an interval or a fallback.
- Nursing neither hides nor delays it.

## C. What does it say?

> **Pump reminder**<br>
> The last pump started at 12:45 PM.

Anyone near the locked iPhone can read it. No amount, length, interval, name or advice. iOS's Show Previews setting applies.
Use the local clock format. Plan again when the time zone or clock format changes, so the text stays right.
No buttons. A tap opens the Pump drawer over Today, like [the widget's Pump key](pump-addendum.md#7-pump-sheet). A Pump drawer already open stays as it is.

It is the app's only notification: the feed estimate still never notifies ([Pebble §1](pebble-spec.md#1-principles)).
Widgets still show no pumps, and the widget snapshot gets no new field ([ADR 0002](../decisions/0002-storage.md#widget-snapshot)).

## D. What goes in Settings?

New section PUMP REMINDER (`settingsPumpReminder`) between Next feed estimate and Customize, built from the [same rows](settings-addendum.md#6-rows).

| Row | ID | Control | Rule |
|---|---|---|---|
| Remind me to pump | `pumpReminderEnabled` | Switch, `glyph-pump` | Off at first. The first switch-on asks iOS for permission, nothing else does |
| Pump interval | `pumpInterval` | Value menu, `timer` | Only while on. 3h at first. Automatic, 2h, 2h 30min, 3h, 3h 30min, 4h |
| Allow notifications | `pumpReminderAllow` | Link arrow, `bell.slash` | Only while on and not allowed. Opens Changelog in the iPhone's settings |

| State | Footnote |
|---|---|
| Fixed | "Reminds you 3h after the last pump started." New line: "Only on this iPhone." |
| Automatic | "Estimates the next pump from the last 72 hours of pumps." New line: "Only on this iPhone." |
| Not allowed | "Notifications for Changelog are off, so no reminder arrives. Turn them on in your iPhone’s settings." |
| Off | none |

- Not allowed, at once or later in iOS: the switch stays on and the row keeps the next pump. Check again each time the app comes back.
  Once allowed, plan the reminder without another tap.
- Switching off removes the pending and the delivered reminder and keeps the interval.
- Each iPhone has its own switch and interval. Never sync them or put them in a backup.
  [Erase this iPhone](../sync-design.md#erase-this-iphone) removes both reminders and returns to off and 3h.

## E. Access and checks

- VoiceOver: feed, then pump, each one button with its source: "Next pump: around 3:45 PM. Every 3 hours, from your setting."
  Hint "Shows reminder details". The feed keeps its label and hint. Say nothing when a time turns to "now".
- Voice Control: "Next feed", "Next pump". Targets at least 44 pt. Increase Contrast: glyph color as in the row today.
- Accessibility sizes: two full-width blocks, feed first, each laid out like the row today. Wrap, never shrink.
- Pump interval speaks its value with the footnote, then hides the footnote, like Feed interval. "Allow notifications": hint "Opens your iPhone’s settings".
- Compare every state on the boards, light and dark. Test planning without the real notification center: new, late, edited, removed and
  restored pumps, one from the other iPhone, one reminder per pump, refused then allowed, erase, time zone.
- The build adds the notification to the [threat model](../THREAT-MODEL.md)'s Lock Screen entry: a pump's start time, only after the switch.
  Nothing new leaves the iPhone.

## Rejected

Round 1: variant 2, big times, made an estimate look as certain as an entry; variant 3, one line of what comes next, had no labels and let feed and pump swap places.
