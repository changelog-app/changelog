# Pebble addendum: Care times top row

**Approved design:** [Owner approval on #570](https://github.com/changelog-app/changelog/issues/570#issuecomment-7951132060), 2026-12-22. Round 2, variant 1.

These Care times top-row rules supersede conflicting guidance in
[Home Screen §§3, 5, 8, 11](widgets-addendum.md#3-layout-grid)
and [Lock Screen §§5, 9](lock-screen-addendum.md#5-rectangular-accessoryrectangular-care-times).
Follow [Pebble §§6, 9, 11, 15](pebble-spec.md#6-type) and
[ADR 0002](../decisions/0002-storage.md#widget-snapshot). No snapshot changes.

## A. Where does each time start?

Split the row into two equal columns inside system margins. Feed starts at the leading edge.
Diaper starts exactly halfway across, even when feed is short. Left-align both
groups in English. Reserve trailing clearance **inside** each half. No centre spacer.
Keep glyphs fixed, vertically centred beside their text. Align the two value baselines.
The row places both glyphs, so they stay level when one time is smaller. On Small, a status
such as `Not logged` centres both halves on the glyphs instead. On the Lock Screen it takes two lines, as `just now` does,
where one line would be smaller than 9 pt ([decision on #671](https://github.com/changelog-app/changelog/issues/671#issuecomment-8109770123)).
Keep details under their own value. Never borrow width from the other column.

| Family | Glyph or chip slot | Gap to value | Trailing clearance | Default digits |
|---|---:|---:|---:|---:|
| Small and StandBy | 18 | 3 | 3 | 17 |
| Medium | 32 | 10 | 8 | 24 |
| Large | 40 | 10 | 8 | 26 |
| Rectangular | 16 | 3 | 3 | 19 |

Points at Large text. In the rectangular slot, centre the existing 14 pt feed glyph
or 15 pt running disc. Keep vibrant rendering. Retire the glyph-free fallback
in Lock Screen §9. Hour ticks may still drop. Keep day lines, counters and foot lines. On the rectangular face, [Bands](flat-addendum.md) puts times below the day line.

## B. What fits?

Use `m` on all four families. Use SF Pro Rounded Bold, tabular digits,
half-size units on the digit baseline. Measure each half independently at the
requested Dynamic Type size, capped at xxLarge.

1. Show `45m` or `2h 05m` in full. Only Medium and Large append `ago` or
   `nursing` when the whole phrase fits at full size. Omit the suffix before
   shrinking digits. Keep the running chip even without `nursing`.
2. Too wide: draw the complete duration smaller, space included. Home: 78%. Rectangular:
   the largest size that fits
   ([#570 factory decision, Lock Screen](https://github.com/changelog-app/changelog/issues/570#issuecomment-8045995082)). Never shrink the glyph.
   Under ten hours the minutes always show, on every iPhone, with Bold Text and at xxLarge:
   all four families go on in half points until the time fits ([#570 factory decision, minutes](https://github.com/changelog-app/changelog/issues/570#issuecomment-8053331923)).
   Pick from measured widths and draw one layout
   ([#570 factory decision](https://github.com/changelog-app/changelog/issues/570#issuecomment-8037785605)):
   iOS draws 362 pictures per widget, so each layout it has to try delays every new entry.
3. From ten hours, if hours and minutes still overflow, floor to whole hours at full
   size, then scale as needed. `12h 59m` becomes `12h`, never `13h`.
   Keep minute-only values intact. Never wrap a number, clip or use ellipses.

Measured sizes for every iPhone: `widget.sizes` in [`pebble-tokens.json`](pebble-tokens.json).
Scope for [#631](https://github.com/changelog-app/changelog/pull/631):
the [#570 decision](https://github.com/changelog-app/changelog/issues/570#issuecomment-8053331923)
assigns the under-ten-hour fit fix and size table to this PR. Size-table edits run iOS unit tests
without selecting screenshot areas. The [#626 decision](https://github.com/changelog-app/changelog/issues/626#issuecomment-8041779175)
separately covers short Small times at xxLarge.
A 402 pt iPhone gives Small 128 pt inside its margins, so 40 pt per value, and rectangular
148 pt, so 52. There `2h 21m` fits at 13 pt on Small and 17.5 on the Lock Screen; `12h 59m`
becomes `12h`. The iPhone SE has the least room: 33 pt on Small.

Under one minute show `just now` (running: `0m`). For a missing event show
`Not logged`. Use caption text on narrow faces, headline on wider ones.
Allow a break between words on Small. Keep existing empty and unavailable faces.

## C. What moves on Small?

Move the feed hero into the first half. Remove the duplicate hero
line. Put the 18 pt Practice capsule on its own leading line below both times.
Keep the day line bottom-aligned. Practice and StandBy use the generic feed
glyph and times only. Practice has no marks or estimate. StandBy uses plain dots.
Keep Home and StandBy redaction. Lock Screen still shows times while locked.

## D. What does VoiceOver read?

Read full, localized durations from dates, independent of visible rounding.
Home reads feed then diaper. Rectangular stays one element. Hide decorative
glyphs from speech. Prefix Practice once. Keep kinds and amounts off times-only faces.

Check with VoiceOver at Large and xxLarge: visible `12h` must still read
"Last feed, 12 hours 59 minutes ago." For a running feed on Lock Screen,
expect "Feed in progress, 2 hours 21 minutes." Check both missing-event orders,
then swap long and short values. Neither glyph should move.

## Approved mockups

Synthetic top-row crops at native widths. Small and rectangular share the first
line of each group. Medium and Large follow. The last pair shows full Small
faces with both events outside the 12-hour window.
[Light and iPhone Dark Mode only](https://github.com/changelog-app/changelog/issues/570#issuecomment-7950721298).

<img src="mockups/care-times/short-light.png" alt="Short, paired and missing times in light mode" width="300"> <img src="mockups/care-times/long-light.png" alt="Long and mixed times, Practice and StandBy in light mode" width="300">

<img src="mockups/care-times/short-dark.png" alt="Short, paired and missing times in Dark Mode" width="300"> <img src="mockups/care-times/long-dark.png" alt="Long and mixed times, Practice and StandBy in Dark Mode" width="300">

## Rejected

- Round 1: the sheets lacked explicit iPhone appearance labels. Round 2 adds them without changing the widget layout.
