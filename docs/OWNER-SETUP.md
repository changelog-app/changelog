# Owner setup checklist

The repository is public. Use synthetic inputs only; never put personal data,
credentials or denylist contents in repository content, logs or chat.

## Walking skeleton

1. After reviewing this revision, the coordinator runs
   `bash scripts/repo-settings/apply.sh prepare` with owner credentials, then
   `bash scripts/repo-settings/verify.sh`. Both commands use `GITHUB_REPOSITORY`
   when set, or resolve the checkout's repository through `gh`.
   In **Settings > Environments**, verify that `factory`, `factory-assign`,
   `factory-write` and `factory-checks`
   allow only the `main` branch, with no tag rules. Investigate
   any verification failures. No repository-level secrets are permitted.
2. Verify **Settings > Copilot > Copilot in the cloud** has the firewall on,
   with no extra hosts except those needed for builds. Verify agents have no
   access to environment secrets or private inputs. Workflow-run approval
   was disabled by the owner on 2026-12-11.
3. Before adding the assignment token, set `GH_AW_AGENT_TOKEN` in the
   `factory-assign` environment to a random synthetic value: `FACTORY_CANARY_`
   followed by exactly 64 lowercase hexadecimal characters. Never reuse it as a
   credential. Remove the assignment secret from `factory`. Run the
   **Synthetic factory isolation canary** workflow on `main`; it checks
   selected sandbox paths and attempts a connection to a local sink, without
   printing the values. Then dispatch it on a non-main ref and verify the
   environment policy denies the job. Inspect the run and its outputs for
   accidental exposure without repeating canary values.
4. The canary is a bounded surrogate, not a model run or proof that all
   reachable paths are clear. The planner uses `COPILOT_GITHUB_TOKEN` from
   `factory`. Keep the assignment token synthetic until the isolation review
   is complete.
