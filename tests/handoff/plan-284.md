Factory plan (v1): QR invite, approval, join prompt (rollout idea 9)
Critic (plan-critic): Added practice-only accept guard, session-derived auth checks, server expiry plus atomic single use, local-only archive journal with resumable join, per-journal verified upgrade marker; tests for each.

Blocked by ideas 5 (`SyncTransport`, fake, `SyncPolicy`, practice journal) and 8 (Sign in with Apple); RPCs from idea 7. None in repo yet: no `SyncTransport`, no `supabase/`, no More tab. Start after all merge.

**Approach**

- App target only. `MembershipClient` protocol beside idea 5 `SyncTransport`, behind same policy gate: `createLog`, `createInvite -> (code, expiresAt)`, `acceptInvite`, `pendingMembers`, `approve`, `decline`, `myStatus`, `fetchLines`. In-memory two-phone fake mirrors RLS (pending member: status only, no lines, no approve). Thin Supabase impl calls §7 RPCs via `supabase-swift`. No new SDK.
- Auth: Sign in with Apple required before `create_log` and `accept_invite`. Acting user always `auth.uid()` from session, never `caregiverID`.
- Flag off (`SyncPolicy.realDataEnabled == false`): create only `practice: true` logs; practice journal only. Additive migration: `accept_invite(..., practice bool)` rejects mismatch with `logs.practice` before consuming code. Flag-off phone can't consume, join, or fetch a real log.
- More tab (`ellipsis`) &gt; Caregivers. Owner: "Try sharing with practice entries" &gt; sign in &gt; display name (1-40, trimmed) &gt; `create_log` &gt; "Invite partner" shows QR.
- QR: CoreImage `CIQRCodeGenerator`, payload = invite code only (no URL, log ID, name). Countdown from server `expires_at`. Expired: "Code expired" + "New code". Code in memory only; never persisted, logged, or in Diagnostics.
- Redemption atomic in one statement: hash match, `expires_at > now()`, `consumed_by is null`, consume, insert `pending` member. Second accept fails.
- Partner: Caregivers &gt; "Join a partner's log" &gt; VisionKit `DataScannerViewController` (QR only, `NSCameraUsageDescription`) &gt; strict parse (length + base64url, else "This isn't a Changelog invite") &gt; sign in &gt; display name &gt; accept &gt; "Waiting for approval". Refresh on foreground, pull to refresh.
- Owner: "Partner wants to join" &gt; Approve (`approve_member`) / Decline (`remove_member`).
- Join prompt: Core pure `JoinSummary(entries:)` -&gt; visible count + first/last day; issue copy, "Add" / "Archive".
  
  - Pending join + choice persisted; survives relaunch without rescan. Until approval and explicit Add, pre-join history stays out of upload source (even count zero).
  - Add: `fetchLines` -&gt; `Journal.merge` (idea 3; dedupe by ID, conflicts counted, never overwrite); local IDs pending for idea 10.
  - Archive: move pre-join history to verified local-only archive journal outside upload source (staged rewrite, read-back verify), then start shared journal and merge log lines. Display per decision below.
- First opt-in: §2.1 staged upgrade (idea 3 helper) on journal being shared. Upgrade marker keyed per journal file, set only after verified replace. Failure: stop, "Couldn't set up sharing. Your entries are safe on this iPhone.", no RPC.
- "Saved"/"Added" only after verified local write; never "Synced" before idea 10.
- Docs: pebble-spec (More tab, Caregivers copy, Today `person.2` target), ARCHITECTURE, THREAT-MODEL (camera, code handling, practice guard), sync-design §5/§7 (Archive, `accept_invite` practice arg). Cite owner receipt in ADR 0017 amendment if needed.

- [ ] Architecture/simplicity: policy-gated `MembershipClient` with fake mirroring RLS; `JoinSummary` pure Core; reuse idea 3 merge, staged rewrite, upgrade; one additive migration only.
- [ ] Design/accessibility: Pebble Caregivers screens; QR VoiceOver label "Invite code for your partner, expires in 9 minutes" plus text countdown; Dynamic Type to AX5; states in words; light, dark, night.
- [ ] Security/privacy: QR code only, memory only; atomic single use with server expiry; session-derived identity; pending member reads nothing; flag-off phone can't join real log; pre-join history never uploadable without approval + Add.
- [ ] Test: pgTAP expired code, double accept, practice mismatch, pending self-approve and read denied; Core `JoinSummary`; UI tests (fake transport, fake scanner): create, invite, expire, accept, approve, decline, Add, Archive, relaunch mid-join, practice-then-real upgrade, interrupted upgrade; synthetic screenshots; stop after two red CI rounds; the weekly retro must flag the stalled change.

```json
{
  "architecture": "Policy-gated MembershipClient in App beside idea 5 SyncTransport, in-memory fake mirroring RLS, thin supabase-swift RPC impl. JoinSummary pure Core. Reuse idea 3 merge, staged rewrite and v2 upgrade. One additive migration adds practice check to accept_invite. Archive = verified local-only journal outside upload source.",
  "design": "More tab, Caregivers screens per Pebble. QR with VoiceOver label and text countdown from server expiry. Scanner, waiting for approval, approve or decline, join prompt with issue copy. Dynamic Type to AX5, all states in words, light, dark and night screenshots.",
  "security": "QR holds only invite code, kept in memory, never logged. Redemption atomic: unexpired, unconsumed, single use. Sign in required; identity from auth.uid(). Pending member sees status only. Flag-off phone cannot consume or join a real log. Pre-join history stays out of upload source until approval and explicit Add.",
  "test": "pgTAP: expired code, double accept, practice mismatch, pending self-approve and line read denied. Core JoinSummary tests. UI tests with fake transport and fake scanner for create, invite, expiry, accept, approve, decline, Add, Archive, relaunch mid-join, practice-then-real upgrade, interrupted upgrade. Synthetic screenshots. Stop after two red CI rounds; the weekly retro must flag the stalled change.",
  "risk": "high",
  "decision_needed": true,
  "question": "After Archive, should the archived entries still show on that iPhone's timeline?",
  "options": [
    "Show them, marked only on this iPhone",
    "Hide them and keep the file for export"
  ],
  "recommendation": "B"
}
```

> Generated by [Factory Planner](https://github.com/changelog-app/changelog/actions/runs/49653513572) for #284 · copilot · \~82 AIC · ⌖ \~21 AIC · ⊞ 7.6K · [history](https://github.com/search?q=repo%3Achangelog-app%2Fchangelog+%22gh-aw-workflow-call-id%3A+changelog-app%2Fchangelog%2Ffactory-planner%22&type=issues)

<!-- gh-aw-workflow-call-id: changelog-app/changelog/factory-planner -->

<!-- gh-aw-agentic-workflow: Factory Planner, engine: copilot, id: 49653513572, workflow_id: factory-planner, run: https://github.com/changelog-app/changelog/actions/runs/49653513572 -->

<!-- gh-aw-execution: {"version":1,"repo_id":"1492411414","repository":"changelog-app/changelog","aw_workflow_id":"factory-planner","run_id":"49653513572","run_attempt":"1","run_url":"https://github.com/changelog-app/changelog/actions/runs/49653513572","publishing_job":{"key":"safe_outputs","check_run_id":"152938542267"}} -->
