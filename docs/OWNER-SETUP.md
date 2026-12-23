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
8. `FACTORY_ASSIGN_ENABLED=true` turns on assignment and the repair
   comments, which use the same token. The queue has three slots; set
   `FACTORY_MAX_IN_FLIGHT` to another positive integer to change that. An
   issue labeled `factory:unblocker` goes to the front of the queue without
   an extra slot. To hold an issue back, mark it as blocked by another issue
   with GitHub's native dependencies.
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
| Building | GPT Sol (Astra for sensitive ideas) |
| Build review | Claude Sonnet |
| Safety scan of agent output | GPT Astra |

Once a day the factory checks whether a newer version of each family is
available to its Copilot token. If one is, it opens a pull request that
switches to it, and that pull request merges on its own once CI passes. If a
version stops working, the factory switches back to the last one that works
and says so on that pull request. To refuse a switch, close its pull request.

The plan comment ends its header with a `Critic (plan-critic):` line saying
what the review changed. On a Copilot pull request, the build review posts
one "Factory review" comment. If it finds something that must change,
Copilot gets one round to fix it; small suggestions never hold the merge. If
a review fails or takes longer than 30 minutes, the work goes ahead and gets
the `factory:critic-skipped` label.

## Shape a design

When an idea changes what people see and no merged design covers it, the
planner labels it `design:needed`. You or the coordinator can add that label
too. A designer then posts rounds on the idea, without mentioning you. Round
1 shows three clearly different variants, each in light and dark, numbered,
with what changed. A judge from another model family picks one against the
approved design direction and anything you've said on the idea, posts its
pick and reason there, and the designer finishes the design.

The idea gets the `needs:decision` label only when the
idea sets a new visual direction, every variant would undo an approved
design, or the judge couldn't pick. Then reply `approved 2` (just `approved`
if the round has one variant) or add the `design:approved` label.

