# Pebble addendum: logging Growth

Approved design: [factory judge, round 1, variant 1](https://github.com/changelog-app/changelog/pull/846#issuecomment-8176291011) for
[#838](https://github.com/changelog-app/changelog/issues/838).
[Owner choice](https://github.com/changelog-app/changelog/issues/838#issuecomment-8173083426):
Bottle controls, tap to type, pounds and ounces everywhere.

Read across, then down within each board. Synthetic readings.

| Light | Dark |
|---|---|
| <img src="mockups/growth-entry/strips-light.png" width="320" alt="Untouched, all set, typing ounces and invalid input in light mode"> | <img src="mockups/growth-entry/strips-dark.png" width="320" alt="Untouched, all set, typing ounces and invalid input in dark mode"> |
| <img src="mockups/growth-entry/details-light.png" width="320" alt="Earlier date, edit, AX5 and Trends in light mode"> | <img src="mockups/growth-entry/details-dark.png" width="320" alt="Earlier date, edit, AX5 and Trends in dark mode"> |

## Decisions

These rules extend [Pebble](pebble-spec.md) and [Flat D](flat-addendum.md#decisions).

### A. Separate strips (§§3, 6–8, 11)

Use a separate Bottle strip for each measurement, both when logging and editing.
Put “Last reading” in the heading. Leave the space between − and + for the numbers and units.

Open Growth from Log or Trends +. Show Metric / Imperial, Weight, Length, Head circumference, WHEN, then Log growth.
Follow [Bottle](pump-addendum.md#9-amount-control-bottle-and-pump): 13 pt headings, 84 pt flat recessed strips,
56 pt repeating controls, 44 pt bold tabular numbers, 20 pt secondary units. Check the selected unit system.
Use [Quick log §4.3](quick-log-addendum.md#43-sized-to-content-d13) for sheet height, scrolling and pinned action at the cap.

### B. Optional readings (§§14–16)

Start each measurement unset. Find the last reading of each kind independently.
Show it in `textSecondary` with “Last reading”. Without history show “Not set” and disable −.
Focus, dismissal, date changes and unit changes never select a reading.

- First − or + steps from the last reading. Without history + starts at one step. Disable steps to zero or below.
- [Steps](https://github.com/changelog-app/changelog/issues/838#issuecomment-8173083780): weight 1 oz or 50 g; both lengths 0.25 in or 0.5 cm. Preserve off-step fractions.
- Typing or stepping sets that row alone. Switch to `textPrimary`. Emptying the number, for weight both parts, removes the reading. Restore the hint on creation.
- Enable Log growth only with at least one set reading and no errors. Save only set readings.
- Edit measurement starts with the record’s exact time and values. Missing fields say “Not set”. An emptied number removes that field. Closing saves ([edit drawer](quick-log-addendum.md#61-edit-an-entry-882)); no reading left → nothing saved. Never fill gaps from other records.

### C. Typing and units (§§6, 14–16)

Give pounds and ounces separate inline targets. Tap either number to edit it with its unit still visible.
From “Not set”, open pounds first. Use whole pounds and ounces from 0 to 15.9 with one decimal place.
Offer the other weight part above the system keypad. No Done: [Bottle](pump-addendum.md#9-amount-control-bottle-and-pump) says what ends typing. Show focus with a caret and underline.
Treat a blank part as zero when its partner has input. Both blank means unset. Require a positive, finite total.
Accept the locale decimal separator. Keep malformed text visible, explain the correction below the row and disable saving and unit changes until corrected or emptied.

Start in Settings units. Change input only in this drawer. Show grams and centimeters for metric entry; keep metric summaries in kilograms and centimeters.
Reformat from the unrounded quantity on every switch. For example, 4200 g shows 9 lb 4.2 oz and returns to 4200 g.
Preserve untouched values exactly. Follow [ADR 0002](../decisions/0002-storage.md#growth-and-notes):
grams and centimeters, no rounding on save, no changes to storage, sync, export or import.

### D. Earlier date (§§11–12, 16)

Place [Bottle WHEN](quick-log-addendum.md#41-when-stepper-d8) below the three readings.
Start at Now, step five minutes, tap for precise time. Keep the rolling 24-hour limit for relative entry.
For Growth only, replace Quick log D1 with [Earlier date](https://github.com/changelog-app/changelog/issues/838#issuecomment-8175610704).
Open the native graphical date and time picker through now in place, under WHEN. Each choice counts at once: no Done, no sheet of its own. Second tap on the heading or a tap on empty space closes it; wheel and calendar never show together. After selection show local time big, day small below it: “9:06 PM” over “Yesterday” (#984).
Day: “Today”, “Yesterday”, else short weekday, month, day (“Thu, Dec 31”). By calendar day, in region order. Never a year; the calendar shows it.
Time stays on one line up to xxxLarge. AX sizes wrap. VoiceOver: [Quick log §6.1](quick-log-addendum.md#61-edit-an-entry-882).
Details mockups above show the old order (date over year and time). This text wins.
Change date reopens it. Step from the selected instant across day boundaries. Never advance past now or move a fixed time at save.

### E. Imperial display (§§6, 10, 14)

Use one format for the drawer, Timeline, Trends banner, selection, list, messages and speech.
Round total ounces to tenths once for display. Split every 160 tenths into a pound.
9 lb plus 15.96 oz reads “10 lb 0.0 oz”. Carry and borrow across pounds when stepping.

Keep [Trends F](trends-addendum.md#decisions). Plot unrounded readings. Fit the right axis to the range:
use 4 oz steps, then 8 oz, then whole-pound multiples as needed to avoid crowding.
Ticks alone omit decimal zeros and empty parts. Keep units on each tick. Thin dates before labels collide.
Keep the Trends tab in the build. The baseline tab still says Growth.

### F. Access (§§6, 8, 15)

Expose one adjustable VoiceOver element per measurement, including the paired weight.
Announce “Weight, last reading, 9 pounds 3 point 2 ounces, not set” before interaction.
After one increment: “Weight, 9 pounds 4 point 2 ounces”. Use the same steps as touch.
Activation opens typing. Expose Pounds and Ounces separately while editing. Associate errors with the field.
Speak full units in Trends, including the adjustable plot and dated rows.

Keep 44 pt minimum targets. At AX5 stack the switch, pound and ounce lines, then the two controls below.
Wrap headings. Scroll focused fields and errors above the keyboard.
Keep the action reachable without shrinking type; only the error stops at accessibility2. Check both palettes, Increase Contrast and VoiceOver on device:
adjust only Weight, switch units twice, empty it, then verify Log growth disables again.

## Rejected

- Round 1, variant 2: One continuous band loses the separate control strips required by Flat D.
- Round 1, variant 3: Labels inside the stepper compete with the two weight fields.
