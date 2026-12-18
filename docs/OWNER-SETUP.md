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

Each step has one pinned model in `.github/factory/models.yml`. A second
model from a different family reviews the first one's work.

| Step | Model |
| --- | --- |
| Planning | Claude Opus 5.5, high reasoning |
| Plan review | GPT-6.2 Astra |
| Building | GPT-6.2 Sol (Astra for sensitive ideas) |
| Build review | Claude Sonnet 5.5 |
| Safety scan of agent output | GPT-6.2 Astra |

The plan comment ends its header with a `Critic (plan-critic):` line saying
what the review changed. On a Copilot pull request, the build review posts
one "Factory review" comment. If it finds something that must change,
Copilot gets one round to fix it; small suggestions never hold the merge. If
a review fails or takes longer than 30 minutes, the work goes ahead and gets
the `factory:critic-skipped` label, which Factory status shows.

## Check factory status

[Factory status](https://github.com/changelog-app/changelog/issues/147)
lists only what needs your attention, plus a count of work that's moving
normally. Canary results and the weekly digest arrive there as comments.
The canary runs every day until the autonomy gate on #84 first passes, then
only on Mondays (UTC). **Decisions** holds your questions and stall alerts: after four
hours without progress, the factory posts one card for the oldest eligible
item, saying when progress stopped and what it checked.

GitHub's scheduled runs aren't firing right now, so a Copilot Automation
called **Factory heartbeat (user)** wakes the factory once a day at 14:00 UTC.
It belongs to your account rather than the repository and runs on your
Copilot seat. It does one thing: it updates its own comment on Factory status
with the current time, and that edit starts a full controller sweep. You can
view, pause or delete it from your Copilot Automations. It acts as you, so
pause it if its comment ever shows anything other than the heartbeat line.

The repository limits comments to collaborators until 2027-06-11. Renew that
limit before it expires, because the heartbeat reads comments on Factory
status.

If the heartbeat stops and no other event reaches the controller, no card can
arrive. Look at the latest **Factory controller** run before you read a quiet
inbox as a healthy queue.

The Pages dashboard is gone. You can turn off **Settings > Pages** and
delete the `github-pages` environment.

## Answer a decision

Open the pinned **Decisions** issue and reply with the letter you want, or
👍 (or `ok`) for the recommendation. If no option fits, write your own answer
in up to 300 characters, and Copilot will follow it instead of the options.
While a decision is waiting, anything else you write there counts as your
answer, so keep other notes on the source issue. Your reply wakes the
controller right away. If more than one decision is waiting, put the issue
number first, like `#205 A` or `#205 run it on a locked phone`. To answer
several in one comment, put each on its own line (`#235 A`, then `#231 B`,
then `#233 👍`). Lines that don't match get one reply listing just those;
the rest still count. Reply `no`
or 👎 to keep it on hold, or `?` to keep it paused while you ask on the
source issue. Reactions on the comment that mentions you also
work (👍 recommendation, 🚀 A, 🎉 B, ❤️ C), but the controller only reads them
the next time it runs. Your latest answer counts; two different answers in
the same second record nothing until you remove one.

The source issue then gets a "Recorded your choice" comment (or "Recorded
your answer" with your words quoted), and the Decisions comment shows your
choice and the date. The answer is final. Editing an idea after its plan is
posted doesn't re-plan it; open a new issue instead. To
stop the work later, add `factory:rejected` or `factory:halt`, or close the
issue. A label won't stop a Copilot session that has already started.

Ideas you answered with `/decide` comments before December 14 get a new
Decisions comment once they're unparked. Answer that one.

## Weekly digest and token expiry

Subscribe to **Factory status** for the weekly digest, or set
`FACTORY_CONTROLS_ISSUE` to another open issue's number to post it there.
It lists PRs stalled after two red CI rounds and merged guardrail changes,
and points to open decisions. Use the idea form to propose a fix.

The first assignment token expires on 2027-01-11, so set a private reminder
to renew it. After each renewal, replace the secret in `factory-assign` and
set `FACTORY_ASSIGNMENT_TOKEN_EXPIRES_ON` to the next expiry
(`YYYY-MM-DD`). Only the date goes in this variable and the public digest.
Never enter the token in an issue, variable or workflow input.

## Factory write credentials

The private Changelog Factory App (`changelog-factory`, bot
`changelog-factory[bot]`) is installed on `changelog` only. Keep
`FACTORY_APP_ID` (`6178861`), `FACTORY_APP_CLIENT_ID` and the environment
secret `FACTORY_APP_PRIVATE_KEY` in `factory-write`. Don't give the App a
ruleset bypass or use a personal access token for these writes. The merger
asks for Contents, Pull requests and Workflows write plus Checks and Commit
statuses read. The daily canary asks for Issues write. The privacy revert
asks for Contents, Pull requests and Issues write.

Nothing uses the `factory-checks` environment, the `changelog-checks` App
or the `FACTORY_APP_MERGE_VERIFIED` variable anymore, so you can delete
them. [Issue #63](https://github.com/kivarsha/changelog/issues/63#issuecomment-7648078277)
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
remove the PR, Factory status should report it, and a second sweep should
neither requeue nor nudge that head.

## Privacy and hardening

Every push to `main` is checked against the denylist, and every pushed
commit must use a GitHub noreply address for author and committer. If
either check fails, the controller opens a revert PR labeled `factory:halt`
and `factory:privacy` and posts "privacy check failed" in Decisions without
showing what matched. Review the revert, merge it yourself, then clear the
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

## Home Mac runners

Your spare Mac (Apple silicon, macOS 27) runs pull request iOS checks
and the nightly CodeQL build and QA tour, three jobs at a time (owner
decision 2026-12-18). It only adds capacity. When the Mac is off, asleep or
busy, the jobs run on GitHub's Macs as before, and the factory doesn't need
the Mac for anything.

Jobs on the Mac get a read-only token and no secrets. TestFlight, Supabase
deploy and every other job with secrets stay on GitHub's Macs, and so do
the merge-queue checks, so nothing reaches `main` on a result from home
alone. The runners belong to the `changelog` repository only: the
organization is on the Free plan, which has no runner groups. Repository
settings already require approval before workflows from outside
contributors run (checked 2026-12-18), and interaction limits keep pull
requests to collaborators.

### Prepare the Mac

You can do this part now.

1. Put the Mac on a guest or separate network if your router has one, and
   turn on the macOS firewall.
2. In **System Settings > Users & Groups**, add a Standard user named
   `ci-runner`. Don't sign it in to an Apple Account or iCloud, don't add
   SSH keys or saved passwords, and leave Remote Login off. Use the account
   for nothing else.
3. UI tests need a logged-in desktop, so set **Automatically log in as** to
   `ci-runner`. macOS only offers automatic login with FileVault off. If you
   keep FileVault on, log in as `ci-runner` yourself after each restart;
   until you do, jobs run on GitHub's Macs.
4. Keep the lid open and the charger connected. In **System Settings >
   Battery > Options**, turn on **Prevent automatic sleeping on power
   adapter when the display is off** (or run `sudo pmset -c sleep 0
   disksleep 0`). Turn off automatic installation of macOS updates so the
   Mac doesn't restart during a run.
5. From your admin account, download Xcode 27.2 and Xcode 26.6 from
   [Apple's downloads page](https://developer.apple.com/download/all/).
   Rename them `Xcode_27.2.app` and `Xcode_26.6.app` and move both to
   `/Applications`; CI uses those exact paths. The nightly CodeQL build
   needs Xcode 26.6 because CodeQL can't read Xcode 27 builds yet.
6. Still as admin, run:

   ```sh
   sudo xcode-select -s /Applications/Xcode_27.2.app
   sudo xcodebuild -license accept
   sudo xcodebuild -runFirstLaunch
   sudo DEVELOPER_DIR=/Applications/Xcode_26.6.app/Contents/Developer xcodebuild -runFirstLaunch
   xcodebuild -downloadPlatform iOS
   sudo DevToolsSecurity -enable
   sudo dseditgroup -o edit -a ci-runner -t user _developer
   ```

   `-downloadPlatform iOS` installs the iOS 27.2 simulator for every user.
   The last two lines let `ci-runner` run UI tests without a password
   prompt.
7. Check that `DEVELOPER_DIR=/Applications/Xcode_26.6.app/Contents/Developer
   xcodebuild -version` prints Xcode 26.6 and that `xcrun simctl list
   runtimes` lists iOS 27.2. If Xcode 26.6 won't run on macOS 27, say so
   and the CodeQL build stays on GitHub's Macs.

You don't need Homebrew. `jq` ships with macOS, `python3` and `git` come
with Xcode, and CI downloads its own pinned XcodeGen.

### Register three runners

Wait until the home runner pull request is merged, because these steps
install its job hooks.

1. From your admin account, install the hooks where `ci-runner` can't
   change them:

   ```sh
   cd /tmp
   for f in job-started job-completed; do
     curl -fsSLO "https://raw.githubusercontent.com/changelog-app/changelog/main/scripts/home-runner/$f.sh"
   done
   sudo install -d -m 755 /usr/local/libexec/changelog-home
   sudo install -m 755 -o root -g wheel job-started.sh job-completed.sh /usr/local/libexec/changelog-home/
   ```

2. On GitHub, open **Settings > Actions > Runners > New self-hosted
   runner** and choose macOS, ARM64. Keep the page open: its token lasts an
   hour and registers all three runners.
3. Log in as `ci-runner`. In Terminal, run the page's download and
   checksum commands in `~/Downloads`. Then, with the token from the page:

   ```sh
   TOKEN=paste-the-token-here
   for n in 1 2 3; do
     mkdir -p ~/runners/home-$n && cd ~/runners/home-$n
     tar xzf ~/Downloads/actions-runner-osx-arm64-*.tar.gz
     ./config.sh --unattended --url https://github.com/changelog-app/changelog \
       --token "$TOKEN" --name home-$n --labels changelog-home --work _work --replace
     printf '%s\n' \
       ACTIONS_RUNNER_HOOK_JOB_STARTED=/usr/local/libexec/changelog-home/job-started.sh \
       ACTIONS_RUNNER_HOOK_JOB_COMPLETED=/usr/local/libexec/changelog-home/job-completed.sh >> .env
     ./svc.sh install && ./svc.sh start
   done
   ```

   GitHub adds the `self-hosted`, `macOS` and `ARM64` labels itself.
   `svc.sh` installs a login item, so the runners start whenever
   `ci-runner` logs in.
4. **Settings > Actions > Runners** should list home-1, home-2 and home-3
   as Idle with the `changelog-home` label. Within about 15 minutes the
   **Home runner heartbeat** workflow runs green on one of them.

To pause, run `./svc.sh stop` in each runner folder or shut the Mac down.
New jobs go to GitHub's Macs, and a job already waiting for home moves
after 10 minutes. To remove a runner for good, run `./svc.sh uninstall` in
its folder, get a removal token from the same Settings page, and run
`./config.sh remove --token <token>`.

## Install Changelog with TestFlight

Once the steps below are done, every green build of `main` goes to
TestFlight for internal testing. If a setting is missing, the TestFlight job
on `main` fails and names the setting it needs.

1. Finish enrolling in the Apple Developer Program.
2. In App Store Connect, create the app: **Apps > + > New App**, platform
   iOS, bundle ID `com.kivarsha.changelog`, name Changelog, any SKU. If the
   bundle ID isn't offered, register it first under **Certificates,
   Identifiers & Profiles > Identifiers**. In the same place, register the
   widget bundle ID `com.kivarsha.changelog.widgets`, the controls bundle ID
   `com.kivarsha.changelog.controls`, and the App Group
   `group.com.kivarsha.changelog`. Enable **App Groups** on all three App IDs
   and assign that group to each. TestFlight needs all three to sign the build.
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
   you can match a build to its run.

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

### The practice trial (after ideas 13 and 14)

Real entries stay on the phones until you finish this.

1. Install the latest TestFlight build on both phones.
2. On one phone open More > Caregivers > Try sharing with practice entries,
   then show the code. Scan it on the other phone and approve it.
3. Work through the checklist with practice entries only: start nursing while
   the other phone is open, locked, swiped closed, in Low Power Mode, in Sleep
   Focus and offline; switch sides; stop on either phone; stop on both while
   one is offline; run nursing and pumping together; undo a stop; delete an entry
   and undo; leave; remove; delete the shared log; delete an account.
4. Note roughly how long the Lock Screen timer took to appear each time, and
   anything that never showed up.
5. Tell the factory "trial passed" with your notes. That unlocks the small
   change that turns on sharing for real entries.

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