Your reply always wins, as long as the design hasn't merged. Reply `approved
3` to keep a different variant, or reply in your own words, for example
"make the timer bigger", and the designer draws another round. There's no
limit on rounds. Only your own comment or label counts. Once the design
document is finished, the docs PR merges and planning starts.

## What the factory tells you

There's no status issue to watch any more (Factory status, #147, closed on
2026-12-22). The factory asks on the issue or pull request that needs you and
adds the red `needs:decision` label, without mentioning you: questions on ideas,
privacy alerts on the revert pull request, Firebase upgrades on their pull
request, design picks the judge can't make on the idea, and a reminder issue two weeks before the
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

## See all development and factory health

Two views, neither of them pings you.

**The Development project** is project #1 in the changelog-app
organization, kept private. Every idea and pull request is on it with its
stage, dates, CI rounds, Mac minutes and lead time. Open asks sit in its
**Needs my decision** view and device checks in **Needs my test**, so you can
check there whenever you like. Until the project has caught up, the
[open decisions list](https://github.com/changelog-app/changelog/issues?q=is%3Aopen%20label%3Aneeds%3Adecision)
on the repository is the one to trust. A workflow refreshes the project
whenever an issue changes and once an hour, though GitHub often skips the
hourly runs. It never runs on pushes. Each run's summary shows what it
checked, what's left and the oldest item still waiting.

Turn it on once:

1. Open **Organization settings > Developer settings > GitHub Apps >
   Changelog Factory > Permissions & events**. Under Repository permissions,
   set **Actions** to Read-only. Under Organization permissions, set
   **Projects** to Read and write. Save.
2. Open **Organization settings > GitHub Apps > Changelog Factory >
   Configure** and accept the new permissions.
3. In the repository, open **Settings > Secrets and variables > Actions >
   Variables** and add `FACTORY_PROJECT_SYNC` with the value `on`.
4. Open **Actions > Factory project > Run workflow** and set the cap to 300.
   Later runs fill in the rest. A run that hits its time limit keeps
   everything it wrote.

The sync writes only to project #1 and stops if that project is renamed or
made public.

Then add the charts. GitHub has no API for them. Open the project, choose
**Insights**, then **New chart** for each:

- **Shipped per week**: Bar, X-axis Shipped week, Y-axis Count of items,
  filter `kind:Idea stage:Shipped has:"Shipped week"`.
- **Average CI rounds per shipped idea**: Bar, X-axis Shipped week, Y-axis
  Average of CI rounds, filter
  `kind:Idea stage:Shipped has:"Shipped week" has:"CI rounds"`.
- **Average lead time per shipped idea**: Bar, X-axis Shipped week, Y-axis
  Average of Lead time (h), filter
  `kind:Idea stage:Shipped has:"Shipped week" has:"Lead time (h)"`.
- **Open ideas by stage**: Bar, X-axis Stage, Y-axis Count of items, filter
  `kind:Idea is:open`.

In the **Filed to merge or today** view, open the view menu, choose **Date
fields**, and pick Filed as the start and Until as the target. Open ideas
run to today.

To turn the sync off, set `FACTORY_PROJECT_SYNC` to anything other than
`on`.

**The factory health dashboard** is a single page on this Mac. It leads with
**recovery incidents**: times someone had to step in to get work moving
again, such as re-running CI, unsticking a stalled pull request or fixing
something by hand. Each incident runs until a green round, merge or close.
Your answers and device checks count as input, not incidents. Actions with
no evidence either way are listed to check. The goal is zero incidents, and
the page won't show a green zero while reads are missing, a stall is aging
or nothing shipped. Below that are throughput, lead time, where the time
goes, CI health and how often the factory asked you. It refreshes every
morning at 07:00 and stays on this computer.

Set it up once with `brew install gh uv` (if missing), `gh auth login`, then
`scripts/factory/flow-local.sh install`. Open
`~/Library/Application Support/changelog-flow/dashboard.html` to read it.
The daily refresh keeps running the code you installed; run
`scripts/factory/flow-local.sh update` to move to newer code.
`scripts/factory/flow-local.sh uninstall --purge` removes it and its cache.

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
characters, and Copilot will follow it instead of the options. Until your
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
the issue. A label won't stop a Copilot session that has already started.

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
two red CI rounds, merged guardrail changes and ruleset drift. Its PR flow
line compares the last 10 merged Copilot PRs with the 10 before them: Mac
rounds and minutes per PR, the share of Mac time spent on red rounds, time
from ready to merge, and Copilot sessions.

The first assignment token expires on 2027-01-11. Two weeks before the
recorded date, the factory opens an issue that carries `needs:decision`. After each renewal, replace the secret in `factory-assign` and
set `FACTORY_ASSIGNMENT_TOKEN_EXPIRES_ON` to the next expiry
(`YYYY-MM-DD`), then close the reminder issue. Only the date goes in this
variable, the reminder and the digest.
Never enter the token in an issue, variable or workflow input.

## Factory write credentials

The private Changelog Factory App (`changelog-factory`, bot
`changelog-factory[bot]`) is installed on `changelog` only. Keep
`FACTORY_APP_ID` (`6178861`), `FACTORY_APP_CLIENT_ID` and the environment
secret `FACTORY_APP_PRIVATE_KEY` in `factory-write`. Don't give the App a
ruleset bypass or use a personal access token for these writes. The merger
asks for Contents, Pull requests and Workflows write plus Checks and Commit
statuses read. CodeQL and red-main fix ideas ask for Issues write. The privacy revert
asks for Contents, Pull requests and Issues write.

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
halt. Keep `FACTORY_PRIVACY_DENYLIST` in the `factory` environment secrets,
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

For the sync release, open **App Store Connect > Apps > Changelog > App
Privacy**. Declare Health & Fitness data and Identifiers > User ID. Both are
linked to the user and used only for App Functionality. Neither is used for
tracking. Adding the signing capabilities alone doesn't send journal entries.

### O3. Before idea 8: sign-in settings in Supabase

1. Open Authentication > Sign In / Providers > Apple and turn it on.
2. In Client IDs enter `com.kivarsha.changelog`. Leave Secret Key empty: the app
   signs in natively, so no key rotation is needed.
3. Save.
4. Open Email on the same page and turn it off, so nobody can sign up with an
   email address.

### The practice trial (after the sharing redesign ships)

Real entries stay on the phones. Repeat the trial on the redesigned build
even if both phones synced on an earlier build.

1. Install the latest TestFlight build on both phones.
2. On one phone tap the gear on Today, then Caregivers > Start a practice log,
   then show the code only to your partner. Anyone who sees the code can
   sign in with Apple and read the log. On the other phone, scan the code,
   sign in, enter or confirm your name, then choose Add or Archive.
3. Check that Settings and Caregivers show the other person’s name and sync status.
   On both phones, open Caregivers > Practice journal. Start a practice feed there.
   A feed on Today stays private. Follow the [trial checklist](sync-design.md#15-practice-trial-gate): start nursing while
   the other phone is open, locked, swiped closed, in Low Power Mode, in Sleep
   Focus and offline; switch sides; stop on either phone; stop on both while
   one is offline; run nursing and pumping together; undo a stop; delete an entry
   and undo; leave; remove; delete the shared log; delete an account.
4. Note roughly how long the Lock Screen timer took to appear each time, and
   anything that never showed up.
5. If the trial passes, tell the factory "trial passed" with your notes.
   Sharing real entries needs a separate release.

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
