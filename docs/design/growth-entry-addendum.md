# Pebble addendum: logging Growth

Approved design: pending. [Round 1](mockups/growth-entry/r1/round.json) for
[#838](https://github.com/changelog-app/changelog/issues/838).
[Owner choice](https://github.com/changelog-app/changelog/issues/838#issuecomment-8173083426):
Bottle controls, tap to type, pounds and ounces everywhere.

Read across, then down. Each first board shows untouched, all set, typing and invalid input.
The shared board shows an earlier date, an edit, AX5 and Trends. Synthetic readings.

| Direction | Light | Dark |
|---|---|---|
| 1. Separate Bottle strips | [Light](mockups/growth-entry/r1/strips-light.png) | [Dark](mockups/growth-entry/r1/strips-dark.png) |
| 2. Continuous band, last reading under each number | [Light](mockups/growth-entry/r1/banded-light.png) | [Dark](mockups/growth-entry/r1/banded-dark.png) |
| 3. Labels inside each stepper | [Light](mockups/growth-entry/r1/inside-light.png) | [Dark](mockups/growth-entry/r1/inside-dark.png) |
| Shared states, shown with direction 1 | [Light](mockups/growth-entry/r1/details-light.png) | [Dark](mockups/growth-entry/r1/details-dark.png) |

## Decisions

Recommendations extend [Pebble](pebble-spec.md) and [Flat D](flat-addendum.md#decisions).

### A. Separate strips (§§3, 6–8, 11)

Recommend 1. The heading carries “Last reading” or Clear. Both weight fields keep the full space between − and +.
Use the chosen layout for creation and editing, including the shared states.

Open Growth from Log or Trends +. Show Metric / Imperial, Weight, Length, Head circumference, WHEN, then Log growth.
Follow [Bottle](pump-addendum.md#9-amount-control-bottle-and-pump): 13 pt headings, 84 pt flat recessed strips,
56 pt repeating controls, 44 pt bold tabular numbers, 20 pt secondary units. Check the selected unit system.
Use [Quick log §4.3](quick-log-addendum.md#43-sized-to-content-d13) for sheet height, scrolling and pinned action at the cap.

### B. Optional readings (§§14–16)

Recommend a separate unset state per measurement. Find the last reading of each kind independently.
Show it in `textSecondary` with “Last reading”. Without history show “Not set” and disable −.
Focus, dismissal, date changes and unit changes never select a reading.

- First − or + steps from the last reading. Without history + starts at one step. Disable steps to zero or below.
- [Steps](https://github.com/changelog-app/changelog/issues/838#issuecomment-8173083780): weight 1 oz or 50 g; both lengths 0.25 in or 0.5 cm. Preserve off-step fractions.
- Typing or stepping sets that row alone. Switch to `textPrimary` and show Clear. Clear removes the whole reading, including both weight parts. Restore the hint on creation.
- Enable Log growth only with at least one set reading and no errors. Save only set readings.
- Edit measurement starts with the record’s exact time and values. Missing fields say “Not set”. Clear removes that field on Save changes. Never fill gaps from other records. Keep existing correction and deletion behavior.

### C. Typing and units (§§6, 14–16)

Recommend two inline targets for imperial weight. Tap either number to edit it with its unit still visible.
From “Not set”, open pounds first. Use whole pounds and ounces from 0 to 15.9 with one decimal place.
Offer the other field and Done above the system keypad. Show focus with a caret and underline.
Treat a blank part as zero when its partner has input. Both blank means unset. Require a positive, finite total.
Accept the locale decimal separator. Keep malformed text visible, explain the correction below the row and disable saving and unit changes until corrected or cleared.

Start in Settings units. Change input only in this drawer. Show grams and centimeters for metric entry; keep metric summaries in kilograms and centimeters.
Reformat from the unrounded quantity on every switch. For example, 4200 g shows 9 lb 4.2 oz and returns to 4200 g.
Preserve untouched values exactly. Follow [ADR 0002](../decisions/0002-storage.md#growth-and-notes):
grams and centimeters, no rounding on save, no changes to storage, sync, export or import.

### D. Earlier date (§§11–12, 16)

Recommend [Bottle WHEN](quick-log-addendum.md#41-when-stepper-d8) below the three readings.
Start at Now, step five minutes, tap for precise time. Keep the rolling 24-hour limit for relative entry.
For Growth only, replace Quick log D1 with [Earlier date](https://github.com/changelog-app/changelog/issues/838#issuecomment-8175610704).
Open the native date and time picker through now. After selection show month and day over year and local time.
Change date reopens it. Step from the selected instant across day boundaries. Never advance past now or move a fixed time at save.

### E. Imperial display (§§6, 10, 14)

Recommend one format for the drawer, Timeline, Trends banner, selection, list, messages and speech.
Round total ounces to tenths once for display. Split every 160 tenths into a pound.
9 lb plus 15.96 oz reads “10 lb 0.0 oz”. Carry and borrow across pounds when stepping.

Keep [Trends F](trends-addendum.md#decisions). Plot unrounded readings. Fit the right axis to the range:
use 4 oz steps, then 8 oz, then whole-pound multiples as needed to avoid crowding.
Ticks alone omit decimal zeros and empty parts. Keep units on each tick. Thin dates before labels collide.
Keep the Trends tab in the build. The baseline tab still says Growth.

### F. Access (§§6, 8, 15)

Recommend one adjustable VoiceOver element per measurement, including the paired weight.
Announce “Weight, last reading, 9 pounds 3 point 2 ounces, not set” before interaction.
After one increment: “Weight, 9 pounds 4 point 2 ounces”. Use the same steps as touch.
Activation opens typing. Expose Pounds and Ounces separately while editing. Associate errors with the field.
Name Clear actions by measurement. Speak full units in Trends, including the adjustable plot and dated rows.

Keep 44 pt minimum targets. At AX5 stack the switch, pound and ounce lines, then the two controls below.
Wrap headings and move Clear to its own line when needed. Scroll focused fields and errors above the keyboard.
Keep the action reachable without shrinking type. Check both palettes, Increase Contrast and VoiceOver on device:
adjust only Weight, switch units twice, clear it, then verify Log growth disables again.
