"""Public, observational tick snapshot. Never use these rows to authorize a write."""

import re
from datetime import datetime

from .trusted_reasons import CHECK_REASONS


TITLE = "Factory status"
ACTOR = "__typename login ... on Bot { databaseId }"
PROVENANCE = f"""
  title author {{ {ACTOR} }} editor {{ {ACTOR} }} lastEditedAt
  renames: timelineItems(last: 1, itemTypes: [RENAMED_TITLE_EVENT]) {{
    nodes {{ ... on RenamedTitleEvent {{ actor {{ {ACTOR} }} }} }}
  }}
"""
MARKER = "<!-- factory-status:v1 -->"
EMPTY = "—"
COLUMNS = "| Item | Head SHA | State | Reason | Since (UTC) | Waiting on | Next actor + action | Retries left | Evidence |"
RULE = "| --- " * 9 + "|"
SIGNALS = "| Signal | Observation | Evidence |"
SIGNAL_RULE = "| --- | --- | --- |"
STAMP = r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z"
COUNT = r"(?:0|[1-9][0-9]{0,9})"
HEADER = (rf"Last successful sweep: ({STAMP}|{EMPTY}) · API budget remaining: ({COUNT}|{EMPTY})"
          rf" · Slots used/cap: ({COUNT}|{EMPTY})/([1-9][0-9]{{0,8}}) \(\+1 unblocker\)")

# State, reason, waiting on, next actor and action. Never interpolate repository text.
TEMPLATES = {
    "halt": ("Halted", "Factory halt", "Owner review", "Owner: review the halt"),
    "park": ("Parked", "Factory park", "Resume condition", "Watchdog: verify the condition"),
    "reject": ("Rejected", "Factory rejected", "Owner review", "Owner: review disposition"),
    "blocked": ("Blocked", "Marked blocked", "Dependency", "Maintainer: resolve the blocker"),
    "decision": ("Decision", "Decision required", "Owner choice", "Owner: answer in Decisions"),
    "plan": ("Queued", "Plan posted", "Assignment", "Factory: verify eligibility and assign"),
    "idea": ("Planning", "No plan posted", "Plan", "Planner: check intake"),
    "plan_failed": ("Blocked", "Planning failed", "Plan review", "Maintainer: inspect the failed plan"),
    "assign": ("Assigned", "Copilot assigned", "Pull request", "Copilot: publish the change"),
    "linked": ("Assigned", "Linked pull request", "Delivery", "Factory: track the pull request"),
    "manual": ("Manual", "Outside factory queue", "Maintainer", "Maintainer: review the item"),
    "draft": ("Draft", "Draft pull request", "Implementation", "Author: finish the change"),
    "review": ("Review", "Open pull request", "Review and checks", "Factory: check merge eligibility"),
    "armed": ("Merging", "Auto-merge enabled", "Required checks", "GitHub: merge when eligible"),
    "control": ("Tracking", "Factory record", "Next sweep", "Factory: refresh the record"),
    "major": ("Review", "Major dependency update", "Approved review", "Factory: verify approval and review"),
    "major_not_started": ("Blocked", "Dependabot review not started", "Manual review", "Maintainer: inspect the PR"),
    "unknown": ("Unverified", "Inventory incomplete", "Verified data", "Tick: retry inventory"),
}
SKIPS = {
    "assign": "Assignment checks incomplete",
    "decisions": "Decision checks incomplete",
    "watchdog": "Watchdog checks incomplete",
    "dependabot": "Dependency checks incomplete",
    "retro": "Retrospective checks incomplete",
    "disabled": "Assignment disabled",
    "assign_cap": "Normal slots full",
    "assign_full": "All slots full",
    "assign_state": "Not eligible for assignment",
    "assign_halted": "Assignment halted",
    "assign_parked": "Assignment parked",
    "assign_rejected": "Assignment rejected",
    "assign_taken": "Already assigned",
    "assign_plan": "Plan not verified",
    "assign_changed": "Assignment evidence changed",
    "assign_decision": "Owner decision not verified",
    "assign_major": "Major update approval not verified",
    "assign_major_done": "Major update review already completed",
    "assign_recovery": "Session recovery permit required",
    "assign_error": "Assignment check failed",
    "watchdog_error": "Watchdog check failed",
    "merge_error": "Merge check failed",
    "stale_revision": "Revision changed during sweep",
    "checks_failed": "Required checks failed",
    "checks_waiting": "Required checks are not green",
    "session_waiting": "Copilot session not complete",
    "queue_failed": "GitHub removed this head after merge-group checks failed",
    "queue_ci-core": "Failed merge-group check: ci-core",
    "queue_ci-ios": "Failed merge-group check: ci-ios",
    "queue_unverified": "Queue history not verified",
    "queue_repair_sent": "Repair requested for this head",
    "queue_repair_limit": "No repair requests left for this pull request",
    "queue_no_receipt": "No repair request confirmed for this head",
    "planner_limit": "Planner retries exhausted",
    "runner_limit": "Runner retry limit reached",
    "repair_limit": "Repair requests exhausted",
    "repair_sent": "Repair already requested for this head",
    "decision_invalid": "Decision evidence not verified",
    "decision_error": "Decision check failed",
    "retro_error": "Retrospective check failed",
    "dependabot_error": "Dependency check failed",
    "halted": "Dependency triage halted",
    "needs_decision": "Owner approval required",
}
TRUSTED_FAILED = {f"trusted_failed_{name}": f"Trusted check failed: factory/{name}"
                  for name in ("invariants", "privacy", "plan-scope", "review")}
