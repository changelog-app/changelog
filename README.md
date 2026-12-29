# Changelog

Changelog is an iPhone app for logging a baby's feeds, diapers, pumping and growth, built for one hand in a dark room at 3 a.m. Today answers the two questions that come up most: when was the last feed, and when is the next one likely. Logging a bottle or a diaper takes a tap or two.

AI agents, mostly GitHub Copilot, write the code through an automated "factory" in this repository, and the owner makes the product calls. The app needs iOS 27 and is in internal TestFlight testing; it isn't on the App Store.

<table>
  <tr>
    <td align="center"><img src="docs/readme/today.jpg" width="180" alt="Today with the last feed, the last diaper, the next feed estimate and the log buttons"><br><sub>Today</sub></td>
    <td align="center"><img src="docs/readme/today-night.jpg" width="180" alt="Earlier version of Today with the last feed and the next feed estimate"><br><sub>Today (retired night palette)</sub></td>
    <td align="center"><img src="docs/readme/log-sheet.jpg" width="180" alt="Nursing sheet with side choice and a start time stepper"><br><sub>Logging a feed</sub></td>
    <td align="center"><img src="docs/readme/timeline.jpg" width="180" alt="Today scrolled down, with a day line and the day's entries"><br><sub>Today, further down</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/readme/log-picker.jpg" width="180" alt="Log picker with bottle, diaper, nursing, pump, growth and note"><br><sub>Log picker</sub></td>
    <td align="center"><img src="docs/readme/trends.jpg" width="180" alt="Trends with a week of bottle volume in columns and the matching entries"><br><sub>Trends</sub></td>
    <td align="center"><img src="docs/readme/widget.jpg" width="180" alt="Medium Care times widget on the Home Screen"><br><sub>Care times widget</sub></td>
    <td align="center"><img src="docs/readme/lock-screen.jpg" width="180" alt="Feeding timer Live Activity on the Lock Screen"><br><sub>Lock Screen timer</sub></td>
  </tr>
</table>

<sub>Screenshots come from CI runs on a simulator with made-up entries.</sub>

## What works today

- Today opens with a running timer or the last feed, the last diaper, the log buttons and an estimate of the next feed from an interval you set. The estimate is labeled as one and never raises an alarm.
- Log bottles (breast milk or formula, in mL or fl oz), wet, dirty or mixed diapers, nursing with a side and mid-feed switching, and pumping. The + button opens one picker for all six kinds of entry, growth and notes included. The bottle, diaper, nursing and pump sheets start at Now and step back five minutes at a time when you're logging late.
- Scroll down in Today for each day's entries under a day line. You can edit any entry. Swipe one left to delete it, or delete it from the editor, which asks first. Both can be undone.
- Trends charts feeding, diapers, pumping and growth by week or month, with the matching entries below. Tap a day to see only its entries. Growth covers weight, length and head size, in metric or imperial units.
- Two Home Screen widgets. Care times shows feed and diaper times in three sizes, with an opt-in Lock Screen version. Quick log repeats your last bottle, logs a mixed diaper, and starts and stops nursing, and opens the pump sheet. For separate Wet and Dirty buttons, edit the widget.
- A running nursing timer appears on the Lock Screen and in the Dynamic Island. So far that's been checked in the simulator only.
- Siri can log a bottle, a diaper or a pump, start and stop nursing, and say when the last feed was. Running these on a locked phone hasn't been checked on a device yet.
- If your iPhone uses Light Mode, Changelog switches to dark colors at 10 PM local time and back to light at 6 AM. If your iPhone uses Dark Mode, Changelog stays dark.
- Settings has the feed interval, units, your account and caregivers. You can import history from a Huckleberry CSV export and back up or restore the whole log as JSON.

- Two caregivers can share one log. Sharing is optional and stays off on each iPhone until someone creates or joins a log there, with Sign in with Apple and a QR code scanned in person. Finished entries, notes included, are then stored on the project's Supabase server, where everyone in that log can read them. Each phone keeps its own full copy. A running timer stays on the phone that started it.

Still in progress:

- Trying the shared log on two real iPhones, including how soon the other phone's widgets update.

