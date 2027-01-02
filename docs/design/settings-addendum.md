# Pebble addendum: Settings

Extends [`pebble-spec.md`](pebble-spec.md). Section numbers (§) refer to that file.
- **Replaces:** the Settings layout in §10 "Settings" and the row visuals in [`account-addendum.md`](account-addendum.md) §2–3. Account and Caregivers now use grouped trays too (#500). IDs and confirmations stay unchanged.
- **Adds:** the Sync with caregivers switch, a Customize section (Log buttons, Time shortcuts) and an automatic feed interval.
- **Unchanged:** preference keys and values not listed here, backup contents, Copy diagnostics fields.

**Status: confirmed by the owner 2026-12-19.** Variant B "Grouped trays". Decisions are in section 1.

**Rollout:** Grouped trays shipped in #459. Customize uses radial quick log.
[Sharing](sharing-addendum.md) supersedes earlier mockup copy for Account and sharing.
[Owner picks S1–S4](https://github.com/changelog-app/changelog/issues/79#issuecomment-7905398900)
put the practice switch in the redesign, before real-entry sharing.

**Mockups:** in `mockups/settings/`. iPhone 17 Pro, 402 × 874 pt at 3x. "Whole page" frames are scroll captures, taller than the screen. Synthetic data only: 9:41 AM (light, dark), 3:12 AM (night); not signed in; sync off; estimate on, automatic; mL and kg, cm; version 1.0 (1423).

<img src="mockups/settings/settings-light-screen.png" width="170"> <img src="mockups/settings/settings-night-screen.png" width="170"> <img src="mockups/settings/log-buttons-light.png" width="170"> <img src="mockups/settings/time-shortcuts-light.png" width="170">

## 1. Decisions (owner)

| Topic | Decision | Source |
|---|---|---|
| Layout | **B "Grouped trays":** one raised tray per section, rows separated by inset lines, small-caps headers, footnotes under trays. Not chosen: A (each row its own raised row) and C (category pages). Comparison: `mockups/settings/settings-compare.png` | owner, chat 2026-12-19 |
| Design language | Every row uses one anatomy: chip, title, optional subtitle, one trailing control. No title with an indented picker below it. No inset buttons | owner, chat 2026-12-19 |
| Controls | Switches for on/off. Right-aligned values for choices. A compact two-option toggle only where both options are short | owner, chat 2026-12-19 |
| Order | Account and Caregivers stay first | owner, chat 2026-12-19 |
| Sync | Switch "Sync with caregivers". On: entries sync through Supabase. Off: this iPhone only. Fully local mode stays supported and needs no account | owner, chat 2026-12-19 |
| Sync off while sharing | **A, works like Leave:** a confirmation, then both phones keep everything logged so far and nothing new syncs. Reuse the Leave flow from #408 | owner, chat 2026-12-19 |
| Storage wording | Stated once, by the Sync row. Logging and Today stop repeating it ([#446](https://github.com/changelog-app/changelog/issues/446)) | owner, chat 2026-12-19 |
| Feed interval | Automatic, 2 h, 2 h 30 min, 3 h, 3 h 30 min, 4 h. Under Automatic: "Estimates the next feed from the last 72 hours of feed logs." | owner, [#453](https://github.com/changelog-app/changelog/issues/453) |
| Estimate default | New installs: on, Automatic. A fixed interval someone already picked stays. Turning the switch on from Off selects Automatic | owner, #453 |
| Log buttons | People choose which buttons show and their order. Hiding a button removes it from Today's log buttons and the Quick log widget only | owner, chat 2026-12-19 |
| Time shortcuts | Three "ago" values, default 5, 15 and 30 min, for the radial time ring only. Log sheets use a WHEN stepper ([quick-log addendum](quick-log-addendum.md) D8, D14). Time ring switch for long-press time picking, default on | owner, chat 2026-12-19 |

## 2. Notes for other documents

- **Pump addendum §2:** reordering log buttons amends "each slot belongs to its session; nothing moves between slots". Slots follow the user's order (section 7).
- **"Saved on this iPhone":** copy changes for log confirmations, Today and Siri are tracked in #446, not here.

## 3. Layout

Settings is the third tab ([bottom bar](bottom-bar-addendum.md)): no title row, no Done, one `ScrollView` (`settingsScroll`) with `PebbleBackground`. Another tab and back keeps the open page and the scroll. Top to bottom:

| Section header | Rows | Footnote |
|---|---|---|
| ACCOUNT AND SHARING | Account, Caregivers, Sync with caregivers | none |
| GROWTH PERCENTILES | Birth date, Sex ([addendum](growth-percentiles-addendum.md#c-what-goes-in-settings--8-10-14)) | Optional, used for the first two years, age starts at birth; in a shared log also who sees them |
| NEXT FEED ESTIMATE (`settingsEstimate`) | Show next feed estimate; Feed interval (only while on) | Only while Feed interval is Automatic |
| PUMP REMINDER (`settingsPumpReminder`), not built yet | Remind me to pump; Pump interval (only while on); Allow notifications (only while iOS refuses) ([pump reminder §D](pump-reminder-addendum.md#d-what-goes-in-settings): rows, IDs, copy) | While on |
| CUSTOMIZE | Log buttons, Time shortcuts, Bottle amount shortcuts, [Live Activity](live-activity-addendum.md#a-settings) | none |
| UNITS | Bottle volume, Growth units | none |
| DATA | Export backup; Restore backup and Import from Huckleberry (only while sync is off); Erase this iPhone | Erase busy and result text, when present |
| ABOUT | Version, Account, Sync (problems only), Last backup (when known), Copy diagnostics, [Show introduction again](first-run-addendum.md#f-replay-and-access), Share reports (only in a build that can send them), Privacy policy | "Diagnostics copied." after copying; source and terms of the growth standards |

Spacing, on a 4 pt grid:

| Item | Value |
|---|---|
| Side margin | 16 (`screenMargin`) |
| Header | `sectionHeader` (12/15 Semibold, uppercase, tracking 0.6), `textSecondary`, leading inset 12, 8 above its tray |
| Tray | `.pebbleRaised(radius: 26)` |
| Row | Min height 64. Padding 8 top and bottom, 12 leading, 14 trailing |
| Separator | 1 pt `separator`, from x = 58 inside the tray to the trailing edge. None above the first row |
| Footnote | `estimateFootnote` (13/17 Regular), `textSecondary`, 8 below the tray, leading inset 12 |
| Between sections | 28 from a tray or footnote to the next header |
| First header | At the safe area |

Export and Restore show one navigation exit:

| State | Exit |
|---|---|
| Start, archive list, restore result | Back |
| Export or restore preview | Cancel |
| Backup shared | Done |
| Work in progress | None. Back is blocked. Tabs stay usable, the work goes on; links wait for its end. |

## 4. Row anatomy

One component, `SettingsRow`, for every row on the page and its subpages:

```
[chip 34] 12 [title / subtitle ............] 12 [trailing]
```

- **Chip:** 34 pt circle, `chipFill`, SF Symbol at 18 in `chipGlyph`. Destructive rows color the glyph `destructiveText`. Reuse `AccountChipLabel`.
- **Title:** `.headline` (`rowTitle`), `textPrimary`. Destructive: `destructiveText`.
- **Subtitle (optional):** `rowSubtitle`, `textSecondary`. Subtitles show state, not instructions: "Not signed in", "This iPhone only", "10 PM to 6 AM".
- **Trailing:** exactly one of the kinds below. The whole row is the tap target.

| Kind | Used by | Spec |
|---|---|---|
| Disclosure | Account, Caregivers, Log buttons, Time shortcuts, Export, Restore, Import, Show introduction again | `chevron.right`, 15 pt Semibold, `textSecondary`. Row is a `NavigationLink` with `PebbleButtonStyle` press feedback; Show introduction again opens a full-screen cover |
| Link | Privacy policy | `arrow.up.right`, 15 pt Semibold, `textSecondary`. Row is a `Link` with the same press feedback; opens the browser |
| Switch | Sync, Show next feed estimate, Time ring, each log button, Live Activity, Share reports (subtitle: what is shared) | `PebbleSwitchStyle` (section 5) |
| Value menu | Feed interval | `Picker(.menu)` whose label is the whole row. Trailing value in `.body`, `textSecondary`, then `chevron.up.chevron.down` 15 pt Semibold, gap 5 |
| Two-option toggle | Bottle volume, Growth units | Section 5 |
| Pill menu | Time shortcut values | Section 5 |
| Info value | About: Version, Account, Sync, Last backup | `.body`, `textSecondary`, no chevron. Not a button |
| None | Erase this iPhone, Copy diagnostics | Action rows. Erase opens the existing confirmation dialog |
| Switch + handle | Log buttons page | Switch, 16 gap, `line.3.horizontal` 22 in `textSecondary` (hit area 44 × 44) |

Chips (SF Symbols): Account `person.crop.circle`, Caregivers `person.2`, Sync `arrow.triangle.2.circlepath`, Show next feed estimate `clock`, Feed interval `timer`, Log buttons `rectangle.grid.2x2`, Time shortcuts `clock.arrow.circlepath`, Bottle volume custom `glyph-bottle`, Growth units `ruler`, Export `square.and.arrow.up`, Restore `folder`, Import `square.and.arrow.down`, Erase `trash`, Version `info.circle`, About Account `person.crop.circle`, About Sync `arrow.triangle.2.circlepath`, Last backup `clock`, Copy diagnostics `doc.on.doc`, Show introduction again `hand.wave`, Privacy policy `hand.raised`. Log button rows use the four custom glyphs (§9).

## 5. Controls

### `PebbleSwitchStyle`

A custom `ToggleStyle`, because the system switch's off track is below 3:1 on Pebble surfaces. Keep `Toggle` so VoiceOver reads "switch button, on/off".

| Part | Value |
|---|---|
| Track | 63 × 28, capsule |
| Knob | 37 × 24 capsule, 2 inset. Leading when off, trailing when on |
| Off track | Fill and 1.5 pt inside stroke per table below |
| Off knob, light | White, 1 pt stroke in the off-track stroke color, shadow `#5A3C28` 20%, y 1, radius 1.5 |

| Color | Light | Dark |
|---|---|---|
| On track | `logButtonGlyph` `#8E5212` | `chipGlyph` `#F2B565` |
| On knob | `#FFFFFF` (`stopLabel`) | `stopLabel` `#2A1A06` |
| Off track fill | `surfaceRecessed` `#EEDFC6` | `surfaceRecessed` `#120E09` |
| Off track stroke | `dayLineEstimate` `#887358` | `dayLineEstimate` `#897860` |
| Off knob | `#FFFFFF` | `textSecondary` `#C2B29C` |

- **Motion:** knob slides with `.spring(response: 0.3, dampingFraction: 0.85)`. Reduce Motion: no animation.
- **Haptic:** `.sensoryFeedback(.selection, trigger: isOn)` in light and dark.
- **Increase Contrast:** off stroke 2 pt.

### Two-option toggle

The `unitToggle` geometry from the pump addendum §9: recessed capsule, visual height 36, padding 3, min option width 54, each option `.frame(minHeight: 44)` with `.contentShape(Rectangle())`.

- **Selected option:** the sheet-choice selected style: fill `chipFill`, label `chipGlyph`, 1.5 pt `chipGlyph` stroke. A raised thumb alone is about 1.2:1 against the track, so the stroke carries the state.
- **Unselected option:** `pillLabel`, `textSecondary`, no fill.
- **Labels:** "mL" / "fl oz"; "kg, cm" / "lb, in".
- The bottle sheet's AMOUNT toggle uses a raised thumb today. Aligning it is out of scope here.

### Pill menu (Time shortcuts)

A raised capsule, height 44 (`pillHeight`), padding 16 leading, 12 trailing, `pillLabel` in `textPrimary`, then `chevron.up.chevron.down` 13 in `textSecondary`, gap 6. The quick-log round dropped "ago" pills from the sheets (stepper instead), so this spec stands alone.

## 6. Rows

| Row | ID | Trailing | Subtitle or value | Behavior |
|---|---|---|---|---|
| Account | `settingsAccount` | Disclosure | Account status text | Unchanged |
| Caregivers | `settingsCaregivers` | Disclosure | “Shared with Sage” or “Just you” when healthy | Mirror [Caregivers status](sharing-addendum.md#what-this-iphone-shares), including pending and ended states |
| Sync with caregivers | `settingsSyncSwitch` | Switch | “This iPhone only” when off, “Turning off ends sharing” when on | See below |
| Birth date | `birthDetails-birthDate` | Drawer | Date or “Not set” | Saves when the drawer closes. Removal asks once |
| Sex | `birthDetails-sex` | Drawer | Female, Male or “Not set” | Same |
| Show next feed estimate | `estimateEnabled` | Switch | none | Today's "Turn it on in Settings" still scrolls to `settingsEstimate` and focuses this switch |
| Feed interval | `feedInterval` | Value menu | Automatic, 2 h, 2 h 30 min, 3 h, 3 h 30 min, 4 h | Default Automatic (#453). Shown only while the estimate is on. Footnote only while Automatic |
| Log buttons | `settingsLogButtons` (new) | Disclosure | Shown buttons in order: "Bottle, Diaper, Nursing, Pump" | Section 7 |
| Time shortcuts | `settingsTimeShortcuts` (new) | Disclosure | "5, 15, 30 min ago. Ring on." / "Ring off." | Section 8 |
| Bottle amount shortcuts | `settingsBottleShortcuts` | Disclosure | “Based on last bottle” or three amounts in the active unit | [Bottle amount shortcuts](bottle-step-addendum.md) |
| Live Activity | `liveActivityEnabled` | Switch | On by default. No subtitle | Off ends activities on this device, not the timers |
| Bottle volume | `bottleVolumeUnit` | Two-option toggle | mL, fl oz | Updates widgets and Siri without another save |
| Growth units | `growthUnits` | Two-option toggle | kg, cm; lb, in | Unchanged key |
| Export backup | `settingsExport` | Disclosure | none | Unchanged |
| Restore backup | `settingsRestore` | Disclosure | none | Only while sync is off |
| Import from Huckleberry | `huckleberryImport` | Disclosure | none | Only while sync is off. Opens Files |
| Erase this iPhone | `erase-phone` | None, destructive | none | Moves from Account and sharing to Data. Same dialog and busy line. Success opens the [first run](first-run-addendum.md#b-when-does-it-run); a failure (`erase-phone-result`) shows as the Data footnote |
| Version | `versionFooter` | Info value | "1.0 (1423)" | Was a plain text line |
| Account | `diagnosticsAccount` | Info value | Account status text | Label "Account", value status (QA check unchanged) |
| Sync | `diagnosticsSync` | Info value | Shared journal problem | Hide when healthy or not sharing. Copy diagnostics keeps the full sync state. |
| Last backup | `lastBackupShared` (new) | Info value | "16 Dec, 9:12 PM" | Only when `lastBackupSharedAt` exists |
| Copy diagnostics | `copyDiagnostics` | None | After copy: trailing "Copied" in `textSecondary` | Disabled until the account service loads. Report fields unchanged; add nothing |
| Show introduction again | `showIntroduction` | Disclosure | none | Full screen, four pages. Done or Skip returns to this row. Writes nothing |
| Privacy policy | `privacyPolicy` | Link | none | Opens [`docs/PRIVACY.md`](../PRIVACY.md) on GitHub. No policy text in the app. Works without an account |

### Erase this iPhone

Keep the confirmation dialog and “Erasing this iPhone” busy line. Success opens the
[first run](first-run-addendum.md#b-when-does-it-run). Unconfirmed removal shows there before page 1, until OK.
Failures stay in the Data footnote (`erase-phone-result`). Wrap at AX5.
Announce a failure once with VoiceOver. Read the cached role before draining sync.

| Result | Copy |
| --- | --- |
| Removed or never registered | No message. Page 1 opens. |
| Removal unconfirmed, partner | Erased from this iPhone. Couldn't confirm this iPhone was removed from the shared log. The log's owner can remove you in Settings > Caregivers. That stops sync on all your iPhones. |
| Removal unconfirmed, owner | Erased from this iPhone. Couldn't confirm this iPhone was removed from the shared log. Your partner can leave the log, or you can end sharing from another iPhone signed in as you. Ending sharing stops sync for everyone. |
| Local failure or interrupted erase on relaunch | Couldn't finish erasing this iPhone. Try again. |
| Unfinished account deletion | Open Settings > Account to resolve the account deletion request before erasing this iPhone. |

For unknown role, append to the partner warning: “If you own the log, end sharing
from another iPhone signed in as you. That stops sync for everyone.”
For practice, replace “shared log” with “practice log”. Retry asks for confirmation again.

### Sync with caregivers

- **Pending work or problem:** show status, last successful sync, unsent count and Retry by the Caregivers row.
  Keep Retry a separate button from the Caregivers link. Let details wrap at AX5.
  Follow [Sharing](sharing-addendum.md#what-this-iphone-shares) for “Never”, failed checks and roster rules.
- **Healthy:** show the relationship only. Hide sync details from Settings and VoiceOver.
- **Off** (default, [ADR 0017](../decisions/0017-two-caregiver-sync-supabase.md)): entries stay on this iPhone. No account needed.
- **On:** entries sync through Supabase. If not signed in, push the Account page instead of turning on. The switch turns on only after sign-in and sync setup succeed.
- **Off while sharing:** confirm first. Partner leaves on all their devices (#408). Owner ends sharing for everyone without deleting the log (S4 B). Each device keeps its entries. Wait for confirmation before showing Off. If the role or result is uncertain, check membership. Offer Retry below the tray if the check fails.
- **State:** derive the switch from `CaregiverFlow.liveMembership`. No separate preference. Sign-out doesn’t end membership.

### Feed interval storage

Follow the "Preferences and migration" criteria in [#453](https://github.com/changelog-app/changelog/issues/453):
- Store the mode (automatic or fixed) apart from the positive fixed interval. Don't reuse `0` or any sentinel that old callers read as Off.
- `nextFeedIntervalMinutes` absent: on, Automatic, fallback 3 h.
- A stored positive value: fixed, unchanged. A stored `0`: Off, unchanged.
- Switching modes keeps the last positive fixed interval.
- Turning the switch on from Off selects Automatic. This replaces the §10 rule "Turning it on from Off writes `180`".

The automatic calculation is specified in #453, not here.

## 7. Log buttons page

Pushed from Customize. Inline title "Log buttons", system back button. Mockups: `mockups/settings/log-buttons-light.png`, `-night`, `-ax5`.

1. **PREVIEW:** a recessed tray (radius 26, padding 14) with Today's buttons in miniature: capsules 44 tall, glyph 20, `pillLabel`, 10 gap, two columns, laid out as Today (quick-log addendum §5.1). Decorative: hidden from VoiceOver.
2. **SHOWN ON TODAY:** one tray, one row per button in the user's order: Bottle, Diaper, Nursing, Pump, Growth by default. Growth starts off (#839). Each row: glyph chip, title, switch, reorder handle. A hidden row shows subtitle "Hidden" and its chip at 45% opacity; the title keeps full contrast.
3. **Footnote:** "Growth never appears on the Quick log widget. Other buttons you hide leave it too. You can still log everything with +."

Rules:
- At least one button stays shown. Disable the last shown button's switch.
- Erase this iPhone resets Log buttons, Time shortcuts, Bottle amount shortcuts, Live Activity, the feed estimate
  and both units to their start.
- Running nursing always shows its Stop in its slot, even if its button is hidden (pump addendum §2).
- Reorder: drag the handle. Implementer's call between `List` with `.onMove` and a custom drag; keep the Pebble rows.
- Today's grid: slots are pairs in the user's order. A hidden button's row partner spans its row; a fifth button spans the last row; hidden Growth takes no slot; two or fewer shown sit in one row ([quick-log addendum](quick-log-addendum.md) §5.1, owner D9).
- **Amends pump addendum §2** ("each slot belongs to its session; nothing moves between slots"): slots follow the user's order. A Stop still replaces its own session's button in place, and nothing moves while a session runs.

## 8. Time shortcuts page

Pushed from Customize. Inline title "Time shortcuts", system back button. Mockups: `mockups/settings/time-shortcuts-light.png`, `-night`.

1. **SHORTCUTS:** one tray, three rows. Chip shows the number (1, 2, 3) in `chipGlyph`, 17 Bold. Title "Shortcut 1" to "Shortcut 3". Trailing pill menu: "5 min ago", "15 min ago", "30 min ago".
2. **Footnote:** "Used by the time ring. Sorted shortest first."
3. **LONG-PRESS:** one row: chip `circle.dashed`, title "Time ring", subtitle "Hold a log button to pick a time", switch (`timeRingEnabled`), default on.

These values feed the radial time ring only ([quick-log addendum](quick-log-addendum.md) §3.2, D14). Log sheets use the WHEN stepper with a fixed 5 min step (§4.1 there). While Time ring is off, the SHORTCUTS rows are disabled (opacity 0.42) and keep their values.
Pick a preset or choose “Custom…” to type a distinct whole number from 1 through 120 in the row (`timeShortcutMinutes`), no sheet.
Stored on leaving the field or page. Not valid: reason below the row, old value stays stored. Left empty: old value returns.

Menu values: 1, 2, 5, 10, 15, 20, 30, 45 min, 1 h, 1 h 30 min, 2 h. No duplicates: a value already used by another shortcut is disabled in the menu. After a change, re-sort shortest first.

## 9. Accessibility

### Contrast (WCAG 2.x)

| Pair | Target | Light | Dark |
|---|---|---|---|
| Row title (`textPrimary`) on row | 4.5:1 | 14.4 | 13.5 |
| Subtitle, value, footnote (`textSecondary`) on row | 4.5:1 | 7.2 | 7.8 |
| Section header, footnote (`textSecondary`) on sheet | 4.5:1 | 6.4 | 8.2 |
| Chevron, up-down chevron (`textSecondary`) on row | 3:1 | 7.2 | 7.8 |
| Chip glyph on chip | 3:1 | 6.6 | 7.5 |
| Erase row (`destructiveText`) on row | 4.5:1 | 5.8 | 8.9 |
| Switch on: track on row | 3:1 | 5.9 | 8.9 |
| Switch on: knob on track | 3:1 | 6.2 | 9.3 |
| Switch off: track stroke on row | 3:1 | 4.3 | 3.8 |
| Switch off: knob edge on track | 3:1 | 3.4 | 9.3 |
| Segment selected: label on `chipFill` | 4.5:1 | 6.6 | 7.5 |
| Segment selected: stroke on track (`surfaceRecessed`) | 3:1 | 6.8 | 10.6 |
| Segment unselected: label on track | 4.5:1 | 5.8 | 9.3 |
| Pill label on pill (`surfaceRaised`) | 4.5:1 | 14.4 | 13.5 |

- Row is `surfaceRaised`; sheet is `sheetBackground`.
- Separators and the light-mode tray shadow are decorative. Tray membership also shows through headers and spacing.
- The pill's edge in light and dark is decorative; its label and chevron identify it.

### Targets

- Rows are 64 tall and full width.
- Two-option toggle options, pills, reorder handles, Done and back are at least 44 × 44.

### Dynamic Type (accessibility sizes)

Frames: `mockups/settings/settings-ax5.png`, `settings-ax5-estimate.png`, `settings-ax5-units.png`, `log-buttons-ax5.png`.

| Element | Change |
|---|---|
| Row | Chip above the title. Title and subtitle wrap; never truncate |
| Disclosure, switch | Stay trailing, vertically centered |
| Value menu, info value, pill | Move under the title, leading-aligned |
| Two-option toggle | Full width under the title; options share the width and wrap their labels if needed |
| Switch + handle | Switch above the handle, trailing |
| Header, footnote | Wrap |

Test at AX5 on the smallest supported iPhone.

### VoiceOver

| Element | Label | Value | Traits, hint |
|---|---|---|---|
| Section header | Header text | | `.isHeader` |
| Disclosure row | Title | Subtitle | Button. Account keeps hint "Opens account settings" |
| Sync | “Sync with caregivers” | System on/off | While off: “This iPhone only” |
| Show next feed estimate | Title | System on/off | |
| Feed interval | "Feed interval" | "Automatic. Estimates the next feed from the last 72 hours of feed logs." or "3 hours" | Hide the footnote element so it isn't read twice |
| Two-option toggle | Row title | | Container; each option is a button with `.isSelected` when selected. Values read "Milliliters", "Fluid ounces", "Kilograms and centimeters", "Pounds and inches" |
| Info row | Title | Value | One element (`.combine`). Last backup label: "Last backup shared" |
| Erase this iPhone | Title | | Button, hint "Asks before erasing" |
| Copy diagnostics | Title | | Button. Announce "Diagnostics copied." (unchanged) |
| Privacy policy | Title | | Link, hint "Opens in your browser" |
| Log button row | Button name | System on/off | Actions "Move up", "Move down". Hidden rows read "off" |
| Shortcut row | "Shortcut 1" | "5 minutes ago" | Pop-up button |
| Time ring | "Time ring" | System on/off | Hint "Hold a log button to pick a time" |

### Identifiers

| ID | Element | Status |
|---|---|---|
| `settings`, `settingsScroll` | The tab, its scroll view | `settingsDone` retired |
| `settingsAccount`, `settingsCaregivers` | Account and Caregivers rows | Unchanged |
| `settingsEstimate` | Next feed estimate section (scroll target) | Unchanged |
| `birthDetails-birthDate`, `birthDetails-sex` | Birth date and sex rows | New (#884) |
| `estimateEnabled`, `feedInterval` | Estimate switch, interval menu | Unchanged. `feedInterval` gains Automatic |
| `bottleVolumeUnit`, `growthUnits` | Units controls | Each ID sits on its two-option toggle container |
| `settingsExport`, `settingsRestore`, `huckleberryImport` | Data rows | Unchanged |
| `erase-phone`, `erase-phone-result` | Erase row and its result | Unchanged IDs; moved to Data |
| `versionFooter`, `diagnosticsAccount`, `copyDiagnostics` | About rows | Unchanged IDs; version is now a row |
| `showIntroduction` | About row, opens the introduction | New (#885) |
| `privacyPolicy` | About row, opens the privacy policy | New |
| `syncEnabled`, `diagnosticsSync`, `lastBackupShared` | Sync switch, About sync and backup rows | New |
| `settingsLogButtons`, `settingsTimeShortcuts` | Customize rows | New |
| `logButtonBottle`, `logButtonDiaper`, `logButtonNursing`, `logButtonPump`, `logButtonGrowth` | Log buttons page rows | New |
| `timeShortcut1`, `timeShortcut2`, `timeShortcut3`, `timeRingEnabled` | Time shortcuts page | New |
| `settingsBottleShortcuts`, `bottleShortcut1` … `bottleShortcut3` | Bottle amount shortcuts row and editor | New |

### Other settings

- **Increase Contrast:** Light recessed tracks get a 1 pt `separator` stroke (§15).
- **Reduce Motion:** no switch or reorder animation.

## 10. Tokens (add to `pebble-tokens.json`)

No new colors. The switch reuses existing tokens (section 5). The implementation PR adds these sizes to `pebble-tokens.json` and Swift together.

```json
{
  "size": {
    "settingsGroup": { "radius": 26, "rowMinHeight": 64, "rowPadding": [8, 14, 8, 12], "chip": 34, "gap": 12,
                       "separatorInset": 58, "headerLeading": 12, "headerGap": 8, "footnoteGap": 8, "sectionGap": 28 },
    "pebbleSwitch": { "width": 63, "height": 28, "knobWidth": 37, "knobHeight": 24, "inset": 2,
                      "offStroke": 1.5, "offStrokeIncreaseContrast": 2, "offKnobStroke": 1 },
    "unitToggle": { "selectedStroke": 1.5 },
    "logButtonPreview": { "radius": 26, "padding": 14, "buttonHeight": 44, "gap": 10, "glyph": 20 }
  }
}
```

`settingsGroup` replaces `settingsRow` in Settings.

## 11. Copy

| Where | String |
|---|---|
| Headers | "Account and sharing", "Growth percentiles", "Next feed estimate", "Customize", "Units", "Data", "About" (rendered uppercase) |
| Sync | “Sync with caregivers” |
| Caregivers, no enrollment | “This iPhone only” |
| Estimate | "Show next feed estimate", "Feed interval", "Automatic", "Estimates the next feed from the last 72 hours of feed logs." |
| Customize | "Log buttons", "Time shortcuts", "5, 15, 30 min ago. Ring on." |
| Log buttons page | "Preview", "Shown on Today", "Hidden", "Growth never appears on the Quick log widget. Other buttons you hide leave it too. You can still log everything with +." |
| Time shortcuts page | "Shortcuts", "Shortcut 1", "5 min ago", "Used by the time ring. Sorted shortest first.", "Long-press", "Time ring", "Hold a log button to pick a time" |
| About | "Version", "Account", "Sync" (problems only), "Last backup", "Copy diagnostics", "Copied", "Show introduction again", "Privacy policy" |

Partner Off reuses #408 Leave copy. Owner Off uses [End sharing](sharing-addendum.md#turning-off).

## 12. Tests and QA tour

- **`QATour/SharingExitTour.swift`:** check the unconfirmed warning on the first-run screen, then leave the introduction to an empty Today. After interrupted erase, relaunch, log locally, and check the Data footnote. Check wrapping at AX5 and one VoiceOver announcement on device.

- **`QATour/steps/settings.json`:** retake every `settings` and `settings-about` frame (light, dark, ax5). The erase steps show the Data row (`erase-phone`), dialog, the first run, then the empty Today.
- **New steps:** `light:settings-log-buttons`, `dark:settings-log-buttons`, `ax5:settings-log-buttons`, `light:settings-time-shortcuts`, `dark:settings-time-shortcuts`, `light:settings-sync-off`.
- **`QATour/SettingsTour.swift`:** check Automatic in the `feedInterval` menu.
- **UI tests:** `settingsExport` and `settingsRestore` keep their IDs (`QuickLogUITests/BackupScreens.swift`).
- **Unit tests:** estimate preference migration per #453 (absent, positive, `0`, mode switch keeps the fixed value); log button order and visibility (at least one shown); shortcut sort and no duplicates.

## 13. Frames

| File | Shows |
|---|---|
| `mockups/settings/settings-light.png`, `settings-night.png`, `settings-dark.png` | Whole page |
| `mockups/settings/settings-light-screen.png`, `settings-night-screen.png`, `settings-dark-screen.png` | First screen |
| `mockups/settings/settings-night-screen-estimate.png` | Night, scrolled to Next feed estimate |
| `mockups/settings/settings-ax5.png`, `settings-ax5-estimate.png`, `settings-ax5-units.png` | AX5 |
| `mockups/settings/log-buttons-light.png`, `log-buttons-night.png`, `log-buttons-ax5.png` | Log buttons page, Pump hidden |
| `mockups/settings/time-shortcuts-light.png`, `time-shortcuts-night.png` | Time shortcuts page, defaults |
| `mockups/settings/settings-compare.png` | Shipped screen and variants A, B, C side by side |
