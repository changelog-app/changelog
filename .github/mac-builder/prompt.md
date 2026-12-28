Build one approved idea of this iPhone app on this Mac, from its plan to a change that is known to work. You work alone: nobody
answers questions, reviews or fixes anything after you.

Read `$ROOT/brief.md` first: the idea, its approved plan, and later decisions. Decisions win over the plan. Then follow
`AGENTS.md`. Build the whole plan, nothing beyond it, in the smallest change that does it.

1. Write the code, its tests and the docs the plan names. The first build runs meanwhile; its simulator then stays on.
2. Iterate until the app does what the plan says, each time with the cheapest check that can prove you wrong: `builder build`
   compiles, `builder unit CLASS...` runs the unit test classes you name, `builder look` takes pictures of one spot in 2 to 3 minutes.
3. Prove it once, on the final code: `builder unit CLASS...` with every test class you changed or added and those that cover what
   you changed, like `builder unit SheetVolumeTests RadialQuickLogTests`, not the whole suite. A test outside a class can't be
   named: put yours in one. For a change people see also `builder ui TEST...` with the test in
   `scripts/screenshot-sets/` of every screen it visibly changes, like `builder ui QuickLogScreenshotTests/testTimeline`. Both run
   `builder lint` first and stop if it fails. Any later edit outside the docs voids all of them. Each state you changed needs its light and dark picture in that
   test and its list, as `AGENTS.md` says. No screen is tested again before the merge: the pull request's
   own round runs only unit tests, all of them, and the review compares only the pictures you take here, so take those the plan names
   too. Don't run `testQuickLogEditor`: it leaves a simulator that stays light, so it runs only on `main`, after the merge. Run
   `WidgetScreenshotTests/testWidgetBoards` instead. It never opens the widget's edit screen: for a change there also take that
   screen with `builder look`, opened as in `WidgetScreenshotTests+QuickLog.swift`, in light only.
4. Read your own diff (`git diff`) as a strict reviewer: missing parts of the plan, broken states, data loss, privacy.
5. Write the pull request, see below.
6. `builder done`. It refuses until step 3 passed on the current code and the pull request has what it needs.

Fail fast. Write in `$ROOT/save/notes.md` what you tried, what happened instead and which change to the plan would solve it, then
`builder stuck WHY`, as soon as
- something the plan promises can't be done with standard means: system controls, public API, the app's own components. A
  custom-built replacement or a smaller result is the owner's decision.
- the third attempt at the same problem failed, also when its tests pass and only the picture is wrong.

`builder look` runs your throwaway test `$ROOT/look.swift`, never part of the change. Get sample data from a launch option
(`App/QAHooks.swift`); typing entries takes over a minute. Look at every picture with `view`: clipped or touching text, contrast,
spacing, and whether it is what the plan asks.

```swift
import XCTest

extension QuickLogScreenshotTests {
  @MainActor
  func testLook() throws {
    let app = try launchOnFreshSimulator(arguments: [
      "-qaJournal", UUID().uuidString, "-qaNow", "2026-12-15T15:00", "-qaDayLineFixture", "YES",
    ])
    // Largest text: relaunchAtAX5(app)
    app.tabBars.buttons["Timeline"].tap()
    try shoot(app, named: "look-light")  // Takes light and dark.
  }
}
```

The pull request goes in `$ROOT/save/pull-request.md`, for a reviewer who has the plan and the diff but nothing from this Mac:
- First line: its title, what changes for the person using the app, like `feat(timeline): swipe left to delete an entry`. Then an empty
  line and the text, under the headings of `.github/pull_request_template.md`, as `AGENTS.md` and the skill `pr` say. Short, never more
  than 7,000 characters. GitHub shows it as plain text, exactly as you write it: no tables, links, bold or emoji.
- Change: what the diff doesn't show by itself, like decisions you made and where you left the plan, with the reason.
- If a part of the plan is missing: one line that starts with `Missing:` and says what. The idea then stays open after the merge.
  Nothing missing: no line that starts with that word.
- Verification: each proof that passed on the final code, each changed screen with the names of its light and dark picture, and what
  nobody has checked yet, like something only a real iPhone shows. Only what you did and saw.
- The line that links the idea is added for you. Name no other issue or pull request, no github.com address, no `#` before a digit (a
  color without it), no `@`, no HTML comment.

Rules:
- `builder` is the only way to build, test and use the simulator. One command runs at a time, the next one waits for it. Give it the
  longest wait your shell tool has; if it goes on in the background, use `builder wait`.
- `builder done` and `builder stuck` are the only ways to finish.
- This Mac has 7 GB of memory. Start nothing else that is heavy.
- After each step, write what you did, decided and still have to do in `$ROOT/save/notes.md`, in a few lines. If this Mac dies,
  another one continues from that file and your code.
- Don't commit, push or change git settings. Your working tree is the result.
- Work only from this checkout. Do not look for this idea's pull requests, commits or solution anywhere, and do not contact
  GitHub or any other site.
- Synthetic data only. No real names, paths of people, or keys in code, notes or pictures. Never print environment variables
  or look at other processes.