TRUSTED_UNVERIFIED = {"trusted_unverified": "Trusted check evidence could not be verified",
                      **{f"trusted_unverified_{name}": f"Missing, stale or unverified trusted check: factory/{name}"
                         for name in ("invariants", "privacy", "plan-scope", "review")}}
SKIPS.update(TRUSTED_FAILED | TRUSTED_UNVERIFIED)

TRUSTED_DIAGNOSTICS = {
    f"trusted_{mode}_{name.removeprefix('factory/')}:{code}":
        f"Trusted admission {mode}: {name} ({code})"
    for mode in ("warned", "blocked")
    for name, codes in CHECK_REASONS.items()
    for code in codes | {"check_pending", "check_unverified"}
}
TRUSTED_DIAGNOSTICS["trusted_blocked_evidence:state_unverified"] = "Trusted admission blocked: state_unverified"
SKIPS.update(TRUSTED_DIAGNOSTICS)

# Prefer the first actionable wait. Keep other observed skips in the reason cell.
WAITS = [
    ({"assign_full", "assign_cap"}, "Free slot", "Factory: assign after a slot opens"),
    ({"assign_plan", "planner_limit"}, "Verified plan", "Maintainer: review the plan"),
    ({"assign_decision", "decision_invalid", "assign_major", "needs_decision"},
     "Owner decision", "Owner: review the decision"),
    ({"repair_limit", "runner_limit"}, "Manual review", "Maintainer: inspect failed checks"),
    ({"queue_repair_limit"}, "Manual review", "Maintainer: inspect failed merge-group checks"),
    ({"queue_repair_sent"}, "Repair", "Copilot: repair failed merge-group checks"),
    ({"queue_failed"}, "New head", "Author: resolve failed merge-group checks"),
    ({key for key in TRUSTED_DIAGNOSTICS if key.startswith("trusted_blocked_")},
     "Trusted checks", "Factory: recheck the current PR head and base"),
    (set(TRUSTED_FAILED), "Trusted checks", "Author: resolve the failed trusted checks"),
    (set(TRUSTED_UNVERIFIED), "Trusted checks", "Factory: recheck the current PR head and base"),
    ({"checks_failed", "repair_sent"}, "Repair", "Author: resolve failed checks"),
    ({"checks_waiting"}, "Required checks", "Factory: recheck the pull request head"),
    ({"session_waiting"}, "Copilot session", "Copilot: finish the session"),
    ({"disabled"}, "Assignment configuration", "Owner: review assignment settings"),
]

# Accept previously published rows on the first sweep after upgrading. Never emit them.
RETIRED = {
    "Plan paths overlap an open pull request": ("Conflicting pull request", "Factory: recheck changed paths"),
    "Merge candidate timed out": None,
    "Another merge candidate has priority": ("Merge slot", "Factory: recheck the merge queue"),
    "Branch update credential unavailable": ("Branch update credential", "Factory: retry the protected update"),
}
QUEUE_CHECKS = {"queue_ci-core", "queue_ci-ios"}
QUEUE_CODES = QUEUE_CHECKS | {"queue_failed", "queue_repair_sent", "queue_repair_limit"}


def trusted_source(item):
    def writer(actor):
        return actor and actor["__typename"] == "Bot" and actor["databaseId"] == 41898282

    return (item and item["title"] == TITLE and writer(item["author"])
            and (not (item["lastEditedAt"] or item["editor"]) or writer(item["editor"]))
            and all(event and writer(event["actor"]) for event in item["renames"]["nodes"]))