5. To create the inference token, open
   [fine-grained personal access tokens](https://github.com/settings/personal-access-tokens)
   on the phone and select **Generate new token**. Select the owner's account
   and only `changelog`. Under **Account permissions**, set **Copilot Requests**
   to **Read-only**; grant no additional repository permissions. Choose an
   expiration, generate and copy it.
6. On the repository page, open **Settings > Environments > factory >
   Environment secrets** and replace `COPILOT_GITHUB_TOKEN` with the inference
   token. Do not use repository secrets. Never send the
   token in chat or paste it into an issue.
7. Set the Actions repository variable `FACTORY_PLANNER_ENABLED` to `true`;
   leave `FACTORY_ASSIGN_ENABLED` unset. Submit a synthetic idea and inspect
   the live planner run while the assignment token remains a canary. The
   `FACTORY_OWNER_LOGIN` repository variable identifies the human owner and
   defaults to `kivarsha`. The author allowlist defaults to this login unless
   `FACTORY_ALLOWED_AUTHORS` is set. Confirm the owner receives a phone
   notification for a synthetic decision brief.
8. After the live isolation review, create the separate assignment token with
   **Only select repositories** and `changelog`. Set repository permissions
   **Actions**, **Contents**, **Issues** and **Pull requests** to **Read and
   write**; **Metadata** is automatically **Read-only**. Set a 30-day expiry.
   Replace `GH_AW_AGENT_TOKEN` in `factory-assign`. Record expirations privately
   and renew both tokens before they expire.
   Then set `FACTORY_ASSIGN_ENABLED` to `true` and add a comment to the
   synthetic idea as the owner to trigger assignment. The queue defaults to
   three normal slots. Set `FACTORY_MAX_IN_FLIGHT` to a positive integer to
   change that number. When those slots are full, one item labeled
   `factory:unblocker` can use an extra slot. `FACTORY_ASSIGN_ENABLED`
   also enables the watchdog's bounded repair mentions using the same owner PAT.
9. Verify **Enable automations** is available for Agent Merge and test that
   it can repair failed CI on a same-repository PR. Agent Merge does not
   merge PRs. Verify commit authors and trailers on a synthetic test before
   relying on public agent commits; a profile display name can be personal.
10. In **Billing and licensing > Budgets and alerts**, set a $50 monthly
   Actions budget and verify whether it stops usage at the limit. Monitor
   Copilot and other AI usage separately.

Issue #7 records successful assignment. Keep the isolation steps above for
rotation and recovery; do not request the assignment token again.
Fine-grained token requirements are documented for
[assignment](https://github.github.com/gh-aw/reference/copilot-cloud-agent/#authentication)
and [inference](https://github.github.com/gh-aw/reference/auth/#copilot_github_token).

## Open the factory dashboard

Open the latest `github-pages` [deployment](https://github.com/kivarsha/changelog/deployments)
to find the factory dashboard at the current repository owner's Pages URL.
The dashboard shows work by stage, with work that needs you at the top.
Tap an item to see when it reached each recorded milestone, or follow its
GitHub link. Shipped shows the latest
five merges. Expand that list to see the rest from the last seven days.

Check the pinned **Decisions** issue for credential warnings and stalled
work. After four hours without progress, the factory posts one card for the
oldest eligible item. The card tells you when progress stopped and what the
factory checked. If both the tick chain and GitHub Actions stop, no card can
arrive. Check the dashboard's snapshot time and the latest **Factory tick**
run before treating a quiet inbox as a healthy queue.

To publish it for the first time, choose **Settings > Pages > Build and
deployment > Source > GitHub Actions**. Under **Settings > Environments**,
restrict `github-pages` to the `main` branch (no tags). Keep
`FACTORY_PRIVACY_DENYLIST` in the protected `factory` environment.
Run `factory-dashboard.yml` from `main` and wait for the deploy job.
If the privacy check fails, the previous snapshot stays up. Investigate
privately; never paste the title or denylist into a public issue.

## Answer a decision

Open the pinned **Decisions** issue and react on the comment for your idea.
👍 accepts the recommendation, 🚀 picks A, 🎉 picks B, ❤️ picks C, 👎 puts
the idea on hold, and 😕 pauses it for a question. 👀 means the factory saw
a command. It never approves work.

The source issue links to your brief. Expect one inbox mention for a
30-minute batch, or an earlier mention if a decision is urgent. The factory
checks reactions every five minutes, though GitHub may delay a run. Your
latest reaction counts. If two answers tie, remove the one you don’t want.

To answer by comment, use `/decide #34 A` or `/approve #34` in the inbox.
Substitute your source issue number. The full `kivarsha/changelog#34` reference also works.
On the source issue, use `/decide A`, `/decide B`, `/decide C` or `/approve`.
After you decide, the brief shows your choice and the date. If Copilot has
already started, putting the issue on hold won’t stop that session.
If you remove an answer and the question reopens, leave a fresh reaction
or command on the current brief. Check the source link for the full plan.

## Weekly factory digest

Set the repository Actions variable `FACTORY_CONTROLS_ISSUE` to the number
of an open controls issue and subscribe to it. On Mondays the digest links
open decisions, merged guardrail changes and any proposed fixes. Follow a
proposal's idea-form link to send it to the planner. Close the proposal
after submitting or declining it.

The first assignment token expires on 2027-01-11. Set a private calendar
reminder to renew it before then. After each renewal, replace the secret in
`factory-assign` and set `FACTORY_ASSIGNMENT_TOKEN_EXPIRES_ON` to the next
expiry (`YYYY-MM-DD`). Only the date goes in this variable and the public
digest. Never enter the token in an issue, variable or workflow input.

## Factory write credentials

The private Changelog Factory App (`changelog-factory`, bot `changelog-factory[bot]`)
is installed on `changelog` only.
Keep `FACTORY_APP_ID` (`6178861`), `FACTORY_APP_CLIENT_ID` and the environment
secret `FACTORY_APP_PRIVATE_KEY` in `factory-write`. Do not grant the App
ruleset bypass or use a personal access token for these writes.
The merger, watchdog updater and smoke recovery job request Contents, Pull requests and
Workflows write. Only the merger also requests Checks and Commit statuses
read. None of these tokens can publish the factory checks.

The separate `changelog-checks` App (`6187041`) needs only **Checks: Read
and write** and GitHub's required **Metadata: Read-only** on `changelog`.
Keep `FACTORY_CHECKS_APP_ID`, `FACTORY_CHECKS_APP_CLIENT_ID` and the secret
`FACTORY_CHECKS_APP_PRIVATE_KEY` in `factory-checks`. Control-plane review
needs `COPILOT_GITHUB_TOKEN` (Copilot Requests: read-only) in `factory-checks`;
the planner still needs it in `factory`. Remove any old copy from `factory-write`.

To rotate the key, generate a new private key in the App settings. Replace
`FACTORY_APP_PRIVATE_KEY` under **Settings > Environments > factory-write**.
Verify that the merger mints a token without a fallback warning, then delete
the old key in the App settings. If a key may have leaked, disable automation
and revoke that key immediately.

Use a fresh dispatch on `main` to check a repair. The watchdog looks for
merger fallbacks and skipped branch updates in runs created in the past hour. An older run that you
re-run keeps its original creation time; check its warning step directly.

After the controller is deployed on `main`, let it merge a fresh eligible
PR. Record that PR and its `push` run at the merge commit SHA on `main`
in [issue #63](https://github.com/kivarsha/changelog/issues/63).
Confirm the factory App performed the merge before setting the Actions variable
`FACTORY_APP_MERGE_VERIFIED` to `true` to migrate legacy auto-merge requests.
For a watchdog branch update, record the PR number, new head SHA and the
`pull_request` runs for `ci-core` and `ci-ios` at that SHA in the same issue.
An owner merge, a manual CI dispatch or a run for the previous SHA does not
verify either trigger.

## Later hardening

1. Keep interaction limits at collaborators only and renew before expiration.
   Verify secret scanning, push protection, Dependabot alerts, CodeQL and
   private vulnerability reporting.
2. Keep the four trusted checks advisory until the coordinator verifies and pins them.
   Follow the [publisher setup](../scripts/repo-settings/check-setup.txt).
   The main-only setup workflow maintains one marked comment on issue #7.
   It checks every six hours in case an automated merge did not trigger a push run.
   `bash scripts/repo-settings/verify.sh environments` checks the effective
   branch and tag settings for all four factory environments without reading secrets.
3. Keep `FACTORY_PRIVACY_DENYLIST` in `factory` environment secrets. Never
   show, print, commit or send its value.
4. After the publisher change merges, the coordinator verifies all four checks
   on the current head of a fresh synthetic control-plane PR. A PR with review
   ledger entries from the former issuer fails closed rather than getting two more rounds.
   Each check on the fresh PR must come from
   `changelog-checks` (App ID `6187041`). Link a run in [#89](https://github.com/kivarsha/changelog/issues/89).
   Then pause the merge workflow, let any running reconciliations finish, and
   cancel native auto-merge requests on open PRs before changing the rules.
   Pin all four required checks in `factory-main` to `6187041`. Never select **Any source**.
   Instead of editing the ruleset in the browser, the coordinator can review and run
   `FACTORY_CHECKS_APP_ID=6187041 bash scripts/repo-settings/apply.sh rules`.
   It keeps unrelated required contexts and their issuers. Run
   `FACTORY_CHECKS_APP_ID=6187041 bash scripts/repo-settings/verify.sh rules` after
   either setup path. Confirm GitHub blocks stale or wrong-source results
   before re-enabling the workflow. The settings scripts do not prove this behavior.
   After cutover, reduce **Checks** to **Read-only** for the `changelog-factory`
   installation on `changelog`. The merger still needs to read check results.
5. Once `main` requires any of `factory/invariants`, `factory/privacy`,
   `factory/plan-scope` or `factory/review`, the workflow expects all four
   from the same dedicated App. Test with two synthetic PRs that share a
   head: only the PR named in all four successful check runs should merge.
   Keep strict CI checks and the no-bypass rule in place. Leave merge queues
   off. GitHub's required checks apply to the commit. The controller must
   also verify that the results belong to the PR it is about to merge.
   A manual merge or another merger does not verify this PR binding.
   If reconciliation or cancellation fails, inspect open PRs for pending
   auto-merge requests before resuming.

The [transfer prep](https://github.com/kivarsha/changelog/issues/137) adds
`merge_group` runs for `ci-core` and `ci-ios`. It does not activate the merge
queue or change the ruleset. Before activating the queue, check the live
required contexts. If any `factory/*` contexts are required, leave the queue
off until the trusted issuer can check queue SHAs without losing PR binding.
Resolve open Decisions cards and planner retries before transferring the
repository. Their saved links and command targets can contain the old slug.

Signing credentials, App Store Connect and TestFlight setup follow hardening.

## Try Changelog on an iPhone

1. Open the latest successful **Unsigned iOS build** run for `main` in GitHub
   Actions. Download `Changelog-unsigned-device` and extract
   `Changelog-unsigned.ipa`. GitHub keeps the artifact for 30 days.
2. Connect your iPhone to your Mac and open [Sideloadly](https://sideloadly.io/).
   Select the phone, drop in the IPA, and click **Start** with a spare Apple ID.
   Never enter your main Apple ID. The Mac signs and installs the app; GitHub
   builds it. If prompted, trust the developer profile under **Settings >
   General > VPN & Device Management** and enable **Developer Mode** under
   **Settings > Privacy & Security**.
3. Free signing expires after 7 days. Run the install again with the same
   Apple ID to renew it. Apple allows up to 3 registered test devices per free
   account.

The current app needs no paid capabilities. Free signing cannot test remote
push, Siri entitlements, Sign in with Apple, Time Sensitive notifications,
CloudKit, or App Attest. Use a TestFlight build with those capabilities
configured when you need to test them.
