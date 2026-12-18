# Pebble addendum: Account in Settings

Extends `docs/design/pebble-spec.md`. Section numbers (§) refer to that file. Settings itself (the gear on Today, the sheet, its other sections) comes from #345 and PR #366. This addendum adds the Account and Caregivers rows, the account line in About, the Account page in every state, and the Delete account and Erase journal sheets. It replaces the More tab from #380 (#383).

Mockups are in `mockups/account/`. Frame numbers below refer to `mockups/account/board-light.png` and `mockups/account/board-night.png`. All data is synthetic.

![Light](mockups/account/board-light.png)
![Night](mockups/account/board-night.png)

## 1. Decisions (owner)

- **Direction:** 1, Plain page. Account is an ordinary row in Settings. Its page says what an account does today, then shows the Apple button.
- **Show Account now**, with honest copy: signing in doesn't upload entries or turn on sharing yet.
- **Delete confirm button:** Stop colors (#382, card A).
- **Erase switch:** reads "Also erase the journal on this iPhone". When it's on, the confirm button reads "Delete account and erase journal".
- **Cancel** in the delete sheets stays a text button.
- **Tabs** are Today, Timeline and Growth. Remove More.

## 2. Settings

### Account and sharing section

- **Position:** the first section of Settings, above "Next feed estimate".
- **Header:** the section title "Account and sharing", in the same style as #366's other section titles (`.headline`, `.isHeader`).
- **Rows:** two separate raised rows, 12 apart. They are not inside a section box. Each row is a `NavigationLink` with `PebbleButtonStyle(radius: 22)`, min height 64, horizontal padding 12. The label row is:
  - a 34 pt chip,
  - 12 gap,
  - the title (`.headline`) over a subtitle (`rowSubtitle`, `textSecondary`),
  - a trailing `chevron.right` in `textSecondary`.
- **Frame:** 1.

| Row | ID | Chip | Subtitle | VoiceOver |
|---|---|---|---|---|
| Account | `settingsAccount` | `person.crop.circle` | The state's status text (section 4). While the account service loads: "Checking" | Label "Account", value = subtitle, hint "Opens account settings" |
| Caregivers | `settingsCaregivers` | `person.2` | "Only you, on this iPhone". With `store.syncEnabled`: "Shared with Partner (practice)" | Label "Caregivers", value = subtitle |

- **Caregivers page:** content unchanged from #380.
- **Loading:** the app root creates the account service once so enrolled members can resume practice sync without opening Settings. Disable the Account row and Copy diagnostics until the service exists.

### About section

- **Account line:** add one line after the version line: "**Account:** Not signed in".
  - ID `diagnosticsAccount`.
  - Use `.accessibilityElement(children: .ignore)`, label "Account", value = the status text.
  - Frame: 2.
- **Copy diagnostics:** add `account: signedOut | signedIn | notConfigured | deletionRecovery | recoveryUnavailable` to the report. Never include an email, an Apple subject or an account ID.
- **Retired IDs:** `moreCaregivers`, `moreAccount` and `moreDiagnostics`.

## 3. Account page

- **Navigation:** pushed inside Settings' `NavigationStack`. Inline title "Account" and the system back button.
- **Layout:** a `ScrollView` with 16 side margins and `PebbleBackground`. Top to bottom:
  1. **Status card** (recessed, radius 34, padding 16 top, 18 sides, 18 bottom):
     - A 40 pt chip with the state glyph.
     - The status title (`cardTitle`): ID `accountStatus`, trait `.isHeader`. Its text is exactly the status text, because the QA tour reads it.
     - The body (`rowSubtitle`, `textSecondary`), 10 below the title, as a separate element.
  2. **Busy row or result banner**, when present, 10 to 12 below the card (section 5).
  3. **State content** (section 4). Blocks are 20 apart. Captions sit 8 below their row.

### Components

| Component | Spec |
|---|---|
| Info tray | `sectionHeader` title, then a recessed tray (radius 34, vertical padding 4). Rows: min height 66, padding 10 / 16, 34 pt chip aligned to the first line, title `rowTitle`, subtitle `rowSubtitle` `textSecondary`. `separator` inset 62. Not interactive. Each row is one VoiceOver element (`.combine`) |
| Action row | A raised group (`.pebbleRaised(radius: 22)`) holding one `Button`. Min height 56, padding 8 top and bottom, 12 leading, 14 trailing, 34 pt chip, 12 gap, title `.headline`. No chevron. Destructive rows color the title and chip glyph with `destructiveText`; the chip fill stays `chipFill` |
| Caption | `rowSubtitle` in `textSecondary`, 8 below the row, inset 10. Centered only under the Apple button |
| Apple button | The existing `AppleSignInControl` (`ASAuthorizationAppleIDButton(type: .signIn)`). See below |
| Busy row | `ProgressView()` plus a label (`rowSubtitle` Semibold, `textSecondary`). Min height 44, gap 10. ID `accountBusy` |
| Result banner | The saved and failed banner component from §11, placed in the page instead of floating. Raised, radius 22, min height 56, padding 8 top and bottom, 16 leading, 10 trailing. Icon 22: `checkmark.circle` for success, `exclamationmark.circle` for failure, `info.circle` for a cancel. Title `bannerTitle`, subtitle `bannerSubtitle`. ID `accountResult`, whose accessibility label is the full message: title and subtitle joined with a space |

**Apple button:**
- **Style:** `.black` in light, `.white` in dark and night. Apple's guidelines require white on dark backgrounds.
- **Mode changes:** recreate the button when the style changes (`.id(style)`, as today).
- **Shape:** full width. Height `@ScaledMetric(relativeTo: .body) var signInHeight = 50`, clamped to 44...92. `cornerRadius` = height / 2.
- **Don't** tint, recolor, relabel or overlay it.
- **While busy:** set `isEnabled = false` and `alpha = 0.4`. The UIKit button doesn't dim itself.

**While busy:**
- Every control on the page is `.disabled(true)` at opacity 0.4.
- Hide the back button (`.navigationBarBackButtonHidden(true)`).
- Disable Settings' Done button.
- Set `.interactiveDismissDisabled(true)` on the Settings sheet.

## 4. States

| State | Status text (`accountStatus`, Settings subtitle, Diagnostics) | Chip | Body | Content below | Frame |
|---|---|---|---|---|---|
| `notConfigured` | Sync isn't set up in this build | `info.circle` | This build can't sign in. You can keep logging. Your journal is saved on this iPhone. | Nothing. No Apple button | 3 |
| `signedOut` | Not signed in | `person.crop.circle` | You can log without an account. Signing in doesn't upload entries or turn on sharing yet. | "What an account does" info tray, then the Apple button and its caption | 4 |
| `signedIn` | Signed in with Apple | `person.crop.circle.badge.checkmark` | Sharing with a partner comes in a later update. Until then, your entries stay on this iPhone. | The Sign out row and its caption, then the Delete account row and its caption | 7 |
| `deletionRecovery(confirmed: false, canRetryRemote: true)` | Deletion not confirmed | `exclamationmark.circle` | Changelog didn't hear back from the server. You can try again or sign out on this iPhone. | Retry account deletion, Sign out on this iPhone, and (if `eraseRequested`) Erase the journal | 13 |
| `deletionRecovery(confirmed: true, …)` | **Account deleted** (was "Local cleanup pending") | `checkmark.circle` | Finish clearing account data from this iPhone. | Clear account data, and (if `eraseRequested`) Erase the journal | 14 |
| `deletionRecovery(confirmed: false, canRetryRemote: false)` | Deletion not confirmed | `exclamationmark.circle` | Changelog can't tell whether your account was deleted. These choices only affect this iPhone. | Clear account data, and (if `eraseRequested`) Erase the journal | 15 |
| `recoveryUnavailable` | Can't verify the deletion request | `exclamationmark.circle` | A deletion request on this iPhone came from a different account or a different build of Changelog. Nothing on this iPhone changes until it's resolved. | Caption only: "If this keeps showing, copy diagnostics in Settings and include them when you report it." | 17 |

### Signed out: "What an account does"

Rows in this order:

| Chip | Title | Subtitle |
|---|---|---|
| `person.2` | Needed for sharing, later | Sharing the log with a partner comes in a later update. |
| `iphone` | Your journal stays on this iPhone | Signing out or deleting your account keeps it, unless you choose to erase it. |
| `eye.slash` | No name or email | Changelog doesn't ask Apple for them. |

- **Apple button:** 16 below the tray (`accountSignIn`).
- **Caption** under the button, centered: "You can sign out or delete your account at any time."
- **Accuracy:** the third row is true because `requestedScopes = []` (`AppleAccountAuthorization.swift`). If scopes are ever added, change the row.

### Signed in: action rows

| Row | ID | Chip | Style | Caption | VoiceOver hint |
|---|---|---|---|---|---|
| Sign out | `accountSignOut` | `rectangle.portrait.and.arrow.right` | Normal | If you sign out, your journal stays on this iPhone. | Same as the caption |
| Delete account | `accountDelete` | `trash` | Destructive | Deletes your account and any shared logs you own. | "Opens a summary before anything is deleted" |

Sign out has no confirmation, as in #380.

### Recovery: action rows

| Row | ID | Shown when | Chip | Style | Caption | Action |
|---|---|---|---|---|---|---|
| Retry account deletion | `retryAccountDelete` | Not confirmed and `canRetryRemote` | `trash` | Destructive | Apple will ask you to confirm it's you. | Opens the delete sheet with `retrying: true`, `allowErase: eraseRequested` |
| Sign out on this iPhone | `recoverySignOut` | Not confirmed and `canRetryRemote` | `rectangle.portrait.and.arrow.right` | Normal | none | `finishDeletionLocally(eraseThisIPhone: false)` |
| Clear account data | `accountKeepJournals` | Confirmed, or not confirmed without `canRetryRemote` | `iphone` | Normal | "This step does not erase or restore journal entries." If not confirmed, append " Apple will ask you to verify the account that asked for deletion." | `finishDeletionLocally(eraseThisIPhone: false)` |
| Erase the journal from this iPhone | `accountLocalErase` | `eraseRequested` | `trash` | Destructive | You asked to erase it when you deleted your account. | Opens the Erase journal sheet (section 7) |

## 5. Actions, busy labels and results

`run(success:failure:)` becomes per action. "Banner" means the result banner in section 3.

| Action | Busy label | Success banner (title / subtitle) | Failure banner | Cancel banner |
|---|---|---|---|---|
| Sign in | Signing in | None: the status card changes. Announce "Signed in with Apple." | Couldn't sign in. Try again. | Sign in canceled. Nothing changed. |
| Sign out | Signing out | Signed out. / Your journal is still on this iPhone. | Couldn't finish signing out. Try again. | n/a |
| Delete, switch off | Deleting your account | Account deleted. / Your journal is still on this iPhone. | Couldn't finish deleting your account. Try again. | Deletion canceled. Nothing was deleted. |
| Delete, switch on | Deleting your account | Account deleted. / The journal was erased from this iPhone. | Same | Same |
| Retry delete, switch off | Deleting your account | Account deleted. / No journal entries were erased in this step. | Same | Retry canceled. Nothing changed in this step. |
| Sign out on this iPhone | Signing out | Signed out on this iPhone. / Changelog couldn't confirm the server deleted your account. | Couldn't finish signing out. Try again. | n/a |
| Clear account data, confirmed | Clearing account data | Account data cleared. / No journal entries were erased in this step. | Couldn't finish clearing data on this iPhone. Try again. | n/a |
| Clear account data, not confirmed | Clearing account data | Account data cleared. / No journal entries were erased in this step. Changelog couldn't confirm the server deleted your account. | Same | Canceled. Nothing changed. |
| Erase the journal | Erasing the journal | Journal erased from this iPhone. Not confirmed: subtitle "Changelog couldn't confirm the server deleted your account." | Same | Canceled. Nothing changed. |

- **After deleting or clearing,** the state is usually `signedOut`, so the banner shows on the signed-out page (frame 12). If a failure leaves a deletion request pending, the page shows the matching recovery state with the failure banner under its card.
- **Cancel:** canceling Apple's prompt makes no changes in this attempt. On retry, say nothing about earlier attempts. No haptic.
- **Lifetime:** the banner stays until the next action starts or the page closes.
- **Haptics (§13):** `.sensoryFeedback(.success)` after the operation commits; `.warning` on failure.
- **Announcements:** post the busy label once when work starts, and the full result message once. Don't repeat.

## 6. Delete account sheet

- **Presentation:** `.sheet` from the Account page, with its own `NavigationStack` and `.presentationDetents([.large])`. Same background as Settings.
- **Toolbar:**
  - `.cancellationAction`: the text button "Cancel" (`cancelAccountDelete`).
  - Inline title "Delete account?".
- **Frames:** 9 (switch off), 10 (switch on), and AX5.

Content, top to bottom:
1. `sectionHeader` "What happens".
2. An info tray with three rows:

| Chip | Switch off | Switch on |
|---|---|---|
| `trash` | Your account is deleted / With any shared logs you own. You leave logs you joined. | Same |
| `person.2` | Other caregivers keep their entries / Entries already on their phones stay there. | Same |
| `iphone` | Your journal stays on this iPhone / Unless you turn on the switch below. | Your journal is erased from this iPhone / With any practice journal. This can't be undone. When `retrying`, add: " This includes entries added since your first request." |

   - On retry with the switch off, row 3 says "This retry won't erase journal entries". When `allowErase` is false, hide the switch and omit the subtitle.

3. 16 below: an action-row group holding a `Toggle`:
   - Chip `iphone`, label "Also erase the journal on this iPhone".
   - ID `eraseThisIPhone`. Off every time the sheet opens. Global tint (`tabSelected`).
4. Caption: "Apple will ask you to confirm it's you."
5. Confirm button (`confirmAccountDelete`):
   - Label: "Delete account" with the switch off, "Delete account and erase journal" with it on.
   - Style: `PebbleDestructiveButtonStyle` (below), full width, `Capsule()`, height 60, label `.headline.bold()`.
   - Placement: pinned with `.safeAreaInset(edge: .bottom)`, 16 side margins, 16 above the bottom safe area. At accessibility sizes it isn't pinned; it follows the caption in the scroll content, so it can't cover unread rows.

**Row 3 change:** when the switch flips, crossfade row 3 with `.animation(.easeOut(duration: 0.2), value: erase)`. No animation at night or with Reduce Motion.

**On confirm:**
- Dismiss the sheet, then start the delete from the Account page.
- Apple's prompt follows; it is system UI.
- Never start the delete before the sheet is gone.

**VoiceOver:**
- Order: Cancel, title, the three rows, the switch, the caption, then the confirm button.
- Don't move focus to the confirm button. Don't give it `.keyboardShortcut(.defaultAction)`.
- Switch hint: "Also erases entries from this iPhone."
- Confirm hint:
  - Switch off: "Deletes your account. Apple will ask you to confirm."
  - Switch on: "Deletes your account and erases the journal on this iPhone. Apple will ask you to confirm."

### `PebbleDestructiveButtonStyle` (fixes #382)

- **Colors:** fill `stopFill`, label and glyph `stopLabel`.
  - Light: rust `#9A4C1C` with white.
  - Dark: `#F2B565` with `#2A1A06`.
  - Night: `#2C1B0B` with `#F0AC68`.
- **Depth:**
  - Light and dark: `.pebbleRaised` shadows.
  - Night: a 2 pt `nightStopOutline` stroke inside the shape and no shadow.
- **Pressed:** §12. **Disabled:** opacity 0.4.
- **Why #382 happened:** `.borderedProminent` filled with the tint (`tabSelected`), and the page's `.foregroundStyle(textPrimary)` overrode the label. Those are the same color in every mode, so the label vanished. Set the label color inside the style's `makeBody`, so an ancestor `foregroundStyle` can't override it.
- **Test:** assert the button's label is "Delete account" and it is hittable in light, dark, night, Increase Contrast and AX5.

## 7. Erase journal sheet

Replaces `LocalEraseSheet`'s layout; same behavior. Frame 16.

- **Toolbar:** "Cancel" (`cancelLocalErase`) and the title "Erase journal?".
- **Header:** `sectionHeader` "What happens".
- **Info tray:**

| Chip | Title | Subtitle | Shown |
|---|---|---|---|
| `iphone` | Your journal is erased from this iPhone | With any practice journal, including entries added since your deletion request. This can't be undone. | Always |
| `person.2` | Other caregivers keep their entries | Entries on their phones stay there. | Always |
| `person.crop.circle` | Your account isn't deleted by this | It only affects this iPhone. Apple will ask you to verify the account that asked for deletion. | When the server deletion isn't confirmed |

- **Confirm:** "Erase journal" (`confirmLocalErase`), `PebbleDestructiveButtonStyle`, placed and announced like the delete sheet. Hint: "Erases the journal on this iPhone."

## 8. Copy changes from #380

| Where | Was | Now |
|---|---|---|
| Status, confirmed deletion | Local cleanup pending | Account deleted |
| Signed out | "Not signed in" only | Body, info tray and caption (section 4) |
| Signed in | If you sign out, your journal stays on this iPhone. | Unchanged; now a caption under Sign out, plus the body text |
| Delete sheet text | Four sentences | The three-row tray (section 6) |
| Delete sheet switch | Also erase this iPhone | Also erase the journal on this iPhone |
| Delete sheet button, switch on | Delete account | Delete account and erase journal |
| Recovery buttons | Retry account deletion / Sign out and keep journals / Clear account data and keep journals / Erase journals from this iPhone | Retry account deletion / Sign out on this iPhone / Clear account data / Erase the journal from this iPhone |
| Local erase sheet title | Erase local journals? | Erase journal? |
| Local erase button | Erase journals from this iPhone | Erase journal |
| Busy | Please wait | Per action (section 5) |
| Recovery results | — | Report only what the recovery step did. An earlier attempt may already have erased entries. |

Unchanged: "Not signed in", "Signed in with Apple", "Sync isn't set up in this build", "Deletion not confirmed", "Can't verify the deletion request", "Delete account?", "Delete account", "Cancel", "Apple will ask you to confirm it's you."

## 9. Tokens (add to `pebble-tokens.json`)

```json
{
  "color": {
    "destructiveText": { "light": "#9A4C1C", "dark": "#F2B565", "night": "#F0AC68" }
  },
  "size": {
    "settingsRow": { "minHeight": 64, "radius": 22, "chip": 34, "gap": 12, "paddingHorizontal": 12 },
    "accountActionRow": { "minHeight": 56, "radius": 22, "chip": 34, "paddingLeading": 12, "paddingTrailing": 14 },
    "infoTray": { "radius": 34, "rowMinHeight": 66, "rowPadding": [10, 16], "chip": 34, "separatorInset": 62 },
    "accountStatusCard": { "radius": 34, "padding": [16, 18, 18, 18], "chip": 40, "bodyTopGap": 10 },
    "appleButton": { "height": 50, "minHeight": 44, "maxHeight": 92, "cornerRadius": "height / 2" },
    "destructiveButton": { "height": 60, "nightOutline": 2, "sideMargin": 16, "bottomGap": 16 },
    "busyRow": { "minHeight": 44, "gap": 10 },
    "accountBlockGap": 20,
    "captionGap": 8,
    "disabledOpacity": 0.4
  }
}
```

Result banners reuse the §11 banner tokens. The delete button reuses `stopFill`, `stopLabel` and `nightStopOutline`.

## 10. Accessibility

### Contrast

| Pair | Target | Light | Dark | Night |
|---|---|---|---|---|
| `destructiveText` on raised | 4.5:1 | 5.8 | 8.9 | 10.8 |
| `destructiveText` on sheet background | 4.5:1 | 5.2 | 9.4 | 10.8 |
| Destructive button label on fill | 4.5:1 | 6.1 | 9.3 | 8.5 |
| Night destructive outline on black | 3:1 | n/a | n/a | 10.8 |
| Info row subtitle on recessed | 4.5:1 | 5.8 | 9.3 | 5.4 |

The Apple button's colors are Apple's. At night it is the brightest element on the Account page, and it appears only there.

### Targets
- Everything tappable is at least 44 × 44.
- Settings rows are 64 tall, action rows 56, the Apple button 44 to 92, and the delete button 60.

### Dynamic Type (accessibility sizes)

| Element | Change |
|---|---|
| Status card | The chip sits above the title; the body wraps |
| Signed out | The Apple button and its caption move directly under the status card, before "What an account does" (frame "Signed out, AX5") |
| Info tray rows | The chip sits above the text |
| Action and Settings rows | The chip sits above the title, the title wraps, and the chevron stays trailing |
| Delete and Erase sheets | The confirm button isn't pinned; it follows the content (frame "Delete sheet, AX5") |
| Toolbar | System sizing with the Large Content Viewer |

Test at AX5 on the smallest supported iPhone.

### VoiceOver
- **Status title** (`accountStatus`) is a header. The body is a separate element after it.
- **Info rows** are combined elements and aren't buttons.
- **Action rows** are buttons labelled with their title. Hints are listed in section 4.
- **Busy and result messages** are each announced once (section 5).
- **Settings rows:** see section 2.

### Other settings
- **Reduce Motion:** banners appear with opacity only, and the delete sheet's row 3 doesn't animate.
- **Increase Contrast:** recessed surfaces get the §15 stroke. The night destructive outline stays 2 pt.
- **Reduce Transparency:** no change. There's no glass in these screens beyond system bars.

## 11. Accessibility identifiers

| ID | Element | Status |
|---|---|---|
| `settingsAccount`, `settingsCaregivers` | Settings rows | New. Replace `moreAccount`, `moreCaregivers` |
| `diagnosticsAccount` | The About line "Account: …" | Moved from More › Diagnostics |
| `accountStatus`, `accountSignIn`, `accountSignOut`, `accountDelete`, `accountResult` | Account page | Unchanged |
| `accountBusy` | Busy row | New |
| `retryAccountDelete`, `recoverySignOut`, `accountKeepJournals`, `accountLocalErase` | Recovery rows | Unchanged |
| `eraseThisIPhone`, `confirmAccountDelete`, `cancelAccountDelete` | Delete sheet | Unchanged |
| `confirmLocalErase`, `cancelLocalErase` | Erase journal sheet | Unchanged |
| `moreDiagnostics` | | Retired |

## 12. Tests and QA tour

- **`QATour/AccountTour.swift`:**
  - Open Settings with the Today gear instead of the More tab.
  - Expect "Account deleted" where it expected "Local cleanup pending".
  - Expect "Account data cleared. No journal entries were erased in this step." whether the earlier attempt stopped before or after erasure.
- **`QuickLogUITests/AccountScreens.swift`:** go through Settings › Account. Capture frames 4, 7, 9 and 10 in light and night, plus the signed-out and delete-sheet frames at AX5.
- **Diagnostics:** the QA check on label "Account" and value "Signed in with Apple" now targets `diagnosticsAccount` in About.
- **Deletion discoverability** (App Review 5.1.1(v)): Today gear › Settings › Account › Delete account, three taps from Today.

## 13. Frames

| # | File stem | State |
|---|---|---|
| 1 | `settings` | Settings, signed out |
| 2 | `settings-about` | Settings, About with the account line |
| 3 | `account-not-configured` | `notConfigured` |
| 4 | `account-signed-out` | `signedOut` |
| 5 | `account-signing-in` | Signing in (busy) |
| 6 | `account-sign-in-failed` | Sign in failed |
| 7 | `account-signed-in` | `signedIn` |
| 8 | `account-signed-out-result` | After Sign out |
| 9 | `delete-sheet` | Delete sheet, switch off |
| 10 | `delete-sheet-erase` | Delete sheet, switch on |
| 11 | `account-deleting` | Deleting (busy) |
| 12 | `account-deleted` | After deletion, journal kept |
| 13 | `recovery-retry` | Not confirmed, can retry, erase requested |
| 14 | `recovery-confirmed` | Confirmed, cleanup left, erase requested |
| 15 | `recovery-unconfirmed` | Not confirmed, can't retry |
| 16 | `erase-sheet` | Erase journal sheet, server not confirmed |
| 17 | `account-unavailable` | `recoveryUnavailable` |
| AX5 | `account-signed-out-ax5`, `delete-sheet-ax5` | Light only |

Each numbered frame exists as `mockups/account/<stem>-light.png` and `mockups/account/<stem>-night.png`.
