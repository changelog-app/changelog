# Pebble addendum: flat surfaces

**Approved design: Bands, round 3, variant 1.** [Owner approval on #566, 2026-12-22](https://github.com/changelog-app/changelog/issues/566#issuecomment-7951274603). Each day line sits directly on the screen or widget background. Boards show [iPhone appearance](https://github.com/changelog-app/changelog/issues/566#issuecomment-7950707165). [#578](https://github.com/changelog-app/changelog/issues/578) retired the temporary Night palette row. The app uses dark colors from 10 PM to 6 AM.

[Main run 50948696522](https://github.com/changelog-app/changelog/actions/runs/50948696522) supplies the chrome. Synthetic examples, independent clocks. Each board pairs four panels. Read across, then down:

- App: Today idle, Today nursing, Timeline, Settings. Today reads "Tonight" at the captured hour.
  The boards predate the [one main screen](main-screen-addendum.md): Today and Timeline are one list now.
- Faces: Bottle sheet, large Home widget, medium and small Care times and Quick log, Lock Screen close-ups. Main has matching Bottle captures in both modes.

| | Light | iPhone Dark Mode |
|---|---|---|
| App | <img src="mockups/flat/bands-app-light.png" alt="Today, Timeline and Settings in light mode" width="320"> | <img src="mockups/flat/bands-app-dark.png" alt="Today, Timeline and Settings in Dark Mode" width="320"> |
| Faces | <img src="mockups/flat/bands-faces-light.png" alt="Bottle and widgets in light mode" width="320"> | <img src="mockups/flat/bands-faces-dark.png" alt="Bottle and widgets in Dark Mode" width="320"> |

Use the [Lock Screen frames](lock-screen-addendum.md#12-frames) for the approved widget pair.

## Decisions

Use bands for controls and headings. The axis and event marks distinguish the two lanes. These rules supersede conflicting visual rules in [Pebble](pebble-spec.md) and the linked addenda.

| Decision | Approved rule |
|---|---|
| A. Surfaces and elevation (§§4, 5, 7) | Remove shadows, grain, decorative borders and nested cards. Give the timer one edge-to-edge `surfaceRecessed` band. Leave records on the page. |
| B. Spacing and separators (§8) | Replace row rules with a leading time column and tonal section headers. Minimum row heights: Today 64 pt, Timeline 58 pt, Settings 56 pt. |
| C. Today and Timeline (§§10, 11) | Center elapsed time above records; the last diaper is a smaller band below it. Set Switch below the timer. Replace raised log buttons with one two-column strip, glyph above label. Drop the estimate box and repeated Details label. Keep the source and disclosure. |
| D. Settings and sheets ([Settings](settings-addendum.md) §§3–6; [Quick log](quick-log-addendum.md)) | Replace grouped trays and repeated option lists with full-width heading bands. Keep account, sharing and error status in words. Group milk, amount and time controls on separate flat strips. Check each selection. |
| E. Day line ([Widgets](widgets-addendum.md) §§4–7) | Remove the chart tray, lane tint and shaded hours entirely. No highlighted alternative. Draw on the page in Timeline and on the widget face in every Care times size. Keep temporary row and mark feedback after a tap. |
| F. Home and [Lock Screen](lock-screen-addendum.md) | Keep a separate totals strip (except in [Clay](widget-background-addendum.md), on the Home Screen in full color) and flat Quick log keys with gaps. In Care times, draw plain dots and the axis directly over the system backdrop, below the times. |

## Shared limits

- Spacing in points: 4 within a detail group, 12 glyph to label, 16 outer action inset, 24 reading inset and section break, 32 between unrelated groups where space allows. Preserve native sheet, tab and widget margins. No app-drawn outer or inner shadows, including banners, accessories, Growth and secondary Settings pages. Leave system glass and presentation effects alone.
- Use [Pebble §§2, 3, 6, 9](pebble-spec.md) light and dark palettes, type styles and glyphs. Mock symbols and day marks show placement. Keep the real chart scale, event grouping, now marker, estimate dashes and time labels. Keep necessary control boundaries and Increase Contrast cues. Remove decorative strokes only.
- Widgets follow system appearance. Keep system tint, redaction and the [ADR 0002](../decisions/0002-storage.md#widget-snapshot) snapshot unchanged. Lock Screen and StandBy show times only. No extra captions or controls there.
- Preserve §§12–16 behavior, including gesture targets, save feedback, estimate uncertainty and timer priority. Hide estimates during nursing. Keep current VoiceOver labels, values, order and announcements even when visual captions collapse. Keep Switch and Stop separate. Use 44 pt minimum targets. At accessibility sizes stack actions, wrap details and move times below labels. Never shrink text to fit a row.
- Before shipping, compare light and dark captures of each changed screen and widget family. Check the running timer, long labels, AX5, Increase Contrast, tinted widgets and VoiceOver on device.

## Rejected

- Round 1, both variants: the amber Night palette and its setting conflict with [#578](https://github.com/changelog-app/changelog/issues/578).
- Round 2, Open: the owner preferred Bands’ centered timer and grouped actions.
- Round 2, Bands: [timeline shading blended into the widget background](https://github.com/changelog-app/changelog/issues/566#issuecomment-7951015856).
