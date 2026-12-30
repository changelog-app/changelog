# UI test budget

Status: Accepted (owner approved the cut list in chat, 2026-12-25; amended 2026-12-29: old screen tests thinned out)

## Context
PR iPhone rounds grew from ~30 min (12-16) to ~2 h on two Macs (12-25); GitHub gives
the repo five. 46 of 47 app PRs since #530 ran every area: one unclaimed file selected all.
12-20 to 12-25: 54 of 144 red iOS jobs were UI tests, most of them simulator or test
faults (`testSyntheticWidgets` 20). Real bugs surfaced on PRs that changed that
feature (#509, #531, #549, #557, #585, #631). Main's full suite: 14 runs, none.

## Decision
- Owner, 2026-12-29, from chat: thin out the old screen tests. Each one names the serious failure that only it can find; what can't goes or
  becomes a faster unit test.
  - Serious: data lost, entry wrong or missing, control nobody can reach, crash, something private visible. A picture is no reason by
    itself. One exception, `testWidgetBoards`: designs start from the real faces (`widget-background-addendum.md` §D).
  - Failure stands above the test. A test walks its screen once, finds controls by accessibility identifier, shares
    `QuickLogUITests/Screens.swift`. Table below.
  - Three big ideas: these tests found one real bug (log with only a newer version's entries). Every other red was a test that
    expected the old screen.
- One Mac per PR round (owner 2026-12-28, from chat; was ≤30 min, else two). Two only when one could run into the job's 120 min
  limit: 75 planned min, slow Macs took 1.5 times the plan. Main's full suite follows the same rule since 2026-12-29: one, two once the
  lists are long. Widget faces and editor share a Mac: the faces warm its simulator.
- PR the Mac builder made (`ci_paths.built`: `mac-builder/<idea>-<run>` in this repository, opened by factory App or owner): all unit tests before the
  merge, no screen test, `EveryRound` neither (owner 2026-12-28, from chat). The two widget drawing suites keep their rule. Review compares pictures from
  the builder's own run (`review.builder_pictures`). Other PRs keep every area they touch: Copilot on Linux can't compile or run the app.
  Accepted risk: a screen its builder didn't test breaks → main's full suite finds it ≤12 h later (18 h while PRs wait), maybe after TestFlight. Same
  for a commit someone, Copilot too, pushes to such a branch.
- Old screen tests run only on `main`, twice a day; the Mac builder runs none (Owner, 2026-12-29, from chat). His question: "798 also spent a lot
  of time clicking around [...] any way to reduce this? it took like 3h 29m to do this, which, even though the feature requires some tests,
  seems excessive". Price he knows: `main` red more often for some hours; a bug only an old test catches reaches TestFlight first.
  - Build, fix round, merge round: quick looks, the test the idea adds, for a widget change `testWidgetBoards` (the widget's pictures). `builder ui` and
    `builder look` refuse any other. New = neither `main` nor the branch's start has it; one that does most of what a gone test did = that one, renamed.
  - Old test the change makes wrong: adapted, compiled, named in the PR as not run.
  - Repair of a red `main`: exactly the tests that failed there, all in one repair, `testQuickLogEditor` too.
  - Review can't ask for an old test to run. Changed screen without a picture → the idea's own test takes it.
  - Unchanged: unit tests, lint, review, required checks, privacy scan, full suite's rhythm. Other PRs keep their areas.
- PR rounds run touched areas only, light and dark, plus one test every round:
  the nursing timer keeps working after a failed save, and its retry saves. Unclaimed UI file → Today pictures, never none.
- A PR runs only its own areas (owner 2026-12-25, changed files only): a screen's file runs the area it belongs to, not
  every area that pictures it; a UI test edit runs that test; a helper several areas call gets one
  try, in the shortest. Main's full suite runs the rest, up to 12 h later (18 h while PRs wait for Macs).
- File lists: one area, `Widgets`, for widgets, Lock Screen faces and Live Activity since 2026-12-29: one short test draws them all. `ci.yml` runs
  a short area that takes pictures, `ci_paths.py` none.
- Same rule for the two unit test suites that draw every widget state (5 min, #768): only when what they draw
  changed (`ci_paths.LAYOUT`). Of the last 26 app PRs, 12 would skip them.
- After a passed round, the next ones test only what changed since the last passed one ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/792#issuecomment-8145240142); details [decided by factory](https://github.com/changelog-app/changelog/pull/792#issuecomment-8145240403)):
  every change tested once, nothing twice. Always with build, unit tests and the every-round test.
  - Changed = GitHub's difference between the passed version and this one, only files the PR touches then or now. Plus
    each of them `main` changed too since the passed version left it: merged in or not (CI tests the merge), conflict
    resolved by hand, also by keeping the PR's side. Rounds that failed or were cancelled in between don't count as passed,
    so their changes stay in. Nor do rounds of an earlier PR of the same branch.
  - Pictures the new round doesn't retake come along as `quick-log-screenshots-earlier`: review sees every changed screen.
    A picture missing there (expired, new in its set, named by a later plan) → its area runs. App code changed, Core
    included → the areas of the plan's pictures run.
  - First round, or any doubt (no passed round, history rewritten, GitHub error, 300 files): everything the PR touches, as
    before. An old version's run started again: every area, its file list would be the newest version's. A round
    started again never counts itself as the passed one.
  - Accepted risk: a late change breaks a screen `paths` don't connect to it. Main's full suite shows it hours later.
- One repair for all that fails on `main` (decided by factory, 2026-12-29; since old screen tests run only there, several can). A Mac of the
  full suite stops only after 20 failed tests (was 5: the rest never ran and showed 12 h later, as the next repair), or with a failure
  95 min after its first test call: past the job's 120 min no list would be left. The repair reads every name, not only the seven with a line of their own.
- Deleted: dark AX5, contrast and repeated AX5 tours, the AX1-AX4 switch-side labels, repeated
  sharing status and estimate states, stale 3 AM palette settings, the installed Care times walk (add, remove, units, deep links), three
  narrow tests, 7 of 12 Care times text-fit probes, the idle state of the Large totals check. Main only: leave and return.
- Amendment 2026-12-28 ([recorded choice A on #802](https://github.com/changelog-app/changelog/issues/802#issuecomment-8148527874)): `testBottleSheetHidesWhileInactive` → `testReturningKeepsContentAndScroll`.
  Only it catches: log, scroll position or typed amount gone after iOS changes app state.
- `ci-ios-timer` (Lock Screen and Dynamic Island as iOS draws them, never required) starts by hand only (owner 2026-12-28, from chat):
  `gh workflow run feed-timer.yml --ref <branch>`. Nothing else runs `FeedTimerTour`, main's full suite neither: worth a start when a
  card's drawing, text or buttons changed. Same job name: a red one on a PR's newest version still holds
  the merge and gets a repair request; no red round, no diagnosis (only `ci.yml` runs count for those).
- Prefer a unit test. New UI test or `QATour/` step → PR names the serious failure
  only it catches.
- An idea's pictures: a short test of their own, own launch, own list in `scripts/screenshot-sets/`, ≤4 min; needs no serious failure named.
  Decided by factory (2026-12-28). Before: new screen joined the test that opens its area, which saved Mac time while every PR round ran
  screen tests. The builder runs its own now: in #836 the old `testTimeline` took 12 min twice, about 2.5 of each about the idea. Copilot's PRs still run
  their areas: a new area with its own `paths` runs instead of the long one.
  Price: main's full suite grows. Planned 69 of 75 min on one Mac: room for one more list of 4 min, then a second Mac starts by itself, or merge or drop some.
  Once the idea is on `main`, its test follows the rule above: names a serious failure, else goes at the next thinning.

## Numbers for "own areas only"
68 PRs replayed (12-18 to 12-26), minutes estimated from CI times after #753:

| Rule | Median | Average | Over 30 min | One Mac |
|---|---|---|---|---|
| Every area that pictures a changed screen or uses a changed helper | 26 | 29 | 21 | 32 |
| Own areas only | 26 | 26 | 10 | 42 |

Of 38 UI tests that failed on a PR since 12-20, 13 instead of 7 would first fail on main; probably one
real (#684). The six PRs with known real bugs still fail on the PR. Always one Mac: 23 of 38, one of
those six among them (#631) → rejected. A cap that fills the 30 min with other areas: same 13, more code → rejected.

## Numbers for "changed since the last passed round"
419 PR rounds, 12-17 to 12-27: 40,463 Mac min. 104 of them came after a passed one of the same PR: 11,661 min, about 4,300 under this rule
(minutes from `scripts/screenshot-sets`, build and unit tests included). Saves 18%; since 12-26, with own areas only, 12%
(1,149 → about 560 of 5,006 min). Files `main` changed too and the plan's pictures: 8 of 92 rounds replayed run more areas for
them, 2% of the rule's minutes.
Of 10 screen test failures in them, 1 would have shown on main first: `testPracticeLight` (#631, "Timed out while evaluating UI
query"), an unreliable test that failed on five branches that day and passed on a second try in two of them.

## Numbers for "one Mac, no screen test for the Mac builder"
Last round of each PR, minutes measured; new = same job up to the end of its unit tests:

| PR | Mac min | New |
|---|---|---|
| #780 | 66 | 24, widget drawing suites included |
| #791 | 59 | 17 |
| #813 | 46 | 20, widget drawing suites included |
| #815 | 92 | 13 |
| Average | 66 | 18 |

Not counted: screens the builder now tests itself, on the Mac it already has.
One Mac takes longer than two: median 20 min per round that had two.
29 rounds caught a real bug, all on code Copilot wrote on Linux; none of 46 on code built on a Mac.
Timer job 12-19 to 12-27: 46 finished runs, 23 red, none for a fault of the app: 19 the capture script or its reader, 2 Homebrew, 2 compile errors the
required jobs showed too. A picture it took while green (#598) shows the one fault known from there: time not bold, not at the right edge (#754);
it measures both since.

## Numbers for "no old screen test in the Mac builder"
#798, minutes on the simulator: first build 229 = 68 quick looks + 16 own test + 145 old tests (19, 7 failed first: they expected the old screen).
Merge round: 59 more of old ones. By this rule: 84 and the own test again. #831, #838, #798 together: about 4.5 h of old tests, one
real bug, a rare one. Quick looks found those that mattered.

## Every old screen test, 2026-12-29
Min: main's full suite 52624958480, the first with #798, #831, #838, #803 and #839. * It failed early there; median of three older runs.
Tests of the ideas after #798 stay as they are: `testTimelineAmount` (#803, 3.7 min), `testGrowthButton` (#839), `testFirstScreen` (#880).

| | Before | Now |
|---|---|---|
| Old tests | 32, 106 min | 16, 37 min |
| With `testTimelineAmount` and `testGrowthButton` | 114 min | 43 min |
| Mac time | 151 min on two Macs | 69 min on one |

Now = round 52639709285 of this change, all green, none repeated. It ran everything but `testTimelineAmount` (65 min, 4 added).
The one red before, `testToday`, was the test's fault: a backup restored by an earlier test had left pounds and inches, it waited for grams.

| Old test | Min | Walks through | Serious failure only it finds | Now |
|---|---|---|---|---|
| `testTimeline` | 19.3 | Edit and delete entries, swipe, pump editor, nursing split at two sizes, all of Trends | Scroll, tap or half a swipe deletes an entry; deleted one can't come back; row can't be corrected | Cut to `testTimelineSwipe`. Split and Trends numbers: unit tests |
| `testLockWidgetFaces` | 6.0 | 23 launches of in-app Lock Screen faces, text read back from pictures | None. Faces, fit, speech: unit tests | Deleted, gallery picture into `testWidgetBoards` |
| `testWidgetBoards` | 4.5 | 28 launches of in-app widget faces | None | Shortened to 8 launches. Design rule, `widget-background-addendum.md` §D |
| `testLiveActivity` | 2.0 | 10 launches of in-app cards | None. Layout, sides: unit tests | Deleted, one board into `testWidgetBoards`: Stop and Switch are buttons |
| `testRedactedWidgetsHidePrivateSpeech` | 1.1 | Hidden widgets, what VoiceOver says | Locked phone shows or speaks private entries | Kept, plus what was logged last |
| `testQuickLogEditor` | 7.1 | Installs small and medium widget, edits both, taps | Installed button logs nothing, twice or the wrong thing | Shortened to medium, now also with an empty log |
| `testCaregivers` | 7.3 | Owner, invite, expiry, camera denied, wrong code, join, resume, leave | Invite or upload before its warning; history or partner's entries gone after joining; nobody can remove, end or leave | Cut to `testSharing` |
| `testRealJournalSharing` | 3.1 | Four sync states, create, end | None: states are unit tests, rest is `testSharing` | Deleted |
| `testPractice` | 0.6 | Practice log with a partner's entry | None: `testSharing` shows a partner's entry | Deleted |
| `testSyncSurfaces` | 2.7 | Offline sign, unsent entry, Retry, eight pictures | Entry stays on this iPhone and nobody is told; Retry sends nothing | Cut to `testUnsentEntry` |
| `testToday` | 4.9* | Today by pages, largest text, colors, messages | None beyond `testMainScreen` and `testFailedSave` | Deleted |
| `testMainScreen` | 4.1 | Stop while scrolling, rings, small phone, largest text | Feed runs and nobody can stop it; log buttons, Settings or + covered; Trends empty | Shortened |
| `testTimers` | 4.7 | Start, set side, relaunch, stop, bottle, pump, amount later | Running feed gone after a restart; feed of the past not saved | Into `testEveryKindOfEntry` |
| `testLogSheets` | 1.1 | Each drawer opened and cancelled | None: nothing saved | Into `testEveryKindOfEntry` |
| `testLogDrawers` | 2.3 | Drawers, messages, largest text | Drawer can't be saved, chosen time ignored | Into `testEveryKindOfEntry` |
| `testGrowthEntry` | 4.1 | Growth drawer, units, dates, failed edit | Weight not saved. Values, units: unit tests | Into `testEveryKindOfEntry` |
| `testRadialQuickLog` | 5.4 | Rings of all buttons at three sizes | Hold logs something else. Its time: `eachRingChoiceSavesItsOwnTime`, new | Into `testRadialHold` |
| `testRadialBottleTapAndDrag` | 0.8 | Hold, cancel, drag a bottle | Cancelled hold logs; drag logs twice | Into `testRadialHold` |
| `testStopNursingTapAfterRadialCancel` | 0.9 | Hold Stop, cancel, tap | Stop dead after a hold | Into `testRadialHold` |
| `testSettings` | 4.3 | Shortcut pages, About, estimate off, two erase warnings | Entries still there after Erase this iPhone | Cut to `testErasePhone`, now looks for the entries |
| `testAccount` | 3.2 | Sign in, deletion sheet, both at largest text; never deleted | Nobody can delete the account | Cut to `testDeleteAccount`, now deletes |
| `testEstimates` | 5.3 | Six states of the estimate | None: time, words, reasons are unit tests | Deleted |
| `testDayLine` | 0.8 | One hour label | None | Deleted |
| `testFailedSave` | 2.1 | Failed save, standard and largest text | At largest text nobody sees that a save failed | Shortened to largest text, now two failures and Retry |
| `testTimerControlsPreserveFailedDiaperUntilRetry` | 0.5 | Failed save while a feed runs, Retry | Failed entry lost, Retry out of reach | Kept, every round |
| `testBackupExport`, `testBackupRestore`, `testBackupHuckleberry` | 3.3 | Previews, share, restore; import only opened | Success reported, entries missing | One test, `testBackup`, now imports and counts entries |
| `testNewerEntries` | 3.0 | Notice on four screens, two logs | Log with a newer version's entries looks empty or complete; backup without them | Shortened to one log |
| `testReturningKeepsContentAndScroll` | 1.4 | Leave app, come back | Typed amount or place gone after an unlock | Kept, plus a new text size |
| `testSheetsStayOpenAcrossDynamicTypeBoundary` | 1.4 | Text size changes over five open sheets | Typed text lost on a text size change | Bottle into `testReturningKeepsContentAndScroll`, four sheets deleted |
| `testTimelineNoteCanBeEditedAndRemoved` | 1.1 | Note logged, edited, removed | None: log, delete walked elsewhere; edited fields: `EntryDraftTests`, new | Deleted |

## Consequences
Nothing tests these since 2026-12-29: smallest iPhone below Today's first screen; largest text outside the failed-save walk; sheets other than Bottle that close on a
text size change; rings of the other buttons and sizes; camera denied; wrong or expired invite code; small Quick log widget installed;
Dynamic Island boards; day and week taps in Trends; the estimate's sheet on screen; Shortcuts pages in Settings; "Set side" menu of a feed
without a side; growth date in the wheel; nursing stretches in the editor. Most values and texts behind them are unit tested.
Unit tests alone now: end or leave that fails and leaves sharing on (`SettingsSyncExitTests`), camera purpose text (`test_invite_camera.py`).
Nor, since before: an installed widget that doesn't refresh or keeps another journal's data (saved files are unit-tested on the Practice
switch), Increase Contrast.
No phone check for them ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/786#issuecomment-8133288048)).
