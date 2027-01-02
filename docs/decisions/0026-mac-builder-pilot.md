# Mac builder

Status: Accepted. Pilot until 2026-12-29: since then it makes all app changes (first point of the decision)

## Context
Copilot cloud agent builds on Linux, can't compile or run app. App changes: 2.3 failed
iPhone rounds each, median 8.4 h opened to merged. Changes from sessions on a Mac: almost none failed.
Owner approved 2026-12-26 (from chat): pilot where a planned idea is built, tested and
made mergeable by one agent on a free Mac. Planning, review and release stay.

## Decision
- Owner, 2026-12-29, from chat: "The Mac builder makes all app changes. Copilot's cloud agent then only draws designs and resolves simple merge
  conflicts. The factory files its own tickets only when `main` breaks." ([record](https://github.com/changelog-app/changelog/pull/858#issuecomment-8184135414)). Done step by step: repairs of a red
  `main` first, then the end of Copilot's builds, both below.
- End of Copilot's builds (same choice; details decided by factory). No idea goes to the cloud agent: branch, model roles, plan hints, seats and
  `FACTORY_MAX_IN_FLIGHT` deleted. When it happened: no open PR, assigned idea, grant or run of that kind, no other allowed author.

  | Copilot still does | Where |
  |---|---|
  | Draws a design: rounds, finalizing, must-fix, red check, conflict | `design`, `design-relay`; `repair` for PRs with branch `copilot/*` and label `factory:design` |
  | Merges `main` into a PR if a conflict is its only problem | `repair`: Mac builder's PR unless the conflict is in app source (counts as one of its two rounds), or one a person gave Copilot |
  | Reviews a major dependency update and fixes what it breaks, one at a time, only while it has nothing but designs | `assign`, `dependabot_policy` |

  - App PR that needs a fix and gets no round → bot note `Held:` once per version, reason and way on: rounds switched off, both used, the
    last one ended without a new version (at once if its Mac said why, else after an hour), idea closed or rejected, failed only in the merge queue, not the builder's PR, last
    Copilot session there died (admission waits for one that ends well).
    Before, the PR stayed silent until the 4 h stall note, or went to Copilot once it was assigned there.
    Copilot assigned to a builder's PR (by hand, maybe by GitHub after a merge) changes nothing: the Mac builder makes the fixes.
  - Idea of another allowlisted author: planned as before, then one comment that nothing builds it, board "Stopped, needs a look by hand".
  - Idea merged only in part: stays open, no ticket, a person starts the rest on the same idea ([ADR 0023](0023-delivery-check.md)). That start is
    a new build from `main`; plan's `Assumes` is no reason for `builder stuck` where a merged part changed the app. If Copilot is still
    assigned there: unassign it first, else `start` sees its work in progress for a day.
  - Someone can still give Copilot an issue by hand. It counts as current work until closed, taken back or untouched for 24 h, its PR like any other. The factory doesn't repair that PR.
  - Reader of old bundles in `assignment` deleted too: two issues ever had the marker (#346, #569), both done, no writer since 2026-12-23.
- `mac-builder.yml`: `workflow_dispatch`, `main`, owner's account only. No label, state or
  assignment.
- Several ideas at once (owner 2026-12-28, from chat): no fixed number of runs, never two for one idea. A new one may start next to
  current work if it shares at most two app source files (`App/`, `Packages/*/Sources/`, `Shared/`, `Widgets/`) with each piece of it. Before: one run,
  no shared file, tests included ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/790#issuecomment-8135160214)). Tests, docs, picture lists, tour files
  don't count. A folder both plans name, a plan without an app source file, work that names no file yet → wait. On a conflict builder or Copilot
  solves it; he accepts an extra fix round now and then.
- On top of an open PR (owner 2026-12-28, from chat): #835 opened 15:18, next idea shared more than two app files, waited 8 h for the merge. In the
  seven builder PRs until then 71 of about 3,980 app lines changed after opening. So a build may start on another build's PR once `ci-core` passed there,
  without a review, one level deep. Price he accepted: PR underneath thrown out → build on top wasted. `assignment.start_on` alone decides the base,
  for the automatic choice, `start` and the Mac's second look. Rest decided by factory, "A" = PR underneath, "B" = build on top:

  | Case | What happens |
  |---|---|
  | Nothing in B's way | From newest `main` |
  | Only A in its way (shared files, `blocked_by` or both). A = builder's PR into `main`, `ci-core` green on newest version, no draft, stop label or stall note, idea not halted or rejected. `blocked_by`: A says `Fixes` for that idea | B starts from A's newest commit merged with `main` of its own start (2026-12-29), picked in `start`. Brief names A, has its diff, says: not your job |
  | Same, but A conflicts with `main` | B waits, no Mac. Usual rules solve A's conflict; B starts once A has merged, or earlier if A's newest version merges cleanly again. One comment on B per version of A, board: "Waits for #N to merge, which conflicts with main". GitHub's `mergeable` keeps it from starting; no answer yet → git in `start` decides, that refusal counts for an hour. Merge without a conflict, but git moves A's edit into a file the builder never changes: refused too, tried again each hour, no comment |
  | Two in the way. Or A red, still running, held, parked, halted, or itself on top of an unmerged PR. Or a blocker without such a PR | B waits. Started by hand: refused, blocker named. Before, a start by hand didn't look at `blocked_by` |
  | A says only `Part of` for the idea that blocks B (decided by factory, 2026-12-29) | B waits for that idea, not for A: a person closes it once nothing is missing (ADR 0023). Board: "Waits for #N", N = the idea. Shared files alone, no `blocked_by`: starts on A as above, A's merge ends that wait |
  | A changes, merges, turns to `Part of` or gets a label while B waits for its Mac or builds | B keeps both start commits, unless something else came in its way |
  | A closed unmerged while B waits for its Mac | Mac refuses before it builds. B may start anew an hour later |
  | B built, A open | Branch only, no PR: nobody can review or merge both mixed. One commit on top of the merge of both. Its message holds PR text and `Stands on <branch of A>`. Board: "Built, waiting". B's changed files count as current work. Nothing starts on B |
  | A merged, no conflict | One more run of B, Linux only: B's change as one commit on top of `main`, same scans, PR opens. Its round tests the result |
  | A merged, conflict | Same run, PR opens in conflict, on top of A's merge commit, so it shows only B's change. B conflicts with that too: opens as B was built, GitHub may list A's or `main`'s files as well until the conflict is solved. From there the usual conflict rules |
  | That run fails before it opens the PR | Again after an hour, five runs at most, then by hand. Failed in job `open` after a clean merge: start that job again, as for any build |
  | B's idea stopped (`factory:parked` and the like), or A merged a day ago and B's PR still isn't open | B's files hold nobody back any more |
  | B's PR was closed | Usual rules: had its build, next one by hand, from scratch |
  | A closed unmerged, new PR from the same branch within an hour (#835 → #843: 4 s) | Nothing changes |
  | A closed unmerged for over an hour | B dropped: one comment on its idea, planned again, may start anew. Old branch stays, unused |
  | `factory:halt` on any issue or PR | No start, no opening by itself. `factory:halt` or `factory:rejected` on the idea itself: a start by hand stops too, now before the Mac |
  | GitHub gives B no Mac | Started again as before, base picked anew |

  The run that opens B's PR is a normal start: needs `MAC_BUILDER_STARTS` = `on` and an idea still ready (unedited, not parked), else by hand with the number.
  Clean merge = one commit on `main` instead of a merge commit: PR shows only B's change, long commit message never reaches `main`. Opened as B was built, it does.
  Why with `main` (decided by factory 2026-12-29, his wish of 12-28: decide on "what the state will be, not what it is right now"): #798 started on #855's
  commit, older than #851, which had merged 18 s before. Both change the log buttons: nine files in conflict after three hours of work. Same merge
  as in a fix run, `main` = the start's own commit: Mac and `push` repeat it without asking. `resume` reads that commit from the saved work (must be on
  `main`: a Mac wrote it), also after a `resume` before, and finds A by the base commit, also once A has merged. Replayed with #798's real commits (no Mac): both changes in the checkout, 6 s; a real conflict of #740: refused; nothing moved: #855's exact files.
  Scans and refused paths read B's change only; A was scanned when it was pushed. No waiting job, no new secret, no new permission.
- No concurrency group: there a newer waiting run pushes out an older one without a word. `start` and the Mac read GitHub's run list instead:
  of two in each other's way the one that started later stops and says why. A run waiting for a Mac counts (GitHub lists it as `queued`).
- Natural limit: 5 Mac jobs at once on GitHub's Free plan ([limits](https://docs.github.com/en/actions/reference/limits)). Jobs over it wait: 2026-12-19 to 12-21, 101 of 478 waited
  15 to 81 min with mostly 5 running, then ran. Builds and iPhone rounds share the five, first come first served: several long builds can hold up
  rounds, TestFlight and `main`'s full suite. No limit on running builds. New ones: next point.
- Finished work gets the next free Mac (decided by factory 2026-12-29; owner wants more throughput, little Mac time). GitHub drops a request without a
  Mac after 15 min. 2026-12-29, 7:40 to 11:40 PT: 12 of 15 builder requests got none, #868's unit tests (18 min, last step before merge) asked six times
  in 90 min, meanwhile two new builds got the two Macs that came free. One rule, `assignment.finishing`:

  | Waits for a Mac | Effect |
  |---|---|
  | Test round or fix round of an open PR, TestFlight upload, repair of a red `main` | Factory starts no first build, new (`select`) or again after a drop (`builder-restart`). Fix rounds, repairs and a run that only opens a PR start as before |
  | Same, dropped by GitHub under 30 min ago | Still waits: asked again within a pass. Longer = something else holds it |
  | Got its Mac, failed, cancelled, PR has a stop label, `needs:decision` or `factory:stalled`, fork, older version, Linux part not done | Doesn't count |
  | Over 3 h without a Mac, all tries in a row together, also as separate runs | Doesn't count: builds start again |
  | GitHub's lists unreadable | Nothing held back, as before |

  Running builds and requests already made stay. Dropped build held back: five tries still end it, its 24 h don't as long as it is held. Start by hand: never refused, run page names what it competes with. Board: "Waits: the next Mac goes to
  #868's tests". Main's full suite and nightly aren't finishing work.
  Replay with that day's real runs, 10:12 to 11:46 PT: all 11 requests of #803, #839 and #859 held back; #868's own fix round, asked four times from 7:42, never. First
  one held by 16 s: #868's tests asked 10:12:43, choice read 10:12:59. #868 alone in line when the Mac came free at 10:48. Not proven: that GitHub
  gives it to the only one waiting.
  Weak spot: a job that gets its Mac wakes nobody. Builds start with the controller's next pass (time to it, 2026-12-27 to 12-29: median 4 min, 75% within
  12, 90% within 34), at the latest when that job ends.
