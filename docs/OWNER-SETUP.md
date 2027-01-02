# Owner setup checklist

The repository is public. Use synthetic inputs only, and never put personal
data, credentials or denylist contents in repository content, logs or chat.

## Settings and tokens

Issue #7 records the first successful assignment, so nobody should ask you
for the assignment token again. Use these steps to check settings and to
rotate tokens.

1. With an account that can read repository settings, run
   `bash scripts/repo-settings/verify.sh`; it changes nothing. In
   **Settings > Environments**, check that `factory`, `factory-assign`,
   `factory-write` and `testflight` allow only the `main` branch, with no
   tag rules.
   Investigate any failure. Repository-level secrets aren't allowed.
2. In **Settings > Copilot > Copilot in the cloud**, check that the firewall
   is on and allows no extra hosts beyond what builds need, and that agents
   can't reach environment secrets or private inputs. You turned off
   workflow-run approval on 2026-12-11.
3. Keep `GH_AW_AGENT_TOKEN` in `factory-assign` only, never in `factory`.
   The planner reads `COPILOT_GITHUB_TOKEN` from `factory`. Your decision on
   2026-12-13 removed the isolation canary workflow.
4. To make the inference token, open
   [fine-grained personal access tokens](https://github.com/settings/personal-access-tokens)
   on your phone and select **Generate new token**. Pick your account and
   only `changelog`. Under **Account permissions**, set **Copilot Requests**
   to **Read-only** and grant no repository permissions. Choose an
   expiration, then generate and copy the token.
5. Open **Settings > Environments > factory > Environment secrets** and
   replace `COPILOT_GITHUB_TOKEN` with it. Don't use repository secrets, and
   never paste the token into chat or an issue.
6. The planner runs while the Actions variable `FACTORY_PLANNER_ENABLED` is
   `true`. `FACTORY_OWNER_LOGIN` names the owner (default `kivarsha`), and
   only that login may submit ideas unless `FACTORY_ALLOWED_AUTHORS` is set.
   Confirm that a synthetic decision reaches your phone as a notification.
7. Make the assignment token with **Only select repositories** and
   `changelog`. Set **Actions**, **Contents**, **Issues** and **Pull
   requests** to **Read and write**; **Metadata** becomes **Read-only** by
   itself. Give it a 30-day expiry and replace `GH_AW_AGENT_TOKEN` in
   `factory-assign`. Note both tokens' expiry dates privately and renew them
   in time.
8. `FACTORY_ASSIGN_ENABLED=true` turns on automatic starts, design rounds
   and repairs, which use the same token. The [Mac builder](#start-the-mac-builder)
   makes all app changes. An issue labeled `factory:unblocker` goes to the
   front of the queue. To hold an issue back, mark it as blocked by another
   issue with GitHub's native dependencies.
9. Check that **Enable automations** is available for Agent Merge and that
   it can fix failed CI on a same-repository PR. Agent Merge doesn't merge
   PRs. Before you rely on agent commits, check authors and trailers on a
   synthetic test, since a profile display name can be personal.
10. In **Billing and licensing > Budgets and alerts**, set a $50 monthly
    Actions budget and check whether it really stops usage at the limit.
    Watch Copilot and other AI usage separately.

GitHub documents the token requirements for
[assignment](https://github.github.com/gh-aw/reference/copilot-cloud-agent/#authentication)
and [inference](https://github.github.com/gh-aw/reference/auth/#copilot_github_token).

## Which models do the work

Each step uses a model family, set in `.github/factory/models.yml`. A model
from a different family reviews the first one's work.

| Step | Family |
| --- | --- |
| Planning | Claude Opus, high reasoning |
| Plan review | GPT Astra |
| Building on a Mac | Claude Opus, set in `scripts/mac_builder.py` |
| Designs | GPT Astra |
| Build review | Claude Sonnet |
| Safety scan of agent output | GPT Astra |

Once a day the factory checks whether a newer version of each family is
available to its Copilot token. If one is, it opens a pull request that
switches to it, and that pull request merges on its own once CI passes. If a
version stops working, the factory switches back to the last one that works
and says so on that pull request. To refuse a switch, close its pull request.

The plan comment ends its header with a `Critic (plan-critic):` line saying
what the review changed. Small ideas, one or two screens and nothing sensitive,
get a short plan without that review, and the line says so. Every pull request gets a build review, posted as a
"Factory review" comment. If it finds something that must change, the Mac
builder or the author fixes it, and Copilot fixes its designs; small suggestions never hold the merge. A review that
fails or takes longer than 30 minutes is tried once more, then the work goes
ahead with the `factory:critic-skipped` label.

Pull requests that touch sync, the server, restore, consent, workflows or
factory code are stricter. They merge only after a clean review of the final
version, with at most three reviews. If that doesn't happen, a different model
gives one last verdict. If that isn't clean either, the pull request is held
and the work continues in a new, smaller one. You don't need to do anything.

## Shape a design

When an idea changes what people see and no merged design covers it, the
planner labels it `design:needed`. You or the coordinator can add that label
too. A designer then posts rounds on the idea, without mentioning you. Round
1 shows three clearly different variants, each in light and dark, numbered,
with what changed. A judge from another model family picks one against the
approved design direction and anything you've said on the idea, posts its
pick and reason there, and the designer finishes the design.

The idea gets the `needs:decision` label only when the
idea sets a new visual direction or every variant would undo an approved
design. If the judge can't pick, the factory takes the designer's recommended
variant and says why. Then reply `approved 2` (just `approved`
if the round has one variant) or add the `design:approved` label.

To pick a design yourself, add the `design:owner` label to its idea. The
factory then picks nothing: every round comes to you with `needs:decision`, the
variants next to each other and the designer's recommendation, and waits until
you reply. The label also works after the factory has picked, until the design
merges. If you take it off, a round you were already asked about still waits
for you; the factory picks again from the next one.

Your reply always wins, as long as the design hasn't merged. Reply `approved
3` to keep a different variant, or reply in your own words, for example
"make the timer bigger", and the designer draws another round. There's no
limit on rounds. Only your own comment or label counts. Once the design
document is finished, the docs PR merges and planning starts.

## What the factory tells you

There's no status issue to watch any more (Factory status, #147, closed on
2026-12-22). The factory asks on the issue or pull request that needs you and
adds the red `needs:decision` label, without mentioning you: questions on ideas,
privacy alerts on the revert pull request or an issue of their own, Firebase upgrades on their pull
request, design rounds that set a new direction, undo an approved design or belong to an idea labeled `design:owner`, on the idea, and a reminder issue two weeks before the
assignment token expires. An ask still unanswered after a day gets one mention
from the factory on that item, never more. If work stops moving for four hours, the factory
leaves a note on that issue or pull request without mentioning you. Its own
logs and the weekly digest go to the closed #84 issue, which you can ignore.

GitHub's scheduled runs aren't firing right now, so a Copilot Automation
called **Factory heartbeat (user)** wakes the factory once a day at 14:00 UTC.
It belongs to your account rather than the repository and runs on your
Copilot seat. It does one thing: it updates its own comment on the closed
Factory status issue (#147) with the current time, and that edit starts a full
controller sweep. You can
view, pause or delete it from your Copilot Automations. It acts as you, so
pause it if its comment ever shows anything other than the heartbeat line.

The repository limits comments to collaborators until 2027-06-11. Renew that
limit before it expires, because the heartbeat reads comments on #147.

If the heartbeat stops and no other event reaches the controller, no card can
arrive. Look at the latest **Factory controller** run before you read a quiet
inbox as a healthy queue.

The Pages dashboard is gone. You can turn off **Settings > Pages** and
delete the `github-pages` environment.

## Answer a decision

The factory asks you only about money, privacy or where people's data lives,
health wording, losing people's data, weaker tests, undoing an earlier
decision of yours, or a new product direction. It decides everything else,
design included, and notes each call as "Decided by factory" in the plan.

When it does need you, it comments on the idea and adds the red
`needs:decision` label. It mentions you there only if a day passes without an
answer. The comment opens with the question, then a few lines
on what is being built and what each option changes for people, then the
options with their tradeoffs and a recommendation.
[Everything waiting on you](https://github.com/changelog-app/changelog/issues?q=is%3Aopen+label%3Aneeds%3Adecision)
is one filter away.

Reply on the idea with the letter you want, or 👍 (or `ok`) for the
recommendation. If no option fits, write your own answer in up to 1,000
characters, and the builder will follow it instead of the options. Until your
answer is recorded, anything you write on that idea counts as your answer.
Your reply wakes the controller right away. Reply `no` or 👎 to keep it on
hold, or `?` to pause it while you ask your question there. Reactions on the
question also work (👍 recommendation, 🚀 A, 🎉 B, ❤️ C), but the controller
only reads them the next time it runs. Your latest answer counts; two
different answers in the same second record nothing until you remove one.

The idea then gets a "Recorded your choice" comment (or "Recorded your
answer" with your words quoted), the question shows your choice and the date,
and the label changes to `decision:made`. The answer is final. Editing an
idea after its plan is posted doesn't re-plan it; open a new issue instead.
To stop the work later, add `factory:rejected` or `factory:halt`, or close
the issue. A label won't stop a build that has already started: cancel its run.

To put an idea away without losing it, shelve it: close it as not planned,
add the `shelved` label and leave a note like "Shelved: waiting for a few
weeks of real logs. Revive: reopen this issue." The factory never shelves
anything itself, and it leaves closed issues alone. [The shelf](https://github.com/changelog-app/changelog/issues?q=is%3Aissue+is%3Aclosed+label%3Ashelved)
lists them, and the weekly digest counts them. Reopening a shelved idea
revives it: the factory folds away its old plan and notes, clears the old
labels and plans it again against the current app.

Older answers stay in the closed Decisions issue (#79) for reference. Ideas
you answered with `/decide` comments before December 14 get a new question
on the idea once they're unparked.

## Weekly digest and token expiry

The weekly digest goes to the closed #84 issue for the coordinator, or to
another issue if you set `FACTORY_CONTROLS_ISSUE`. It lists PRs stalled after
two red CI rounds, merged guardrail changes and ruleset drift. Mac minutes
per pull request are on the flow board instead.

The first assignment token expires on 2027-01-11. Two weeks before the
recorded date, the factory opens an issue that carries `needs:decision`. After each renewal, replace the secret in `factory-assign` and
set `FACTORY_ASSIGNMENT_TOKEN_EXPIRES_ON` to the next expiry
(`YYYY-MM-DD`), then close the reminder issue. Only the date goes in this
variable, the reminder and the digest.
Never enter the token in an issue, variable or workflow input.

## Start the Mac builder

This works from a phone browser. Open **Actions > Mac builder pilot > Run workflow**,
type the number of a planned idea and leave the other fields empty.

- If the idea has no pull request yet, the builder builds it on a free Mac and opens one. If `main`
  has changed the same lines in the meantime, the pull request opens with a conflict and a fix round solves it.
- If the builder's pull request is open, it fixes that one: the review's must-fix list,
  failed checks, your comments on it and conflicts with `main`. Write a comment first if you
  want something changed.

You can start several ideas at once. Each needs its own run and may share at most two app files
with any other idea or pull request in progress. If it shares more, the run stops within a minute
or two and names the files. The same happens while another issue blocks the idea. It doesn't wait
in line, so start it again later. GitHub runs at most five Mac jobs at a time, the iPhone tests
included. The rest wait for a free Mac.

Work that is nearly done goes first. While a pull request's tests, its fix round, the TestFlight upload
or a repair of `main` waits for a Mac, the factory starts no new builds, for up to three hours. The
board then says, for example, **Waits: the next Mac goes to #868's tests**. A build you start yourself
runs anyway, and its page tells you what it competes with.

There is one exception. If a single open pull request from the builder is in the way and its quick
Linux checks have passed, the new build starts on top of it, together with everything on `main`,
before any review. If that pull request conflicts with `main`, the idea waits until it has merged, and
its line on the board says so. You won't see a pull
request for the new one yet. The board shows the idea as **Built, waiting**, and its pull request opens
by itself after the first one has merged, usually within minutes and without a Mac. If the first one is
closed without a merge, the build on top is thrown away. The factory says so on the idea and builds it
again. While `MAC_BUILDER_STARTS` is off, you start both steps yourself with the idea's number.

Your own ideas can start by themselves while the Actions variable `MAC_BUILDER_STARTS` is `on`. You
find it under **Settings > Secrets and variables > Actions > Variables**. Any other value turns this
off. An idea starts once it has a plan, no open question, no design round and no blocker, and shares
at most two app files with current work, or can start on top of the one pull request in its way. The
oldest goes first. Each build can take up to 5 hours of a Mac and 3,000 credits before anyone looks
at it.

- To hold an idea back, add `factory:parked`. Marking it as blocked by another issue works only until
  the builder has an open pull request for that issue: then the idea can start on top of it. If that
  pull request says it delivers only a part (`Part of`), the idea waits until you close the issue.
- To stop a build, cancel its run. The factory won't start that idea again.
- After a build that failed, got stuck or was cancelled, the next one is yours to start.
- If a build stopped because its plan counted on something that turned out differently, the idea needs
  a new plan first. Close it as not planned, add the label `shelved` and reopen it.
- `factory:halt` on any open issue or pull request stops all automatic starts.

When `main` breaks, the factory files an idea to repair it, and the Mac builder takes that one too,
under the same variable. First the factory checks that the failed job is still failing and that it
names an error in the app or its tests. If it can't show that, or if the repair needs a workflow,
signing or the upload, no Mac starts. The idea stays open with a comment that says why, and someone
has to look at it. Starting the builder by hand runs the same check.

Copilot no longer builds anything for the app, even while the variable is off. It draws the designs,
merges `main` into a pull request when a conflict is the only problem, and reviews major dependency
updates. If the conflict is in the app's own code, the Mac builder solves it as a fix round, because
someone has to run the app afterwards.

Sometimes a merged pull request delivers only a part of an idea. The idea then stays open, and the
board shows "A part is missing, needs a start by hand". A comment on the idea says what the review
found missing. Someone has to notice it, because nothing builds the rest by itself. To go on, open
Actions > Mac builder pilot, choose **Run workflow** and type only the idea's number. The next part
doesn't close the idea either. Close it by hand once nothing is missing.

Fix rounds can also start by themselves, at most two per pull request, while the variable
`MAC_BUILDER_FIXES` is `on`. Any other value turns this off. When a pull request needs a fix and no
round can start, the factory leaves a comment there that starts with "Held:" and says why and what to
do next.

If GitHub has no Mac for a build, the factory starts it again, up to five times within a day.
That includes a fix round that started by itself, even if you have turned `MAC_BUILDER_FIXES`
off since. When the factory gives up, it says so in a comment on the idea.
Cancel the run if you no longer want it. A run you gave a commit, a time or a run ID isn't
repeated: open it and choose **Re-run failed jobs**.

When there is nothing to do, or something has to finish first, the run stops within
a minute or two and its page says why.

## Factory write credentials

The private Changelog Factory App (`changelog-factory`, bot
`changelog-factory[bot]`) is installed on `changelog` only. Keep
`FACTORY_APP_ID` (`6178861`), `FACTORY_APP_CLIENT_ID` and the environment
secret `FACTORY_APP_PRIVATE_KEY` in `factory-write`. Don't give the App a
ruleset bypass or use a personal access token for these writes. The merger
asks for Contents, Pull requests and Workflows write plus Checks and Commit
statuses read. Red-main fix ideas ask for Issues write. The privacy revert
asks for Contents, Pull requests and Issues write. The Mac builder asks for Pull requests
write, only to open the pull requests of its own builds.

Nothing uses the `factory-checks` environment, the `changelog-checks` App
or the `FACTORY_APP_MERGE_VERIFIED` variable anymore, so you can delete
them. [Issue #63](https://github.com/changelog-app/changelog/issues/63#issuecomment-7648078277)
records the verified App merge after which you set that variable to migrate
old auto-merge requests. The planner still
needs `COPILOT_GITHUB_TOKEN` in `factory`; delete any other copy.

To rotate the key, generate a new private key in the App settings and
replace `FACTORY_APP_PRIVATE_KEY` under **Settings > Environments >
factory-write**. Check that the merger mints a token without a fallback
warning (the token step of the `enable` job in the next **Factory
controller** run), then delete the old key. If a key may have leaked,
disable automation and revoke it right away.

To check the queue controller after a deployment, queue two eligible synthetic
PRs at once and record both merges and their merge-group checks. Then fail
a required merge-group check on a synthetic Copilot PR. GitHub should
remove the PR, the PR should get a note saying why, and a second sweep should
neither requeue nor nudge that head.

## Privacy and hardening

Every push to `main` is checked against the denylist, and every pushed
commit must use a GitHub noreply address for author and committer. If
either check fails, the controller opens a revert PR labeled `factory:halt`
and `factory:privacy`, labels it `needs:decision` and comments "privacy check
failed" there, without showing what matched; a day without an answer brings one mention. Review the revert, merge it yourself, then clear the
halt.

If a term is only in an earlier commit of the push, a revert wouldn't help,
because the text stays in the public history. The controller then opens an issue with
the same labels that explains your options; closing it clears the halt. To see
what matched, put your list in a file outside the repository, one term per
line, and run this in a checkout of `main`:

```sh
git pull
python3 -m scripts.factory.privacy_scan find ~/my-list.txt
```

It takes a minute or two and prints the commit and file of every match. Keep
that output to yourself.

Keep `FACTORY_PRIVACY_DENYLIST` in the `factory` environment secrets,
and never show, print, commit or send its value. The old
`factory:trusted-state-…` label on
[PR #154](https://github.com/changelog-app/changelog/pull/154) is no longer
read, so you can remove it.

1. Keep interaction limits at collaborators only and renew them before they
   expire. Check that secret scanning, push protection, Dependabot alerts,
   CodeQL and private vulnerability reporting are on.
2. `bash scripts/repo-settings/verify.sh environments` checks branch and tag
   settings for the three factory environments without reading secrets.

Leave the ruleset and App permissions as they are. If reconciliation or
cancellation fails, look for pending auto-merge requests on open PRs before
resuming. Signing credentials, App Store Connect and TestFlight setup come
after hardening.

## Install Changelog with TestFlight

Once the steps below are done, every green build of `main` goes to
TestFlight for internal testing. If a setting is missing, the TestFlight job
on `main` fails and names the setting it needs.

1. Finish enrolling in the Apple Developer Program.
2. In App Store Connect, create the app: **Apps > + > New App**, platform
   iOS, bundle ID `com.kivarsha.changelog`, name Changelog, any SKU. If the
   bundle ID isn't offered, register it first under **Certificates,
   Identifiers & Profiles > Identifiers**. In the same place, register the
   widget bundle ID `com.kivarsha.changelog.widgets` and the App Group
   `group.com.kivarsha.changelog`. Enable **App Groups** on both App IDs
   and assign that group to each.
3. Create the signing key under **Users and Access > Integrations > App
   Store Connect API > Team Keys** with the **Admin** role. Apple only lets
   Account Holder or Admin use
   [cloud-managed certificates](https://developer.apple.com/help/account/certificates/cloud-managed-certificates),
   which the build signs with, so an App Manager key won't work. Download
   the `.p8` file (Apple shows it once) and note the Key ID and Issuer ID.
4. In GitHub, go to **Settings > Environments**, create `testflight` and
   allow only the `main` branch, with no tag rules. Add the secrets
   `ASC_KEY_ID`, `ASC_ISSUER_ID` and `ASC_KEY_P8` (paste the whole `.p8`
   file), and the variable `APPLE_TEAM_ID` from your membership details.
   Delete the `.p8` from your Mac afterwards. Add the two Supabase variables
   under O2 below if they're missing.
5. In App Store Connect, open **TestFlight > Internal Testing**, create a
   group with automatic distribution, and add yourself. Invite your partner
   under **Users and Access** with the most limited role that can test, then
   add them to the same group.
6. Install the TestFlight app on both phones and accept the invites. New
   builds arrive on their own; the build number is the CI run number, so
   you can match a build to its run. When several changes merge while the
   upload waits for a Mac, you get one build with the newest of them, not
   one build per change.

The key can manage your whole developer team, so revoke it in App Store
Connect right away if you suspect a leak, then replace the secrets. The
app declares that it uses only exempt encryption, so TestFlight doesn't ask
the export compliance question.

The unsigned `Changelog-unsigned-device` artifact from CI still exists, but
only as a compile check. Install through TestFlight.

### Send builds to friends

Builds can also go to one group of testers outside your team. This is off
until step 4, so leave that step until you want the first build to go out.

1. In App Store Connect, open **Apps > Changelog > TestFlight**. If there is
   no group under **External Testing** yet, create one. Invite your friends
   there by email. Apple also offers a public link, but anyone who gets hold of
   that link can join. The factory never reads or changes the list of testers.
2. Read the [privacy policy](PRIVACY.md) your friends will get. If they share a log,
   their entries are stored in your Supabase project, encrypted so that you can't read
   them.
3. Open **Test Information**. Fill in the Beta App Description, the Feedback
   Email and the review contact's first name, last name, phone and email.
   Without them Apple won't review a build. Under Privacy Policy URL, enter
   `https://github.com/changelog-app/changelog/blob/main/docs/PRIVACY.md`.
   Turn off **Sign-in required**, because the app works without an account.
4. In GitHub, open **Settings > Environments > testflight > Environment
   variables** and add `TESTFLIGHT_EXTERNAL_GROUP` with the exact name of the
   group. The name shows up in public logs, so don't use a person's name.
5. To start right away, open **Actions > TestFlight external group** and
   select **Run workflow**. Otherwise the next check picks it up.

From then on the newest build goes to Apple's review by itself. Once Apple
approves it, your friends can install it and TestFlight notifies them. Apple
reviews one build of a version at a time and takes at most six in 24 hours.
Builds that arrive in between are skipped, and the newest one follows when
Apple is ready. The factory checks after every merge and a few times a day, so
a new build can wait some hours before it goes in.

If Apple rejects a build, the group's name doesn't match or Test Information
is incomplete, the factory opens one issue that says what to do. It closes the
issue when the problem is gone.

To stop, delete the variable. Your friends keep the builds they already have
until those expire. To take one away sooner, expire that build in App Store
Connect, which also takes it away from you and your partner. If you only remove
it from the group while the variable is set, the next check adds it again.

## Crash and usage reports

The app can send crashes, problems it notices, its speed and the features people use to
Sentry, but only from people who said yes. Without the setup below, nobody is asked and nothing is sent.

Everything here was set up on January 1, 2027. Use these steps if you start over.

1. Create an account at sentry.io. Choose the Developer plan, which is free and needs no card,
   and **United States** as the data storage location. You can't change the location later, and
   the privacy policy names it.
2. Create a project for iOS and name it `changelog`.
3. In the project, open **Settings > Security & Privacy**. Turn on **Prevent Storing of IP
   Addresses**, and leave **Data Scrubber** and **Use Default Scrubbers** on. Under **Advanced
   Data Scrubbing**, add two rules that remove anything in `$user.geo.**` and
   `$user.ip_address`. The privacy policy says that neither is stored.
4. Open **Settings > Client Keys (DSN)** in the project and copy the DSN. It only says where
   reports go, so it isn't a secret.
5. In your organization's settings, open **Auth Tokens** and create an organization token. It
   can only upload build files. Copy it right away, because Sentry shows it once.
6. In GitHub, open **Settings > Environments > testflight**. Add the variable `SENTRY_DSN` with
   the DSN, the secret `SENTRY_AUTH_TOKEN` with the token, and the secret `SENTRY_ORG` with the
   short name of your organization from Sentry's address bar. It's a secret because it can
   contain your name, and GitHub hides secrets in public logs.
7. Update the App Privacy answers in App Store Connect with
   [this list](#what-to-declare-under-app-privacy).

The next TestFlight build asks people. New people see the question at the end of the
introduction, everyone else the first time they open Settings. Anyone who said yes before
January 2, 2027 is asked again, because reports now say more.

In Sentry you'll find crashes, hangs and problems under **Issues**. **Explore > Traces** shows
each slow moment with its steps, for example `open app` or `save from ring`. **Explore > Logs**
shows what happened before a problem. **Explore > Metrics** has the averages: `app.speed.` for
speed, `app.used` for features. Until January 15, 2027, four of five traces also have a
profile, which shows the functions that were running.

To stop, delete the variable `SENTRY_DSN`. The next build sends nothing and no longer shows the
question or the switch. Builds people already have keep sending until they update, unless you
also turn off the key under **Client Keys (DSN)** in Sentry.

If the token leaks, revoke it in Sentry under **Auth Tokens**, create a new one and replace the
secret. A failed upload of the debug symbols never stops a build. You'd only see addresses
instead of function names in new crash reports.

## Two-caregiver sync

These are the steps only you can do for sync between two phones. Each step says
which [rollout idea](sync-rollout.md) is waiting for it. Paste secret values
only into Supabase, Apple or GitHub, never into chat, issues, pull requests or
a file in the repository. Keep a copy of each secret in your password manager.

Names in this guide match
[section 13 of the sync design](sync-design.md#13-secrets-variables-and-environments-exact-names)
exactly.

### O1. Before idea 1: Supabase, Apple keys and the deploy environment

#### Create the Supabase project (no card)

1. Go to supabase.com, choose Start your project, and continue with GitHub.
2. Create an organization on the Free plan.
3. Choose New project. Name it `changelog-sync`.
4. Under Database password choose Generate a password, then save it in your
   password manager. You'll paste it into GitHub later as `SUPABASE_DB_PASSWORD`.
5. Pick the region closest to you. It can't be changed later.
6. Leave the other options as they are and choose Create new project.
7. Open Project Settings > General and copy the Project ID. This is
   `SUPABASE_PROJECT_ID`. Your project URL is `https://<Project ID>.supabase.co`.

#### Turn on push and sign-in for the app at Apple

1. Go to developer.apple.com/account and open Certificates, IDs & Profiles >
   Identifiers.
2. Open `com.kivarsha.changelog`.
3. Tick Push Notifications. In its settings, tick Broadcast Capability.
4. Tick Sign In with Apple, open its settings and choose Enable as a primary
   App ID.
5. Save and confirm.
6. Open Membership details and copy your Team ID. This is `APPLE_TEAM_ID`.

#### Create the two Apple keys

Push key:

1. Go to Keys and choose the plus button.
2. Name it `Changelog push` and tick Apple Push Notifications service (APNs).
3. Choose Configure. Set Environment to Production and Key Restriction to Team
   Scoped (All Topics). Save.
4. Continue, Register, then Download. Apple lets you download it only once.
5. Copy the Key ID shown on the page. This is `APNS_KEY_ID`. The downloaded
   `AuthKey_XXXXXXXXXX.p8` file is `APNS_PRIVATE_KEY`.

Sign-in key:

1. Go to Keys and choose the plus button.
2. Name it `Changelog sign-in` and tick Sign in with Apple.
3. Choose Configure, pick `com.kivarsha.changelog` as the primary App ID, Save.
4. Continue, Register, then Download.
5. Copy the Key ID. This is `SIWA_KEY_ID`. The file is `SIWA_PRIVATE_KEY`.

#### Make the push hook secret

On your Mac, open Terminal and run:

```
openssl rand -hex 32
```

Copy the 64 characters it prints. This is `PUSH_HOOK_SECRET`.

#### Store the secrets in Supabase

1. In the Supabase dashboard open Edge Functions > Secrets.
2. Add these six secrets, one at a time, with exactly these names:
   - `APPLE_TEAM_ID`
   - `APNS_KEY_ID`
   - `APNS_PRIVATE_KEY`: open the push `.p8` file in TextEdit and paste all of
     it, including the BEGIN and END lines.
   - `SIWA_KEY_ID`
   - `SIWA_PRIVATE_KEY`: the whole sign-in `.p8` file, the same way.
   - `PUSH_HOOK_SECRET`
3. Open Vault (search for "Vault" in the dashboard) and add two secrets:
   - name `project_url`, value `https://<Project ID>.supabase.co`
   - name `push_hook_secret`, the same value as `PUSH_HOOK_SECRET`
4. Move the two `.p8` files from Downloads into your password manager, then
   delete them from Downloads.

#### Let GitHub deploy to Supabase

1. In Supabase, open your account menu > Access Tokens and choose Generate new
   token. Name it `changelog-github-deploy` and limit it to the project
   `changelog-sync`. Give it only these permissions and leave the rest off:
   - Project settings: Read only
   - API keys: Read only
   - API key secrets: Read only
   - Edge Functions: Read and write
   - Connection pooling (under Database): Read only

   `supabase link` needs the first three, and deploying functions needs Edge
   Functions. Connection pooling lets `link` save the IPv4 pooler address.
   GitHub's runners have no IPv6, so without it database changes stop with
   "IPv6 is not supported on your current network". Database changes sign in
   with `SUPABASE_DB_PASSWORD`, which these permissions don't limit. Copy the token (it starts with `sbp_fc`). This is
   `SUPABASE_ACCESS_TOKEN`.
2. In GitHub, open the changelog repository > Settings > Environments >
   `supabase`. It's already set up for `main` only with no required reviewers,
   so deploys run on their own after a merge, as you decided.
3. Under Environment secrets add:
   - `SUPABASE_ACCESS_TOKEN`
   - `SUPABASE_DB_PASSWORD`
4. Under Environment variables add:
   - `SUPABASE_PROJECT_ID`

Idea 1 can start now. After it merges, open Actions > Supabase deploy and check
that every self-test line says it passed. If one fails, tell the factory; ideas
7 to 14 wait.

### O2. Before idea 6: app capabilities and build settings

Completed December 15, 2026. Use these steps if you replace a project or App ID.

1. In Supabase open Project Settings > API Keys. Copy the publishable key (it
   starts with `sb_publishable_`). This key ships inside the app; the database
   rules protect your data.
2. In GitHub open Settings > Environments > `testflight` > Environment variables
   and add:
   - `SUPABASE_URL`: `https://<Project ID>.supabase.co`
   - `SUPABASE_PUBLISHABLE_KEY`: the key from step 1
3. In Apple Developer, open Identifiers. Enable Push Notifications on
   `com.kivarsha.changelog` and `com.kivarsha.changelog.widgets`. Assign
   `group.com.kivarsha.changelog` to both. Enable Sign in with Apple only on
   the app. The widget doesn't sign anyone in.

Adding the signing capabilities alone doesn't send journal entries.

#### What to declare under App Privacy

Open **App Store Connect > Apps > Changelog > App Privacy**. For the privacy policy, enter
`https://github.com/changelog-app/changelog/blob/main/docs/PRIVACY.md`.
Then declare seven kinds of data:

| In App Store Connect | What it is |
|---|---|
| Identifiers > User ID | The ID from Apple and the random IDs the server gives an account |
| Identifiers > Device ID | The addresses for push messages and a random ID for each iPhone |
| Usage Data > Other Usage Data | When something was sent, by which account and roughly how big it was |
| Diagnostics > Crash Data | Crashes and hangs, from people who said yes |
| Diagnostics > Performance Data | How fast the app is, from people who said yes |
| Diagnostics > Other Diagnostic Data | Problems the app noticed and what happened before them, from people who said yes |
| Usage Data > Product Interaction | Which features were used and which kind of entry was saved, and when, from people who said yes |

The first three are linked to the user's identity, and their only purpose is App
Functionality. The last four go to Sentry and aren't linked to anyone. Choose App
Functionality for the three under Diagnostics, and Analytics for Product Interaction.
None of the seven is used for tracking. `App/PrivacyInfo.xcprivacy` in the app lists the same
seven.

Leave out health data, names, notes, birth date and sex, and remove them if you declared them
before. They only leave an iPhone encrypted, and
[Apple](https://developer.apple.com/app-store/app-privacy-details/) counts data as collected
when it's stored in a readable form. Reports name the kind of an entry and nothing else of it,
which Product Interaction covers. Supabase also keeps the IP address of each sign-in, which
falls under Device ID.

### O3. Before idea 8: sign-in settings in Supabase

1. Open Authentication > Sign In / Providers > Apple and turn it on.
2. In Client IDs enter `com.kivarsha.changelog`. Leave Secret Key empty: the app
   signs in natively, so no key rotation is needed.
3. Save.
4. Open Email on the same page and turn it off, so nobody can sign up with an
   email address.

### Share one log on two devices

You need a TestFlight build from after December 24, 2026 on both devices. They can
use the same Apple Account or different ones. This uploads your real entries, so
only join devices you want in the log.

1. On the first device, open Settings > Caregivers and tap **Create a shared log**.
   Everything already in its journal uploads, except entries you've deleted and a
   timer that's still running. If it has entries other people logged in an earlier
   shared log, those go up too. A birth date or sex you saved
   goes along.
2. Tap **Invite partner**, then **Show code**. On the second device, open Caregivers,
   tap **Join a partner's log** and scan the code.
3. Choose **Add to the log** or **Archive on this iPhone** for the entries already on
   the second device. Archived entries stay there and you can export them later.
   With **Add to the log**, a birth date or sex saved on that device goes along, unless
   the log already has either. The log then keeps its own.
   Either way, that device shows the shared log from then on. If you leave or sign
   out and come back to the same log, you're asked again only when the device has
   something the log doesn't.

If the second device uses the same Apple Account, it doesn't need a code. Sign in with
Apple under Settings > Account or Caregivers and tap **Use this log**. You're asked about
entries on that device only if the log doesn't have them. A log that was never shared
isn't on the server and can't come back this way.

The other device's widgets usually update within about a minute. iOS sometimes holds
an update back, mostly in Low Power Mode, and catches up when you open the app. A
running timer shows only on the device that started it.

Shared logs are encrypted: only iPhones in a log can read it. Not you on the server, and not
Supabase. A log from before the change ends on both iPhones, and both keep every entry. To share
again, one of you starts a log and the other scans its code. The old copy on the server isn't
encrypted. It's deleted 30 days after the update.

A new iPhone gets the key from iCloud Keychain, or from a code on another iPhone in the log. If
every iPhone with the log and every backup is gone, the log only comes back if iCloud
Keychain was on.

### If sync stops after a quiet week

A free Supabase project pauses after about a week with no use. Logging keeps
working on both phones. To restart sync, open the Supabase dashboard, open
`changelog-sync` and choose Resume project. You can do this for up to a year
after it pauses. The phones catch up on their own.

### If a key leaks

- Push key: at Apple, revoke `Changelog push`, create a new one as above, and
  replace `APNS_KEY_ID` and `APNS_PRIVATE_KEY` in Supabase.
- Sign-in key: the same for `Changelog sign-in`, `SIWA_KEY_ID` and
  `SIWA_PRIVATE_KEY`.
- Supabase access token: delete it in Access Tokens, make a new one with the
  same project and permissions, and replace `SUPABASE_ACCESS_TOKEN` in GitHub.
- Database password: reset it in Project Settings > Database and replace
  `SUPABASE_DB_PASSWORD` in GitHub.