def next_action(template, extra):
    state, _, waiting, action = TEMPLATES[template]
    if template not in {"halt", "park", "reject", "blocked", "unknown"}:
        for codes, wait, act in WAITS:
            if codes & QUEUE_CODES and template not in {"review", "armed", "draft"}:
                continue
            if any(SKIPS[c] in extra for c in codes):
                return state, wait, act
    return state, waiting, action


def stamp(value):
    if not isinstance(value, str) or not re.fullmatch(STAMP, value):
        raise ValueError("invalid status timestamp")
    datetime.strptime(value, "%Y-%m-%dT%H:%M:%SZ")
    return value


def notes(sweeps, items, bases):
    reasons, retries = {}, {}
    for controller, result in sweeps.items():
        outputs = result.get("outputs", {})
        specific = set()
        for token in outputs.get("reasons", "").split():
            n, _, code = token.partition(":")
            if re.fullmatch(r"[1-9][0-9]{0,14}", n) and controller in SKIPS:
                base, _, sha = code.partition(":")
                if base.startswith(("trusted_warned_", "trusted_blocked_")):
                    diagnostic, _, sha = sha.partition(":")
                    base = f"{base}:{diagnostic}"
                    if base not in TRUSTED_DIAGNOSTICS:
                        continue
                if base in TRUSTED_FAILED or base in TRUSTED_UNVERIFIED or base in TRUSTED_DIAGNOSTICS:
                    sha, _, target = sha.partition(":")
                    if (controller != "watchdog" or items.get(int(n), ())[:2] != ("PR", sha)
                            or not re.fullmatch(r"[a-f0-9]{40}", sha) or not re.fullmatch(r"[a-f0-9]{40}", target)
                            or target != bases.get(int(n))):
                        continue
                    code = base
                elif base in QUEUE_CODES:
                    item = items.get(int(n))
                    if base in QUEUE_CHECKS:
                        sha, _, group = sha.partition(":")
                        if not re.fullmatch(r"[a-f0-9]{40}", group):
                            continue
                    if (controller != "watchdog" or not item or item[:2] != ("PR", sha)
                            or not re.fullmatch(r"[a-f0-9]{40}", sha)):
                        continue
                    code = base
                specific.add(int(n))
                reasons.setdefault(int(n), set()).add(SKIPS.get(code, SKIPS[controller]))
        for n in outputs.get("skipped", "").split():
            if re.fullmatch(r"[1-9][0-9]{0,14}", n) and int(n) not in specific and controller in SKIPS:
                reasons.setdefault(int(n), set()).add(SKIPS[controller])
        for token in outputs.get("retries", "").split():
            match = re.fullmatch(r"([1-9][0-9]{0,14}):(planner|repair|runner|session):([012])", token)
            if match:
                retries.setdefault(int(match[1]), {})[match[2]] = match[3]
    return reasons, retries


def render(repo, items, prior, now, success, remaining, used, cap, sweeps, run_id="", assign_enabled=True,
           *, daily=None, bases=None):
    reasons, retries = notes(sweeps, items, bases or {})
    last = stamp(now) if success else prior.get("last_success")
    old = {r["number"]: r for r in prior.get("rows", [])}
    lines = [MARKER, "", f"Last successful sweep: {last or EMPTY} · API budget remaining: "
             f"{remaining if remaining is not None else EMPTY} · Slots used/cap: "
             f"{used if used is not None else EMPTY}/{cap} (+1 unblocker)", "", COLUMNS, RULE]
    for n, (kind, head, template) in sorted(items.items()):
        extra = reasons.get(n, set())
        previous = old.get(n, {})
        for stage, templates in (("assign", {"plan", "major"}), ("decisions", {"decision"}),
                                 ("watchdog", {"draft", "review", "armed", "idea", "park", "assign"})):
            result = sweeps.get(stage, {})
            if template not in templates:
                continue
            if stage == "assign" and not assign_enabled:
                extra = extra | {SKIPS["disabled"]}
            elif (result.get("result") in {"skipped", "cancelled", "failure"}
                  or "inventory" in result.get("outputs", {}).get("skipped", "").split()):
                extra = extra | {SKIPS[stage]}
        if (kind == "PR" and head and head == previous.get("head") and
                ("watchdog" not in sweeps or SKIPS["queue_unverified"] in extra or SKIPS["watchdog"] in extra)):
            # Preserve a verified failure through an incomplete read, never across heads.
            extra = extra | (set(previous["reason"].split("; ")) & {SKIPS[c] for c in QUEUE_CODES})
        if extra & {SKIPS["queue_repair_sent"], SKIPS["queue_repair_limit"]}:
            extra = extra | {SKIPS["queue_failed"]}
        elif SKIPS["queue_failed"] in extra:
            extra = extra | {SKIPS["queue_no_receipt"]}
        state, waiting, action = next_action(template, extra)
        reason = "; ".join([TEMPLATES[template][1], *sorted(extra)])
        unchanged = (previous.get("reason"), previous.get("head")) == (reason, head)
        since = previous["since"] if unchanged else now
        left = ", ".join(f"{key}: {value}" for key, value in sorted(retries.get(n, {}).items()))
        path = "pull" if kind == "PR" else "issues"
        evidence = f"https://github.com/{repo}/{path}/{n}"
        if extra and re.fullmatch(r"[1-9][0-9]{0,19}", run_id):
            evidence = previous["evidence"] if unchanged else f"https://github.com/{repo}/actions/runs/{run_id}"
        lines.append(f"| {kind} #{n} | {head or EMPTY} | {state} | {reason} | {since} | {waiting} | "
                     f"{action} | {left or EMPTY} | [View]({evidence}) |")
    sampled = now if daily is not None else prior.get("sampled")
    signals = daily if daily is not None else prior.get("signals", [])
    if sampled:
        lines += ["", f"Daily signals checked: {stamp(sampled)}", "", SIGNALS, SIGNAL_RULE]
        lines.extend(f"| {kind} | {detail} | [View](https://github.com/{repo}/{path}) |"
                     for kind, detail, path in signals)
    body = "\n".join(lines)
    parse(body, repo)  # Apply the same public schema before either publication.
    return body