- Before building it runs that check and stops, naming the PR or idea and the files. Until its run ends, its open idea
  counts as current work for assignment, with or without app files. After the
  run its PR counts, once open. The idea's own open PR stops it too, parked or idle as well: merge or close that first. Exception: the
  builder's own open PR, see `start`.
  Closed idea = replay, never merged: no check for shared files, doesn't count as current work; never two runs for it either.
  Decided by factory ([#790](https://github.com/changelog-app/changelog/pull/790#issuecomment-8135160621)): job gains
  `issues: read`, `pull-requests: read` for that; still no write.
- Review ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/785#issuecomment-8132258441)): PR from `mac-builder/*` in this repository, never a fork → must-fix only for a real
  defect, a missing part of the idea, a data or privacy risk, a security problem; a changed
  screen needs its light and dark picture from the builder's own run (widget's edit screen: light). Rest = nit
  ([ADR 0015](0015-adversarial-review.md)). Still one independent review per PR, same tests, same merge rules.
  `ci_paths.built` decides (branch, repository, who opened it): a hand-pushed commit on such a branch gets the same list. Pushing there needs write access.
- PR the factory App opened from `mac-builder/*` in this repository = the owner's own
  ([owner 2026-12-28, from chat](https://github.com/changelog-app/changelog/pull/810#issuecomment-8147795490): the builder may open its
  own PRs with the App's existing key, limited to pull requests).
  [Decided by factory](https://github.com/changelog-app/changelog/pull/810#issuecomment-8147795945): same author, same rules (`owner_identity.author`) for
  authorization, review, holds, delivery, merge queue, overlap, red rounds, stall notes. Only a run he starts may open one. App PRs from other branches (model pins, privacy revert) keep their rules.
- Key: existing `COPILOT_GITHUB_TOKEN`. Owner checked its page on GitHub: only permission is
  Copilot Requests (read), no repositories. It can't change this repository: such a key must
  [belong to a personal account](https://docs.github.com/en/copilot/how-tos/copilot-cli/set-up-copilot-cli/authenticate-copilot-cli),
  a fine-grained key [reaches one owner's repositories only](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens),
  and an organization owns this one.
- `build` (`xcode-27`, 300 min, 3,000 credits): Copilot CLI on the base commit, no history, no
  remote, github.com blocked. Reads issue, bot plan, owner comments; nobody else's.
  Only `builder` builds and tests: one command at a time, the next one waits.
- Three steps ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/792#issuecomment-8142006865); plan
  [approved by owner](https://github.com/changelog-app/changelog/pull/792#issuecomment-8142182389), details
  [decided by factory](https://github.com/changelog-app/changelog/pull/792#issuecomment-8142007154)):
  1. First build starts at once; agent reads and writes meanwhile. Simulator boots after it.
  2. Iterate: `builder look` = steps to the spot in question in an app that stays open, pictures in light and dark. Own point below. Widget's edit
     screen: a look in Swift, light only, a switch there leaves the simulator light.
     Fail fast, counted per goal: another way to the same goal is the next attempt. Standard means can't do it, or third attempt failed → main
     point of the plan: `builder stuck`, report in the job summary, no workaround. Side detail: rest is built, `Missing:` line, so the PR says
     `Part of` and the idea stays open. What only tests need: 15 min, then the test checks less and the PR says so.
     Decided by factory 2027-01-02 because #986's build took almost 4 h: its bar worked after 42 min, then about two hours and more than ten
     approaches went into the hidden names of one button, and the bar was rebuilt in UIKit for them. Each approach had counted as a new problem.
  3. `builder done` needs lint, unit test classes the agent names and each screen test the idea adds, the widget boards too if a widget file changed, on the same code. App file changed, no such
     test (nobody sees the change) → one `look` with a picture, no step missed. Then the Mac is free. Agent is told to take every screen it visibly changes: the PR round
     takes none ([ADR 0025](0025-ui-test-budget.md)). Stops mistakes, not a hostile agent: it could write the marks itself.
- Builder runs no old screen test (Owner, 2026-12-29, from chat: "798 also spent a lot of time clicking around [...] any way to reduce this?"). Rule,
  price and numbers: [ADR 0025](0025-ui-test-budget.md). In code: `may_run`. New test (`added`) = in `QuickLogUITests/`, and neither the start commit
  has it nor, for a fix, `main` or the point where the branch left it. Names, not diffs: moves and edits by a fix stay its own. Does more than half of
  what a gone test did → renamed, old (closest pair of the 39 tests today: 0.31). No old test found → refused, not allowed. A new test or a look
  that calls an old one: refused too. Repair = names from the failed jobs' annotations (`assignment.failing`), no boards. Runs that started before keep the rules they started with.
- Only necessary tests, each once (owner 2026-12-28, from chat). `builder unit CLASS...`: classes for this change, every changed or
  new one among them, or `builder done` refuses. Rest: `ci-ios-test` runs all of `CoreAppTests` in each PR round that touches the
  app, before merge; the two widget drawing suites when what they draw changed (`ci_paths.LAYOUT`). Tests outside a class (three Core
  files) can't be named: `ci-core` runs them, no Mac. `unit` and `ui` lint first and stop if it fails.
  Compiler warning in `Packages/Core` → build fails, as in `ci-core` (2026-12-29, #900: unused `merge` result passed `unit`, cost a fix
  round). `Package.swift` makes warnings errors, but `CoreAppTests` compiles Core's tests without its settings. App warnings stay warnings.
  Edited UI test or tour → it has to compile: `ui` builds every test, else one full `builder build`. Widget boards get their own `ui`
  (2026-12-29): run [52456589792](https://github.com/changelog-app/changelog/actions/runs/52456589792) hit the limit in them, a stopped command keeps
  no pictures, so three passed tests ran again. Why: run
  [52320446090](https://github.com/changelog-app/changelog/actions/runs/52320446090) (69 min) ran all unit tests three times, 28 min
  without builds; its two changed classes take about a second. One lint error voided 18 min of passed tests.
- One pass, little Mac time (owner 2026-12-28, from chat). #823, #835 and #836 needed four fix rounds, each about 2 h with the wait for a Mac. So, details
  decided by factory: `Packages/Core` changed → `unit` adds every Core class, 65 s on the Mac (#835: a test nobody had named broke). `lint` runs each
  Python test that reads files a builder changes and passes on macOS; `builder done` wants it for the docs' last version too (#836: a ticked
  `docs/PRODUCT.md` item without its QA area, red only on Linux; that check went with [ADR 0018](0018-agent-qa.md)). Agent names pictures for every place that looks different (#823, #835: entry editor).
  No check for that in `builder done`: by the picture lists' `paths` it would have asked for 3 of 4 areas in #823 and 7 of 11 in #835; the review
  wanted one in each. An edit voids only the proofs that read the file: a UI test's `ui` (in a file of its own: only that test), a unit test's `unit`, texts, mockups and picture lists
  neither, `lint` always. A fix that only takes a picture needs no unit test. In #836 a new `minutes` value cost a second 14 min proof.
- Two PRs, each with a passed iPhone round, can break `main` together without a text conflict: merge queue has no Mac job. Its `ci-core` tests
  Core on the merged result; the TestFlight job compiles the app after each app merge; the rest (app unit tests, screens) shows in `main`'s full
  suite, every 12 h in drain mode, up to 18 h with Macs busy. Red opens a fix idea; a build may reach TestFlight before. No Mac time added.
- PR round is the proof for unit tests: agent can't touch it, tests the merge with `main`, last iPhone tests before `main`. Screens and pictures:
  the builder's own run alone (owner 2026-12-28, from chat; [ADR 0025](0025-ui-test-budget.md)). Review reads them from artifact `mac-builder` of the runs that pushed.
- One simulator, on for the whole run, app deleted before each test command. No automatic second try.
- A look stays open (Owner, 2026-12-29, from chat, on trying out: "why did it need to test it so much? seems excessive", "any way to reduce this?";
  details decided by factory). Before: each look compiled a throwaway UI test, started app and test, walked from the start. Run
  [52673486037](https://github.com/changelog-app/changelog/actions/runs/52673486037): 19 looks, 107 of 120 min; 9 missed on the way
  (control named differently, keyboard guessed wrong), 4 to 8 min each. Average look: 1 min build, 0.5 start, 3.4 walk.
  - One UI test (`.github/mac-builder/Look.swift`) runs until told to stop, does steps from a file: `launch`, `tap`, `type`, `picture` and more, all in
    `builder look help`. Miss → stops, says what is on the screen by name. App stays where it is, next call goes on.
  - Edit of the app, or another build in between → next look builds, begins with `launch`. Edit of tests or docs → doesn't. `launch` without a build deletes and installs the app: as new.
  - Ends by itself: before anything is built (7 GB, never two), after 30 min without steps, when a step hangs until the command's limit.
  - Own test target `BuilderLook`, only in the project `builder` generates (`project`), scheme `Changelog` doesn't know it. So a UI test the agent has half
    written stops no look (2 of 12 in run [52639396968](https://github.com/changelog-app/changelog/actions/runs/52639396968)), and a
    branch from before it works too. No CI job compiles it: SwiftLint reads it, Linux tests compare its steps with `mac_builder.STEPS`.
  - `builder look FILE.swift` = throwaway test as before, for what steps can't do. Builds each time.
  - Rejected for now: test stays open during a look's own build. Would save 30 to 45 s per edit; the build then has less of the 7 GB, not tried there.
- One agent step for the whole run, 300 min instead of 180 ([owner 2026-12-27, from chat](https://github.com/changelog-app/changelog/pull/792#issuecomment-8142182389)).
  Before: five slices of 30 min. Agent stops 280 min after setup starts, the rest is for the last upload. A CLI
  that stays after `builder done` or `builder stuck` is stopped after 60 s. Each slice started a new CLI; now one that hangs
  in the middle of its work stays until the limit: cancel the run, `resume`.
- Lost Mac: one small artifact a minute with load, memory, busiest processes, and patch and
  notes saved when the agent starts, then every 10 minutes: a lost Mac loses its log, commit statuses would need a write token.
  Logs and pictures follow at the end only, also of a cancelled run; a lost Mac loses them. `resume: <run ID>` continues
  from the newest save, same issue and base commit only. Cost: about 10 min of work, a few min setup, the wait for a Mac.
- Everything sent is public before the privacy scan. Mac holds public code, public issue text and
  synthetic data only; saved files are searched for the key first.
- `push` (Linux): only main's code runs, patch is data. Privacy scan, gitleaks, then branch
  `mac-builder/<issue>-<run>`. Workflow and factory files refused (`refused`); `builder lint` and `builder done` refuse
  them on the Mac already (#838: 110 min, all proofs passed, then refused for one line in `.github/`). A plan with one of them in
  backticks → `builder_files`, planned again (`planner.check_files`, same `refused`; #798's named two). Needed all the same → its line
  `By a person, in a separate pull request: …`. Repair of a red `main` may name one: `files` below, a person does it all. Build on top of a PR: no PR yet, see the table.
- `.github/workflows` changed on `main` during a build → `push` first lets git merge the result with the newest `main`: one commit on top of
  it, in a conflict fix the merge of both. GitHub refuses it otherwise: without `workflows` permission a push may bring a workflow file only as
  some branch has it now. No new permission. PR round tests the merged files. A fix without a merge changes no workflow on its branch → pushed as is.
  Build on top: same, its one commit then sits on the merge of the PR underneath with the newest `main`.
- Conflict there → pushed as built, same parents, only `.github/workflows` as `main` has it (decided by factory 2026-12-29). PR opens in conflict,
  usual rules from there: `repair.for_mac`, app source → fix round on a Mac, counts as one of two. Fix round in conflict again → same, next round.
  Run is green, so the review finds its pictures. Before: no push, result only in the artifact, nothing went on by itself (#798, 4.5 h, PR opened
  by hand). Until that round merges `main`, GitHub lists `main`'s workflow files in the PR too, and it may get the note for sensitive code; the
  round's version decides. Scans as before, on the builder's own change: the added files are `main`'s.
  - `merge` takes workflow files that equal a state of `main` since the branch's start as taken from there: changed on `main` again → no conflict.
    Else 52 of 190 replayed starts had one two hours later, and Copilot would have got the merge. A person's edit there still stops the builder.
  - Still no push: git would carry an edit into a file the builder never changes, without a conflict. GitHub would merge that by itself.
  - Tested with a run's own token on throwaway branches: an old commit of `main`, or one commit on top of it → refused
    ([run](https://github.com/changelog-app/changelog/actions/runs/52558074959)); #798's real result pushed this way → accepted
    ([run](https://github.com/changelog-app/changelog/actions/runs/52559864714)).
  - Weak spot: a workflow merges in the seconds between that look at `main` and the push → refused, start job `push` again.
- Goal (owner 2026-12-27, from chat): "everything can be done on the cloud, without this laptop". Starting the first build: by hand, or by itself, next point.
- Planned ideas that start by themselves (owner 2026-12-28, from chat): an open idea he filed starts on the Mac builder with his token once it
  is planned, has no open question and nothing stops it; oldest first. Repairs of a red `main` too, next point. Price he
  accepted: up to 5 h of a Mac and 3,000 credits per build before anyone looks. Off until the variable `MAC_BUILDER_STARTS` is `on`.
  - `factory:parked` means "waits on a concrete condition" again; before,
    his ideas carried it to keep Copilot away. It stops the first start by itself, not a build that began or its PR: there the PR's own labels count.
  - Chosen in `assignment.select`, evidence read again in `assign`: unedited idea and plan, one receipt for a decision, no
    `factory:parked`, `factory:rejected`, `needs:decision` or open design round, no open native `blocked_by` but the idea it can start on top of, never assigned to Copilot before. Also no
    `factory:halt` on any open issue or PR. Overlap by the rule above. A plan without an app source file waits
    only while other app work runs, as before.
  - One build by itself per idea. Known from GitHub's run list, every page since the idea was filed: any run on `main` that names it ends that,
    however it ended. Failed = `failure`; `builder stuck`, out of time or credits = `success` without a PR; cancelled by him = `cancelled`; PR closed
    = has a run too. Next start by hand. List unreadable or over GitHub's 1,000 → no start.
    Exceptions, decided by factory: a run its Linux job `start` refused (`failure`, job `build` skipped, first attempt), or the same check on the Mac,
    built nothing. It counts for an hour only: other work got in between, and without the hour a refusal nobody foresaw would start run after run.
    Same for a run GitHub never gave a Mac (`failure`, first attempt, job `build` without a runner; 2026-12-30, #885: lost, its restart refused, then
    never started again though nothing was built). Not once `builder-restart` has given up: its comment on the idea says by hand, and that holds.
    A build on top of a PR gets one more run: to open its own, or anew once dropped. Up to five if they built nothing.
  - `builder-restart` starts it: the one job that starts ideas. Lost builds go first, nothing starts after a fix round in the same pass.
    Right before: no halt, idea unchanged since `assign` read it (`updated_at`, and how many issues block it, which doesn't move that), no start of it in the
    last hour, run list unchanged. From then on it is like a build he started: lost Mac → started again; a halt, a closed or edited idea
    doesn't end it, cancelling the run does.
- Repairs of a red `main` (owner 2026-12-29, first point; details decided by factory). Idea the factory App filed because `main` is red → Mac
  builder. Same plan, start, overlap rule for `factory:unblocker`, fix rounds, scans and review as his ideas. One rule,
  `assignment.failing`, for the automatic choice, a start by hand, both looks of `brief` and each fix round. No Mac unless all of it holds:

  | Proof | Else |
  |---|---|
  | Author = factory App by account ID, title and body exactly what `canary.red_body` writes, never edited (GitHub's `lastEditedAt`). App is not on the list of trusted authors | `changed`. A copy by anyone else: ignored as before |
  | Idea ready by the rules for his (`eligible`): plan, no open question, no stop label, never with Copilot | `plan` |
  | Newest result of the failed job on `main` is red, nightly build and full suite looked up apart from pushes | `gone`: all its jobs green → controller closes it, names the run (below) |
  | That job ended as `failure` and names an error in an app or test file: annotation of a failed test, compiler error in its log. #757 = time limit → no. Lost Mac = no log (404), says nothing → no. Compiled since, then failed at signing → no | `unclear` |
  | Plan names no workflow, factory, signing or upload file | `files` |
  | Nothing merged since that run changed a file with an error or one the plan names | `moved`, until the job's next run |

  Starts from `main` only, never on top of an open PR: the proof is about `main`. A blocker → waits for its merge.
  Not started = stays open: one comment per reason on the idea (`builder-restart`), board says "Stopped, needs a look by hand". Person fixes it
  or closes it; no way around the rule by hand. Fix round of a repair: only an edit or a job that passed again stops it.
  Green again → `autonomy.close_green` closes it with one line that names the run (decided by factory 2026-12-31, #963): open, it kept the next red `main`
  from getting an idea. Only text the App wrote, never under `factory:halt`, nor with an open PR or a build under way.
  Weak spots: `moved` compares files, so a fix merged elsewhere that no newer run has tested yet still looks red. So the brief says: can't see why it
  fails → run the named test first; passes and no cause → `builder stuck`. Errors only Xcode 26.6 reports (nightly `build`) can't be
  reproduced on the builder's Mac. Compiler crash without an error line (#736's first run) → `unclear`. Brief has the error lines, because the Mac
  can't open GitHub; they come from `main`'s own run. Planner gets the same lines and the owner's comments from before the plan (2026-12-29:
  #857's plan named no cause, though line and cause were known; `upcoming.own`).
  Screen proof = exactly the tests that failed on `main`, all of them, `testQuickLogEditor` last; `builder done` asks for each ([ADR 0025](0025-ui-test-budget.md)).
- Text: agent writes title and description (`pull-request.md`); code puts `Fixes #N` on top, `Part of #N` if a line starts with
  `Missing` or an earlier part of the idea is merged. Text goes into one code block: GitHub resolves nothing there, so what checks and scans read is what people see. Fence is
  longer than any in the text; more than 9 backticks in a row are refused, because past 255 GitHub closes a fence from inside.
  Before, each review found a new way past, because Markdown shows other text than it holds
  ([#810](https://github.com/changelog-app/changelog/pull/810)). Plainer to read, on purpose. Refused all the same, for the factory's
  own code: issue, `@`, HTML comment; also characters nobody sees. `builder done` and `push` run the same check. Privacy scan and
  gitleaks read the words directly, not as a diff. Title = commit message too. No pictures in it, only their names.
- `push` hands title and text to `open` as a job output in hex pairs. Not base64: the runner masks every denylist line, also base64
  of its last letters, and drops an output that holds one.
- `open` (Linux; owner 2026-12-28, from chat): the builder opens its own PRs with the factory App's existing key, in this job only,
  token limited to pull requests: can't push code or merge. A PR from the run's own token would wait for a tap before its checks start
  ([GitHub](https://docs.github.com/en/actions/how-tos/write-workflows/choose-when-workflows-run/trigger-a-workflow)). Key never
  reaches a Mac or an agent. No PR for a replay (closed idea or `until`), an idea with `factory:halt` or
  `factory:rejected`, or one with an open PR from another run. One build per run: `push` or `open` started again end in the same commit and PR, and `push` stops if the branch
  has newer commits, or if it would now merge a newer `main`. The whole run started again after its branch or PR exists stops before it builds and names them;
  its PR still open → fix run, like a new start.
- `start` (Linux, read-only, about a minute): all checks before a Mac is asked for, again on the Mac. Only an issue number is needed.
  No `base` → newest `main`, or the PR it can stand on. Idea has an open PR from `mac-builder/<issue>-*` → this run fixes that one. Decided by factory
  (2026-12-28): no overlap check then, the PR counted as current work all along, whatever started next to it was checked against it (unless untouched for 24 h), and two open PRs could block each other's fix.
- Fix run: base = PR's exact version. Agent gets plan and decisions as before, plus must-fix list, failed checks with error lines, owner's
  comments on the PR, the PR's diff, title and text. Review counts only from the bot's account, for exactly this version, with the
  route job's receipt; comments only from the owner. Same `builder done`, scans, refused paths. New commit on the same branch, refused
  if the branch moved or is gone. `open` updates title and text if the fix changed them and nobody edited them since the run read them, then closes and
  reopens the PR as the App (`Part of` stays `Part of`): a push from the run's own token starts no checks without a tap. Stopped in between: run that job again, it reopens.
  Labels and state are read again right before the push and before closing: stopped meanwhile → no push, no reopening. The builder's
  commit is dated to when its Mac began to read: comments after its newest one count as new, whoever pushed since.
  Refused on Linux: review still running, Copilot at work, `factory:halt` or `factory:rejected`, `factory:parked` on the PR, idea closed, nothing to fix,
  a conflict in files the builder may not change, a conflict in docs or scripts only: no Mac for that, comment `@copilot merge main into
  this branch and resolve the conflicts`. Not solved: PR without open findings may merge while a run answers a comment on it; push is then refused.
- Fix run gives up (decided by factory 2026-12-29, #892: `ci-core` red from a compile error only Linux reports, brief said "no error line"; the one
  must-fix was wrong; `builder stuck` after 27 Mac minutes, reason only in the run, PR lay still):
  - Failed check without an annotation that names a file → brief gets its first compiler errors from the job's log (`path:line:column`, each once, max 20),
    else the last 20 lines of the step that failed (`assignment.unnoted`). One list item per line, marked as data.
  - Linux-only error stays with the Mac: it fixes the named lines blind, next `ci-core` proves it. Not to Copilot: it only draws designs and merges
    `main` (choice above), and nothing tells a Linux-only error apart by itself.
  - Ended without a new version (stuck, out of time or credits) → job `say` (Linux) puts the reason on the PR as the factory's bot
    (`factory-builder-stuck:v1:<head>`). Privacy or secret hit: comment says only `privacy check failed`.
    First build too (2026-12-31, #938: out of credits after 3 h, idea showed nothing): same comment on the idea, once per run
    (`factory-builder-ended:v1:<run>`), plus `base` and `resume` to go on by hand. Nothing starts by itself. Not for a replay, a closed or halted idea.
  - Out of credits = 90% used. From there the CLI gives the agent no tools: run 53055683677 went on for 39 empty turns, then said "ran out of time".
  - `builder stuck --wrong WHY` = review wrong in all it asks for. Comment links that review, so it is the author's reply (`review.answered`), same rule as
    in the third round. Nothing red, no conflict → next review of the same version reads it, once per verdict, inside the usual limits (three verdicts,
    then the last review). Nobody could judge it, twice → not admitted.
  - Everything else → `Held:` on the controller's next pass, with a link to the reason.
- Fix of a sensitive PR's first must-fix: second review asked right after the reopening, `ci-core` may still run, nothing may be red.
  Decided by factory (2026-12-28) because the Mac already compiled, linted and tested it, and the end of `ci-core` wakes no controller: #823's iPhone
  round waited 10 min for a request, then queued for two Macs without a verdict. Same three verdicts, clean one on the final version, green CI before the merge.
- Conflict with `main` in a fix run: `start` names main's commit. Mac and `push` each let git merge it (`merge-tree`, same input, same
  files); agent gets the result with markers and git's list, solves it, patch applies to it. `builder done` and `push` refuse leftover
  markers. Scans and refused paths see only what the run adds; main's part was scanned on main. `start` refuses a merge in which git
  itself changes a workflow or factory file (`main` moved a file the PR had edited). `push` commits the scanned files as a
  merge of both. Hand-solved merge = changed version: reviewed and tested again by the usual rules. No conflict → `main` isn't merged, the PR
  round tests the merge anyway. Tried on #780's real conflict (2026-12-28, no Mac): same two files, 16 s.
- Fix rounds that start by themselves (owner 2026-12-28, from chat): allowed after a must-fix, a failed check or a conflict, at most two
  per PR, never under `factory:halt` or `factory:parked`, started with his token. Off until one round started by hand has worked:
  only repository variable `MAC_BUILDER_FIXES` = `on` turns it on. Controller job `repair` starts it on CI ends, review ends and sweeps, once per
  version, next to other builder runs but never one of its own idea, not during a review or `ci-core`, not for a failure held as infra, flake or main's own. Bot note on the PR first, then the start: a failed
  start costs a round and the PR says so, also one GitHub didn't confirm in time. An edited note still counts. Someone pushes between note and start → that run fixes the newer version,
  which may get the second round too; never more than two. `start` checks everything again. `factory:parked` on the idea only stops a first
  start by itself and doesn't count here; on the PR it does, like every other stop label. `factory:halt` counts wherever it sits, on any open issue or PR,
  as for all work the factory starts itself. A build he starts by hand only looks at its own idea and PR.
  Decided by factory (2026-12-28): conflict alone → existing `@copilot` merge request instead, counted as a round. No Mac for it, the PR's
  round runs the merge's unit tests, `main`'s full suite its screens. Since 2026-12-29 only for conflicts outside app source (`assignment.SOURCE`); in
  app source the Mac builder solves it, because someone has to run the app. `repair.for_mac` lets git merge both to know. All 105 conflict requests to
  2026-12-26 replayed (no builder PR had one yet): 51 in app source. First iPhone round after Copilot's merge red in 24 of 48, tests or pictures only: 11 of
  37; median to green 253 and 174 min. In 7 of the 24 only screens failed, which a builder's PR no longer runs. No proof that the merge
  caused each: elsewhere it was 6 of 11. Copilot's merge took 3 min (median), a fix run 30 to 70. After two rounds the PR waits for a person and says so (`Held:`).
- No Mac at all: GitHub sometimes drops the job after 15 min before any step ("not acquired by Runner"; 2 of 4 starts in the night to
  2026-12-28). Owner 2026-12-28, from chat: the factory may start a build of his again then, with his token, at most five times per run,
  within 24 h of his start, never under `factory:halt`, not a fix round. Controller job `builder-restart`, on the end of a builder run and later wakes.
  Told apart by GitHub's own words: first attempt, run `failure`, only job `build` missing, no runner, no step, "not acquired" as its only
  note. One he cancelled says so: never started again, nor what it had replaced. New start, not a re-run: a re-run keeps its old
  commit, a new one takes the newest `main` or the PR's version and checks overlap again. Only runs titled `newest version` (the number
  was all he typed): nobody can read `base`, `until` or `resume` back, such a run he re-runs himself. A lost fix round counts as his start
  too: same token, nobody can tell them apart. Next to other builder runs, never one of the same idea, nor while any open issue or PR has
  `factory:halt`. `start` checks overlap again; refused there → this job doesn't start it again, a planned idea may an hour later (above).
  A start he added while the first still waited for its Mac only stopped (one run per idea) and doesn't end the count. Counted from GitHub's run list:
  read again right before a start, and the job ends only once the new run is in it. Five used up or a day over: one comment on the idea,
  never on its PR (owner 2026-12-28, from chat): how many tries since when, how to start by hand. Job gets `issues: write` for that, with
  GitHub's own token; his token only starts builds. Hidden marker in the comment names the newest lost run and ends the count: what he
  starts later is a new start, with five more and a comment of its own. Not the first lost run: that one drops out of the two-day
  list, then the comment would come again. One start per controller pass, fix rounds, this and planned ideas together: GitHub lists a new run a little late.
- Plan made before its blockers landed (owner 2026-12-28, from chat: plan every idea right away): lists under `Assumes` what it counts on. Agent
  checks that first, adapts to small differences. Wrong in a way that changes what people see or the approach → `builder stuck` at once.
  New plan then: close as not planned + `shelved`, reopen ([ADR 0013](0013-factory-watchdog.md)); merged design stays in `docs/design/`, next build by
  hand. Not by itself: a first build's reason sits in the run's summary only, no job here writes to the idea.
- Invariants pin jobs, secrets, permissions, owner check.
- First use: replays of #722 and #691 from their old base. Never merged.

## Evidence, first six runs (2026-12-27)
609 agent minutes on Macs. Agent alone: 58. #775: 89 min. #770: 405 min in three runs.

| Dropped | Cost | Why safe |
|---|---|---|
| Own test round (`round`) | 209 min with builds | 3 finished, 4 cut short; no test failed in any. PR round runs the same tests |
| Tests before the agent starts (`warmup`) | 82 min | No builder Mac lost. The silent one at load 500 (run 52067742840) was another experiment; builder runs peaked at 466 to 739 and finished |
| Simulator wiped and restarted per command | 5.6 min before each of 26 test runs, incremental build included | App deleted before each test command, its data with it. Simulator settings such as light or dark stay |
| Second try of a failed test | 22 min | Failed again every time |
| Widget drawing suites | 60% of unit test time | PR round runs them when what they draw changed |

180 min cut off two runs shortly before the end: now 300. Not a target.

## Scripted run on a GitHub Mac (2026-12-28)
Run [52251252507](https://github.com/changelog-app/changelog/actions/runs/52251252507): real `prepare` and `builder` commands, a script played the agent, no key. Reached `builder done`.
No thinking time in it. It ran the version from [#792](https://github.com/changelog-app/changelog/pull/792); commands timed below are the same.

| Step | Minutes | Before |
|---|---|---|
| Until the agent can start | 1.2 | 11 to 28 |
| First look, with the first build and the simulator's first start | 10.7 | - |
| Second look: Mac hardly answered for 5 min | 5.8 | - |
| Later looks after an app edit | 2.4, 2.5 | 14 to 26 for the area |
| Look without an edit | 1.6 | - |
| Unit tests | 6.1 | 10 to 16 |
| Screen test `testTimeline`, a long one | 13.7 | 8 to 14 |
| Lint | 1.5 | 0.6 to 2.2 |
| Whole job | 45.8 | |

- Rebuilding next to the running simulator works on 7 GB: at least 1.6 GB free, no swap, load up to 573.
- Tests themselves run no faster: load stays at 150 to 390. Saved: restarts, repeats, tests nobody needed.
- Not proven: the long agent step itself (the script took its place; the longest one so far was a 30-minute slice), time and result
  of a real idea with the agent. The owner's next small one shows it.

## Open look on GitHub Macs (2026-12-30)
Runs [52703625977](https://github.com/changelog-app/changelog/actions/runs/52703625977) and
[52713541874](https://github.com/changelog-app/changelog/actions/runs/52713541874): real `prepare` and `builder` commands, a script played the agent and
walked to the spots of the 19 looks above. First one reached `builder done`.

| Step | Seconds | Before |
|---|---|---|
| Missed step, with the list of the screen | 6, 7, 9 | 4 to 8 min |
| Goes on from there, 3 to 7 steps, pictures in light and dark | 24, 30, 30 | in the same 4 to 8 min |
| Another spot, no edit | 42 (6 steps), 89 (15 steps) | 117 (4 steps, same Mac) |
| After an edit, 5 steps | 128, 177 | 206 (4 steps, same Mac) |
| No edit, but `builder ui`, `unit` or a Swift look before | 74 | 117 |

- After an edit: build 54 and 85 s, start and launch 47 and 70 s, steps 4 to 5 s each.
- First half hour after the simulator's first start: load 200 to 750, looks after an edit 4.5 min, one `launch` gave up after 5.5 min: app kept its
  main thread busy, XCTest never got through. An agent still writes code then.
- With a look open: 1.5 GB or more free, once 1.0 while the simulator still started its own apps. Unit and UI tests right after it passed.
- Expected for a build like run 52673486037: about 55 to 65 min of looks instead of 107. 12 of its 19 looks followed an edit and still build; the 9 misses
  and the ways walked again (27 min) go. Not proven yet with a real agent.

## Consequences
No key created. App key: one more job, see `open`. Worst cases: Copilot spend, wrong writes to pull requests, what a stolen App key can
do ([threat model](../THREAT-MODEL.md)). Pilot
ends with a report; keep, change or delete this workflow then.
