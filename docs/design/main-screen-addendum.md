# Pebble addendum: one main screen

**Approved design: pending.** Round 2, [owner pick on #798](https://github.com/changelog-app/changelog/issues/798).
Draft only. The [Mac builder](https://github.com/changelog-app/changelog/issues/798#issuecomment-8146810646) implements the chosen direction after design merges.

[Main run 52263626398](https://github.com/changelog-app/changelog/actions/runs/52263626398) supplies the real controls and Timeline.
The two-tab preview joins the selected clock and Growth crops. Keep native glass in the app.
Top and halfway use the same synthetic log. The nursing example uses a separate overnight log.

| [Round 2](mockups/main-screen/r2/round.json) | Top | Halfway | Previous evening while nursing | Dark |
|---|---|---|---|---|
| 1. Today | [Quiet row](mockups/main-screen/r2/today-top-light.png) | [Whole strip](mockups/main-screen/r2/today-half-light.png) | [Clear list](mockups/main-screen/r2/today-far-nursing-light.png) | [Top](mockups/main-screen/r2/today-top-dark.png) |
| 2. Log | [Paired banners](mockups/main-screen/r2/log-top-light.png) | [Compact feed](mockups/main-screen/r2/log-half-light.png) | [Pinned session](mockups/main-screen/r2/log-far-nursing-light.png) | [Top](mockups/main-screen/r2/log-top-dark.png) |
| 3. Journal | [Shared band](mockups/main-screen/r2/journal-top-light.png) | [One row](mockups/main-screen/r2/journal-half-light.png) | [Date title](mockups/main-screen/r2/journal-far-nursing-light.png) | [Top](mockups/main-screen/r2/journal-top-dark.png) |

## A. What moves

**Recommend 1.** The first day line shows where to scroll. The list never changes height during a drag.
Keep [Bands](flat-addendum.md) over [Pebble §§2–11](pebble-spec.md): same palettes, type, glyphs, insets and row heights.

1. **Today.** Keep Today/Tonight in the inline title. Put the existing diaper row below Last feed.
   The estimate and two-column strip follow. Everything scrolls in one list. Reverse the scroll to bring each control back.
   Only the toolbar stays above history.
2. **Log.** Give Last diaper the same full-width band and elapsed type as Last feed.
   Dock the strip above the tabs. Once the feed band clears the toolbar, replace it with the compact feed summary.
   Release the entire dock and its inset together. Restore both when the full banner returns.
   Keep the first visible entry still during this change. More room for elapsed times, less for history.
3. **Journal.** End the feed band with a centered diaper detail. Split the strip into two rows below the estimate.
   As the summary passes under the toolbar, fold the first row away. Fold the second when the estimate passes.
   Reverse at the same boundaries. Keep each row's slot order. Once history reaches the toolbar, show the first visible
   entry's day there. Restore Journal above history. Fall back to the short localized date if needed.

All three remove the separate last bottle, nursing and pump rows. Keep the estimate source, disclosure and detail sheet.
Never collapse controls under an active press, radial gesture or assistive focus. A scroll cancels a tap.
Clip hit testing to the visible list. Reveal a partly covered target fully before activation; never log from a sliver.
Keep a 44 pt minimum target and scroll clearance above footers.

## B. Navigation and history

**Recommend one list with two scroll destinations** ([Pebble §10](pebble-spec.md#10-screens)).
Launch at the top. Keep Settings at top left and Add entry at top right at every depth.
Use the existing picker, including Note and past entries. Growth stays the second tab with its own navigation.

- Today links, the widget Today URL, timer intents and Live Activity opens select the top, even from deep history.
  Keep requested sheets and quick actions. Timeline opens go to the first day line. Entry links reveal the matching row by ID.
  Return from Settings, Growth or editing to the same entry and offset. Reselect the main tab to return to the top.
- Keep the [day line](widgets-addendum.md), Tonight grouping, part-of-day bands, totals and newest-first entries.
  A mark reveals and highlights its row. A row opens its editor. Keep [swipe Delete and Undo](timeline-swipe-addendum.md).
  Show an open session once, in the summary. Keep its day mark and editing route. Never offer Delete while running.
- Use the current lazy Timeline list. Give the summary a stable identity. Keep grouping independent of per-second timer ticks.
  Preserve the visible row across sync, midnight and footer changes. On removal anchor its next neighbor.

## C. Nursing timer and Pump

[Owner direction](https://github.com/changelog-app/changelog/issues/798#issuecomment-8147142952):
[#807](https://github.com/changelog-app/changelog/issues/807) lands first. Only nursing runs a timer.
Pump in the grid, the widget and the + picker opens the same Pump sheet directly.
Keep the amount and time rings. Pump entries stay editable in history and never count as feeds.
Logging a pump leaves nursing and the estimate rules unchanged.

**Recommend one full-width Stop nursing in the bottom accessory** ([Pebble §11](pebble-spec.md#11-components)).
During nursing, replace Last feed with the nursing band and Switch. Keep the diaper below it and hide the estimate.
In Log, pin the compact nursing row instead of the idle summary.

At the top, Stop nursing replaces Nursing even if normally hidden. Before the slot loses full clearance,
move Stop nursing to the accessory. Show it immediately on direct entry into history.
Restore the grid control only when fully visible. Never expose two active copies.
Stop at tap time. Keep radial actions and Undo. A failed stop leaves Stop nursing reachable.
Growth keeps its nursing accessory.

## D. Empty, offline and feedback

**Recommend one feedback area above the accessory or tabs** ([Pebble §§11, 14–16](pebble-spec.md#14-copy)).

- Empty: “Nothing here yet. Your first entry starts the day.” Omit missing diaper, empty charts and duplicate empty text.
  Keep the estimate's first-feed or off state and all configured actions. With entries but no feed, show “No feeds yet.”
- Keep [Offline](sharing-addendum.md) beside Settings when shared sync is unavailable. It opens Caregivers.
  Keep local logging, unsent row indicators and newer-entry notices. Healthy sync stays silent.
- Confirm local saves once for four seconds. On failure keep the entry, time, reason, Retry and Discard.
  Reveal failures newest first without hiding Stop. Keep the reading anchor for return after resolution.
- While scrolled, show “Entry removed from Timeline” and “Undo removal” for eight seconds in the footer.
  Scrolling never dismisses it. Restore the original row and focus on success. Keep Saving, failed reason and retry in place.
  Apply Timeline's VoiceOver and Switch Control hold across the whole tab. Release on logging, leaving or another removal.

## E. Fit and access

**Recommend native scrolling at all accessibility sizes** ([Pebble §15](pebble-spec.md#15-accessibility), [#422 choice A](https://github.com/changelog-app/changelog/issues/422)).

- Check the smallest supported iPhone in portrait at default text, including a 375 × 667 pt layout.
  Fit the idle banner, diaper, estimate and four actions between the bars. Spend spare space before the first day.
  On short screens use the quiet row instead of a second tall banner, one joined strip and existing compact elapsed style.
  Never shrink type or targets. Let history start below the fold. Running bands may scroll.
- At accessibility sizes, put failures first, then full-width log actions in slot order **above** the bands.
  While nursing, pin Stop nursing and Switch above tabs from the start. Stack when needed. Disable folding and sticky summaries.
  Wrap all details, move times under titles and keep the AM/PM day lines. At AX5 while nursing,
  let long feedback details scroll with the list; keep Undo reachable above the tray. Inset by measured footer height.
- VoiceOver follows visual order: Settings, Offline if present, title, Add entry, summary, diaper, estimate, actions,
  day heading, line, part headings and entries. At accessibility sizes read actions before summary.
  Keep pinned controls a separate group before tabs. Focus the visible Stop after a non-radial start.
  Read elapsed time on focus only. Keep Edit as default and one Delete action per eligible row.
  Reveal focused items fully. Announce save results once. Preserve focus when controls move.
- Reduce Motion: direct scroll only. Swap pinned states without sliding, scaling, snapping or animated number changes.
  Keep the same boundaries and focus. Check Voice Control names, Switch Control traversal and Increase Contrast.

## F. Build evidence

**Recommend moving existing Today and Timeline cases, not adding launches.** Match the picked frames.
Capture top, halfway and far in light and dark, idle and nursing. Check Pump opens its sheet while nursing.
Check AX5 and Undo above Stop nursing on the smallest phone.
Compare open time and scrolling against main's Timeline on the same phone with months of synthetic entries.
Update two-tab references in product, design and usage docs with the build.