def parse(body, repo):
    """Decode only canonical rows. A bot-authored issue can still be edited."""
    lines = body.splitlines()
    if (len(lines) < 6 or lines[:2] != [MARKER, ""] or lines[3:6] != ["", COLUMNS, RULE]
            or not (header := re.fullmatch(HEADER, lines[2]))):
        raise ValueError("invalid factory status header")
    last, remaining, used, cap = header.groups()
    sampled, signals = None, []
    if "" in lines[6:]:
        from .status_signals import valid

        boundary = lines.index("", 6)
        section, lines = lines[boundary + 1:], lines[:boundary]
        if (len(section) < 4 or section[1:4] != ["", SIGNALS, SIGNAL_RULE]
                or not section[0].startswith("Daily signals checked: ")):
            raise ValueError("invalid signal table")
        sampled = stamp(section[0].removeprefix("Daily signals checked: "))
        for line in section[4:]:
            match = re.fullmatch(r"\| ([^|]+) \| ([^|]+) \| \[View\]\(https://github\.com/"
                                 + re.escape(repo) + r"/([a-zA-Z0-9/_.-]+)\) \|", line)
            if not match or not valid(*match.groups()):
                raise ValueError("invalid signal row")
            signals.append(match.groups())
    rows = []
    for line in lines[6:]:
        fields = line.removeprefix("| ").removesuffix(" |").split(" | ")
        if len(fields) != 9 or not line.startswith("| ") or not line.endswith(" |"):
            raise ValueError("invalid factory status row")
        item, head, state, reason, since, waiting, action, left, link = fields
        ident = re.fullmatch(r"(Issue|PR) #([1-9][0-9]{0,14})", item)
        base, *extra = reason.split("; ")
        if (not ident or not any(base == fields[1] and fields[0] == state and
                                 ((state, waiting, action) == next_action(key, extra)
                                  or any(RETIRED.get(text) == (waiting, action) for text in extra))
                                 for key, fields in TEMPLATES.items())
                or not set(extra) <= set(SKIPS.values()) | RETIRED.keys() or not re.fullmatch(r"[a-f0-9]{40}|—", head)
                or left != EMPTY and not re.fullmatch(r"(?:planner|repair|runner|session): [012]"
                                                       r"(?:, (?:planner|repair|runner|session): [012])*", left)):
            raise ValueError("invalid factory status fields")
        kind, n = ident[1], int(ident[2])
        url = f"https://github.com/{repo}/{'pull' if kind == 'PR' else 'issues'}/{n}"
        run = re.fullmatch(r"\[View\]\((https://github\.com/" + re.escape(repo) + r"/actions/runs/[1-9][0-9]{0,19})\)", link)
        if (link != f"[View]({url})" and not run) or (rows and n <= rows[-1]["number"]):
            raise ValueError("invalid factory status evidence")
        rows.append(dict(kind=kind, number=n, head=None if head == EMPTY else head, state=state,
                         reason=reason, since=stamp(since), waiting=waiting, action=action, retries=left,
                         evidence=run[1] if run else url))
    return dict(last_success=None if last == EMPTY else stamp(last),
                remaining=None if remaining == EMPTY else int(remaining),
                used=None if used == EMPTY else int(used), cap=int(cap), rows=rows, sampled=sampled, signals=signals)
