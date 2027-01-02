# Pebble addendum: one main screen

**Approved design: Today, round 3, variant 1.** [Owner approval on #798, 2026-12-28](https://github.com/changelog-app/changelog/issues/798#issuecomment-8147627392).
Today replaces the separate Today and Timeline tabs. Trends stays the second tab, Settings became the third.
[Bottom bar](bottom-bar-addendum.md) replaces the toolbar, the Stop in the grid and the accessory; the boards below show the old places.
Built with [#798](https://github.com/changelog-app/changelog/issues/798).

[Main run 52263626398](https://github.com/changelog-app/changelog/actions/runs/52263626398) supplies the real controls and Timeline.
The two-tab preview joins the selected clock and Growth crops. Keep native glass in the app.
Top and halfway use the same synthetic log. The nursing example uses a separate overnight log.

| Top | Halfway | Previous evening while nursing | Dark |
|---|---|---|---|
| <img src="mockups/main-screen/today-top-light.png" width="190" alt="Last feed above the smaller Last diaper banner"> | <img src="mockups/main-screen/today-half-light.png" width="190" alt="Log buttons above the first day line"> | <img src="mockups/main-screen/today-far-nursing-light.png" width="190" alt="Stop nursing pinned below older entries"> | <img src="mockups/main-screen/today-top-dark.png" width="190" alt="Today in dark mode"> |

## A. What moves

The first screen holds the summary, estimate and log buttons (owner 2026-12-29). Free space after the diaper pushes the
estimate and the buttons to the bottom, right above the tab bar. Below them an 8 pt `surfaceRecessed` strip, the top edge of
the first day, shows where to scroll. No days and no scroll bar
until the first scroll (owner 2026-12-30). The free space scrolls away with the rest. The list never changes height during a drag.
Mockups below the first screen still hold; the top frames predate the free space.
Keep [Bands](flat-addendum.md) over [Pebble §§2–11](pebble-spec.md): same palettes, type, glyphs, insets and row heights.

No title row; VoiceOver names the page Today or Tonight. Leave the large Last feed banner unchanged.
Place a smaller full-width `surfaceRecessed` band 12 pt below it. Center the diaper glyph and “Last diaper”,
then elapsed time in `timelineElapsed` (22/28 pt bold at default size), then kind and caregiver when shared.
Give elapsed time the full line so “8h 50min ago” stays together. Keep the Timeline time column for history only.

The estimate and two-column strip follow. Everything scrolls in one list. Reverse the scroll to bring each control back.
Nothing stays above history. Remove the separate last bottle, nursing and pump rows.
Keep the estimate source, disclosure and detail sheet.
With the [pump reminder](pump-reminder-addendum.md) on (not built yet), the next pump shares that row and stays there alone while nursing.
Never collapse controls under an active press, radial gesture or assistive focus. A scroll cancels a tap.
Clip hit testing to the visible list. Reveal a partly covered target fully before activation; never log from a sliver.
Keep a 44 pt minimum target and scroll clearance above footers.

## B. Navigation and history

Use one list with two scroll destinations ([Pebble §10](pebble-spec.md#10-screens)).
Launch at the top. Keep Settings and + in the [bottom bar](bottom-bar-addendum.md) at every depth.
Use the existing picker, including Note and past entries. Trends keeps its own navigation.

- Today links, the widget Today URL, timer intents and Live Activity opens select the top, even from deep history.
  Keep requested sheets and quick actions. Timeline opens go to the newest day. Entry links reveal the matching row by ID.
  Return from Settings, Trends or editing to the same entry and offset. Reselect the main tab to return to the top.
- Keep the [day line](widgets-addendum.md); the newest day has none while the [last six hours](first-screen-addendum.md) show on top. Keep Tonight grouping, part-of-day bands, totals and newest-first entries.
  A mark reveals and highlights its row. A row opens its editor. Keep [swipe Delete and Undo](timeline-swipe-addendum.md).
  Show an open session once, in the summary. Keep its day mark and editing route. Never offer Delete while running.
- First scroll brings the newest day right under the buttons: no gap, jump or spinner. The newest 14 days then stay until relaunch or erase. Older ones go after a second at the top and load again on the way down; nothing moves.
  Scroll bar: hidden until one visible screen down, flashes once there, gone again at the top. Never on a log too short for that.
- Use the current lazy Timeline list. Give the summary a stable identity. Keep grouping independent of second and minute ticks.
  Preserve the visible row across sync, midnight and footer changes. On removal anchor its next neighbor.

## C. Nursing timer and Pump

[Owner direction](https://github.com/changelog-app/changelog/issues/798#issuecomment-8147142952):
[#807](https://github.com/changelog-app/changelog/issues/807) lands first. Only nursing runs a timer.
Pump in the grid, the widget and the + picker opens the same Pump sheet directly.
Keep the amount and time rings. Pump entries stay editable in history and never count as feeds.
Logging a pump leaves nursing and the estimate rules unchanged.

Pin Stop nursing and Switch right above the tabs on every page ([bottom bar §C](bottom-bar-addendum.md#c-what-stays-reachable-pebble-11-1516)).
During nursing, replace Last feed with the nursing band. Keep the diaper below it and hide the feed estimate.

Nursing leaves the grid while a feed runs; three buttons left form one row. Stop shows even if Nursing is hidden. Never two active copies.
Stop at tap time. Keep radial actions on Today and Undo. A failed stop leaves Stop nursing reachable.

## D. Empty, offline and feedback

Feedback floats over the page and moves nothing: [saved message](saved-message-addendum.md) above the log buttons or the bar, failed saves at the top ([Pebble §§11, 14–16](pebble-spec.md#14-copy)).

- Empty: “Nothing here yet. Your first entry starts the day.” Omit missing diaper, empty charts and duplicate empty text.
  Center the text in the upper free space, without a Last feed band or six-hour line ([board](bottom-bar-addendum.md)).
  Keep the estimate's first-feed or off state and all configured actions. With entries but no feed, show “No feeds yet.”
- Keep [Offline](sharing-addendum.md) in Today's footer, above Stop, when shared sync is unavailable. It opens Settings › Caregivers.
  Keep local logging, unsent row indicators and newer-entry notices. Healthy sync stays silent.
- Confirm local saves once: a new entry for eight seconds with [Undo and Edit](quick-log-addendum.md#38-after-a-save-on-today-banner-with-undo-and-edit),
  an [amount slide](timeline-amount-addendum.md) for eight with Undo, other saves for four. On failure keep the entry, time, reason, Retry and Discard.
  Failures newest first over the top of the page, never over Stop. Nothing scrolls.
- After a removal show “Entry removed from Timeline” and “Undo” for eight seconds.
  Scrolling never dismisses it. Restore the original row on success. A failed Undo stands at the top with reason and Retry.
  Apply Timeline's VoiceOver and Switch Control hold on every page. Release on logging, leaving, Dismiss or another removal.

## E. Fit and access

Use native scrolling at all accessibility sizes ([Pebble §15](pebble-spec.md#15-accessibility), [#422 choice A](https://github.com/changelog-app/changelog/issues/422)).

- Check the smallest supported iPhone in portrait at default text, including a 375 × 667 pt layout.
  Fit the idle banner, diaper, estimate and four actions between the bars. Spend spare space between diaper and estimate.
  Taller content has no free space and scrolls: nothing is squeezed.
  On short screens keep the mini banner and joined strip. Use compact localized units if needed to fit elapsed time on one line.
  Never shrink type or targets. Let history start below the fold. Running bands may scroll.
- Free space follows a notice, timer or another number of buttons, never a message. With a 0.4 s spring; none with Reduce Motion.
  While scrolled it keeps its height, so the rows being read stay put. Accessibility sizes have no free space and no strip.
  The newer-entries notice sits under the buttons, in the same row, so the first screen makes room for it.
- At the top the first day title stays hidden, else it shows cut off beside the floating tab bar. VoiceOver keeps it.
- Before the first scroll VoiceOver and Switch Control find one button after the actions, “Show entries”. It builds the days and
  moves focus to the newest day heading. Same at accessibility sizes.
- At accessibility sizes, put full-width log actions in slot order **above** the bands.
  Stack the pinned Stop nursing and Switch.
  Wrap all details, move times under titles and keep the AM/PM day lines. At AX5 long
  messages scroll inside; Undo and Edit stay pinned above the tray. Inset by measured footer height.
- VoiceOver follows visual order: summary, diaper, estimate, actions,
  day heading, line, part headings and entries. At accessibility sizes read actions before summary.
  Then Offline if present, Stop and Switch, tabs, +. Focus the visible Stop after a non-radial start.
  Read elapsed time on focus only. Keep Edit as default and one Delete action per eligible row.
  Reveal focused items fully. Announce save results once. Preserve focus when controls move.
- Reduce Motion: direct scroll only. Swap pinned states without sliding, scaling, snapping or animated number changes.
  Keep the same boundaries and focus. Check Voice Control names, Switch Control traversal and Increase Contrast.

## F. Build evidence

Move existing Today and Timeline cases to the unified screen without adding launches. Match the four approved frames.
Capture top, halfway and far in light and dark, idle and nursing. Check Pump opens its sheet while nursing.
Check AX5 and Undo above Stop nursing on the smallest phone.
Compare open time and scrolling against main's Timeline on the same phone with months of synthetic entries.

## Rejected

- Round 1: the accessory still paired Pump with Stop nursing. [Only nursing runs a timer after #807](https://github.com/changelog-app/changelog/issues/798#issuecomment-8147142952).
- Round 2, Today: the narrow diaper time column wrapped “8h 50min ago”. The [owner chose a mini banner](https://github.com/changelog-app/changelog/issues/798#issuecomment-8147426170).
- Round 2, Log: equal banners gave the diaper as much weight as the last feed.
- Round 2, Journal: folding one action row at a time broke the continuous scroll the owner kept in Today.
