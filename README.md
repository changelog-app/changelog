# Changelog

Changelog is an iPhone app for logging a baby's feeds, diapers, pumping and growth, built for one hand in a dark room at 3 a.m. Open it and you see when the last feed was and when the next one is likely.

AI agents plan, write, test and review the app. The owner says what it should do and makes the product calls. It needs iOS 27 and is in internal TestFlight testing, so it isn't on the App Store.

<table>
  <tr>
    <td align="center" width="25%"><img src="docs/readme/today.jpg" width="190" alt="Today with the last feed, the last diaper, the next feed estimate and four log buttons"><br><sub>Today</sub></td>
    <td align="center" width="25%"><img src="docs/readme/history.jpg" width="190" alt="Today scrolled down to this morning's feeds, diapers and pumping, in dark colors"><br><sub>Scrolled down</sub></td>
    <td align="center" width="25%"><img src="docs/readme/bottle.jpg" width="190" alt="Bottle drawer with milk type, amount and time"><br><sub>Tap: a drawer</sub></td>
    <td align="center" width="25%"><img src="docs/readme/ring.jpg" width="190" alt="Ring around the Pump button with amounts inside and times outside"><br><sub>Hold: a ring</sub></td>
  </tr>
</table>

<sub>Made-up entries. The app's own tests took these pictures on GitHub's Macs.</sub>

## What the app does

- Today shows the last feed, the last diaper, the next feed estimate and the log buttons. Scroll down for earlier entries.
- Tap a log button and a drawer opens, already set to now. Or hold the button, slide along the ring and let go. Right after saving you can undo or edit. Growth and notes are under the + button.
- The estimate learns from recent feeds. You can set a fixed interval instead or turn it off. It never sounds an alarm.
- Trends charts feeding, diapers, pumping and growth by week or month.
- Widgets show the latest times and log with a tap. A running nursing timer appears on the Lock Screen. Siri can log too.
- Two caregivers can share one log. Sharing is off until you set it up; then finished entries are also stored on the project's server.
- You can import a Huckleberry export and back up or restore the whole log.

Not checked on a real iPhone yet: Siri while the phone is locked, and sharing between two different Apple Accounts.

## How it's built

An idea goes in as a GitHub issue, and agents take it from there to a new version of the app.

```mermaid
flowchart TD
    subgraph S1["1. Idea to plan"]
        direction LR
        Idea --> Plan[Agent<br>plans it] --> Critic[Second model<br>checks the plan] -. big question .-> Owner[Owner<br>decides]
    end
    subgraph S2["2. Plan to build"]
        direction LR
        Build[Agent builds<br>it on a Mac] --> Test[Tests and<br>pictures] --> PR[Pull<br>request]
    end
    subgraph S3["3. Review to merge"]
        direction LR
        Review[Another model<br>reviews it] --> Main[Merge<br>to main] --> TestFlight
        Main --> Suite[Full<br>iPhone tests] -. broken .-> Repair[New idea]
    end
    S1 --> S2
    S2 <-- fixes go back --> S3
```

1. Claude Opus writes a plan as soon as the owner files an idea. Unless the idea is small, a GPT model critiques it first. The owner gets only the big questions, such as privacy, money or health wording. If a screen needs a new look, Copilot's cloud agent draws it before the plan is written.
2. One agent on a GitHub-hosted Mac writes the code, tests it and takes pictures of the screens it changed. Several ideas can be built at once, even on top of a pull request that's still open.
3. Claude Sonnet reviews the pull request, and what it says must be fixed goes back to the Mac. Lint and unit tests have to pass before the merge. The full iPhone suite runs on `main` about every 12 hours when the app has changed. If a test breaks there, the factory files that as an idea and [repairs it](https://github.com/changelog-app/changelog/pull/863) the same way.

The [drawer for logging growth](https://github.com/changelog-app/changelog/issues/838) took just under eight hours from idea to [merge](https://github.com/changelog-app/changelog/pull/855). Others get stuck: after two failed fixes, a pull request waits for a person. The [architecture doc](docs/ARCHITECTURE.md#how-the-factory-works) has the full rules.

## Propose an idea

Use the [idea form](https://github.com/changelog-app/changelog/issues/new?template=idea.yml) for ideas and bugs. For a bug, say what happens and how to reproduce it. Everything here is public, so leave out personal details and real log entries. Your idea waits until the owner picks it up.

## Look around

- [`App/`](App/), [`Widgets/`](Widgets/) and [`Packages/Core/`](Packages/Core/): the app, its widgets and the logic underneath, in Swift.
- [`supabase/`](supabase/): the server for shared logs.
- [`scripts/factory/`](scripts/factory/) and [`.github/`](.github/): the agents' workflows and rules.
- [Product](docs/PRODUCT.md), [design](docs/design/pebble-spec.md), [threat model](docs/THREAT-MODEL.md) and [decision records](docs/decisions/).

To run it in the simulator, you need Xcode 27 and [XcodeGen](https://github.com/yonaskolb/XcodeGen). Run `xcodegen generate`, then open `Changelog.xcodeproj`.