The [MVP checklist](docs/PRODUCT.md#mvp-checklist) tracks the rest.

## How the factory works

The factory is a set of GitHub Actions workflows and AI agents. The owner files ideas and answers product questions. Agents plan, write, review and test the code, and every change lands through a pull request.

```mermaid
flowchart TD
    Idea[Idea form] --> Plan[Plan<br>Claude Opus]
    Plan <--> PlanCritic[Plan critic<br>GPT Astra]
    Plan -- owner call --> Decide[Owner answers<br>on the idea]
    Decide --> Build
    Plan --> Build[Mac builder<br>Claude Opus]
    Build --> CI[CI: ci-core and<br>iPhone test shards]
    Build --> Critic[Build critic<br>Claude Sonnet]
    CI -- red --> Fix[Fix round<br>or diagnosis]
    Critic -- must fix --> Fix
    Fix --> Build
    CI -- green --> Queue[Merge queue to main]
    Critic -- no must-fix --> Queue
    Queue --> TestFlight[TestFlight build]
    Queue -- supabase changes --> Supabase[Supabase deploy]
```

1. An idea starts as an issue from the [Idea form](https://github.com/changelog-app/changelog/issues/new?template=idea.yml). The planner (Claude Opus) posts a plan on it after a model from another family (GPT Astra) critiques the draft.
2. The planner makes most choices itself, design included, and cites the product doc, design spec or decision record behind each one. It asks the owner only about money, privacy or where people's data lives, health wording, losing people's data, weaker tests, undoing an earlier owner decision, or a new product direction. The question appears as a comment on the idea: a few lines of context, the options with their tradeoffs, and a recommendation. The owner replies there with a letter, `ok` or their own words, and the factory records the answer beside it.
3. The Mac builder, a Copilot agent running Claude Opus on a GitHub-hosted Mac, builds and tests the plan and opens a pull request. Copilot's cloud agent only draws designs, merges `main` into a pull request with a simple conflict and reviews major dependency updates. [Owner setup](docs/OWNER-SETUP.md#which-models-do-the-work) explains how the models are picked and updated.
4. `ci-core` runs on Linux: Core tests, lint, factory tests, database tests, a secret scan and a commit identity check. When app code changes, iPhone simulator shards run the UI tests and capture screenshots. A build critic (Claude Sonnet) reviews the diff and screenshots at the same time.
5. A red check or a must-fix review sends the pull request back to the Mac builder, at most twice. After a second red round, a diagnosis agent reads the failure logs and posts what to fix. If no fix round is left, the pull request says so and waits for a person.
6. Green pull requests go through GitHub's merge queue into `main`. Each push to `main` uploads an internal TestFlight build, and changes under `supabase/` deploy the backend.

A privacy scan also checks every push to `main`. A hit opens a pull request that restores the previous version, held with `factory:halt` until the owner reviews it.

The factory doesn't run on its own yet. The owner still answers the questions that need him, and stuck work still needs someone to step in most days. Real ideas show whether it's working: a stalled one gets a note, and a red `main` opens a fix idea. Between December 14 and 19, 2026 (UTC), 201 pull requests merged, about 33 a day. Copilot's cloud agent wrote 65 of them; most of the rest were factory and CI changes.

[Open pull requests](https://github.com/changelog-app/changelog/pulls) show what's being built now. The [architecture doc](docs/ARCHITECTURE.md#how-the-factory-works) has the full rules.

## Propose an idea

Use the [Idea form](https://github.com/changelog-app/changelog/issues/new?template=idea.yml) for ideas and bugs. For a bug, put what happens and how to reproduce it under Problem. You don't need to add labels. The factory plans ideas from allowlisted accounts on its own; other ideas wait for the owner.

When the factory needs you, it posts the question on the idea or pull request in question and adds the red `needs:decision` label, without mentioning you. If nobody has answered a day later, it mentions you there once. Reply there, or react to its comment. [Everything waiting on you](https://github.com/changelog-app/changelog/issues?q=is%3Aopen+label%3Aneeds%3Adecision) is one filter away. Ideas you've shelved for now are closed as not planned and labeled `shelved`; they're in [the shelf](https://github.com/changelog-app/changelog/issues?q=is%3Aissue+is%3Aclosed+label%3Ashelved). Reopen one and the factory plans it again from scratch.

To try the app, install it from TestFlight. The [setup steps](docs/OWNER-SETUP.md#install-changelog-with-testflight) cover the one-time App Store Connect work.

- `factory:parked` means the work is deferred. It can resume if its recorded condition is met.
- `factory:halt` stops automation where the label applies until the owner clears it.

## Repository map

- [`App/`](App/): SwiftUI app.
- [`Widgets/`](Widgets/), [`Shared/`](Shared/): widgets, Live Activity and the code they share with the app.
- [`Packages/Core/`](Packages/Core/): Swift domain package with no dependencies.
- [`supabase/`](supabase/): database migrations and Edge Functions for caregiver sync.
- [`scripts/factory/`](scripts/factory/) and [`.github/`](.github/): factory automation, workflows and model pins.
- [`docs/`](docs/): [product](docs/PRODUCT.md), [architecture](docs/ARCHITECTURE.md), [threat model](docs/THREAT-MODEL.md), [design](docs/design/pebble-spec.md) and [decision records](docs/decisions/).

This repository is public. Use synthetic data only, including in issues, screenshots and test fixtures.
