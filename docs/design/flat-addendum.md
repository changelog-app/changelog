# Pebble addendum: flat surfaces

**Approved design: pending.** Round 2 follows [owner feedback on #566](https://github.com/changelog-app/changelog/issues/566#issuecomment-7950707165). Both options follow iPhone appearance. [#578](https://github.com/changelog-app/changelog/issues/578) removes the Night palette and its setting. Customize now leads straight to Units.

[Main run 50948696522](https://github.com/changelog-app/changelog/actions/runs/50948696522) supplies the chrome. Synthetic examples, independent clocks. Each board pairs four panels. Read across, then down:

- App: Today idle, Today nursing, Timeline, Settings. Today reads "Tonight" at the captured hour.
- Faces: Bottle sheet, large Home widget, medium and small Care times and Quick log, Lock Screen close-ups. Main has matching Bottle captures in both modes.

| | Light | iPhone Dark Mode |
|---|---|---|
| 1. Open | [App](mockups/flat/r2/open-app-light.png) · [Faces](mockups/flat/r2/open-faces-light.png) | [App](mockups/flat/r2/open-app-dark.png) · [Faces](mockups/flat/r2/open-faces-dark.png) |
| 2. Bands | [App](mockups/flat/r2/bands-app-light.png) · [Faces](mockups/flat/r2/bands-faces-light.png) | [App](mockups/flat/r2/bands-app-dark.png) · [Faces](mockups/flat/r2/bands-faces-dark.png) |

## Decisions

Recommend **1, Open**. A single leading edge lets you scan from the last feed to the next estimate. Separate buttons keep the four press-and-hold targets visible. Bands gives the live timer more prominence but costs a row of history on short screens.

Section numbers refer to [Pebble](pebble-spec.md). On approval, the chosen column supersedes only conflicting visual rules.

| Decision | 1. Open | 2. Bands | Recommendation |
|---|---|---|---|
| A. Surfaces and elevation (§§4, 5, 7) | Remove shadows, grain, recessed trays and card borders. Put records directly on `background`. Use `surfaceRaised` as a flat button fill. | Remove shadows, grain, borders and nested cards. Give the focal area one edge-to-edge `surfaceRecessed` band. Leave records on the page. | Open. The timer gets the most space without framing every record. |
| B. Spacing and separators (§8) | Replace row rules with 64 pt minimum Today rows, 58 on Timeline, 60 in Settings. One 1 pt `separator` below the hero. | Replace row rules with a leading time column and tonal section headers. Use the same row heights except 56 in Settings. | Open. Trailing times leave a common start for event names. |
| C. Today and Timeline (§§10, 11) | Replace the stacked feed caption with a leading time and one detail group. Remove the estimate box and repeated Details label. Keep the source and disclosure. Keep four flat action pills. | Center the elapsed time above the records. Replace four raised buttons with one two-column strip, glyph above label. Set Switch below the timer. | Open. Switch fits beside the timer without pushing history down. |
| D. Settings and sheets ([Settings](settings-addendum.md) §§3–6; [Quick log](quick-log-addendum.md)) | Drop grouped trays and repeated option lists under customization links. Use space before headings. Remove stepper wells. Mark the chosen milk, unit and amount with fill and a check. | Replace trays and option lists with full-width heading bands. Group milk, amount and time controls on separate flat strips. Check each selection. | Open. Reserve the strongest fill for Log bottle. Keep account, sharing and error status in words. |
| E. Home ([Widgets](widgets-addendum.md) §§5, 6) | Drop the chart tray, counter chips and Quick log tile shadows. Keep the axis on the face. Use one hairline between action rows. | Replace the recessed chart and raised keys with flat tints. Set totals on a full-width strip. Separate keys by gaps, without rules. | Open. The day line already distinguishes the two lanes. |
| F. Lock Screen ([Lock Screen](lock-screen-addendum.md)) | Drop the extra lane fill. Put times first, plain dots below. | Lead with the day line on a faint strip. Put times below. | Open. Times stay at the same edge as Home. Keep the system circular and inline faces in both. |

## Shared limits

- Spacing in points: 4 within a detail group, 12 glyph to label, 16 outer action inset, 24 reading inset and section break, 32 between unrelated groups where space allows. Preserve native sheet, tab and widget margins. No app-drawn outer or inner shadows, including banners, accessories, Growth and secondary Settings pages. Leave system glass and presentation effects alone.
- Use [Pebble §§2, 3, 6, 9](pebble-spec.md) light and dark palettes, type styles and glyphs. Mock symbols and day marks show placement. Keep the real chart scale, event grouping, now marker, estimate dashes and time labels. Keep necessary control boundaries and Increase Contrast cues. Remove decorative strokes only.
- Widgets follow system appearance. Keep system tint, redaction and the [ADR 0002](../decisions/0002-storage.md#widget-snapshot) snapshot unchanged. Lock Screen and StandBy show times only. No extra captions or controls there.
- Preserve §§12–16 behavior, including gesture targets, save feedback, estimate uncertainty and timer priority. Hide estimates during nursing. Keep current VoiceOver labels, values, order and announcements even when visual captions collapse. Keep Switch and Stop separate. Use 44 pt minimum targets. At accessibility sizes stack actions, wrap details and move times below labels. Never shrink text to fit a row.
- Before shipping, compare light and dark captures of each changed screen and widget family. Check both timers, long labels, AX5, Increase Contrast, tinted widgets and VoiceOver on device.
