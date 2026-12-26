"""Reconcile native queue entries against live, independently issued evidence."""

from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import time
from urllib.parse import quote

from scripts import ci_flow, ci_paths

from . import design, diagnose, guardrail_report, health_cards, review, selffix
from .owner_identity import is_owner
from .watchdog import FIXES, LINKS, newest


holds = {"factory:halt", "factory:parked", "needs:decision", "factory:major-pending", "factory:rejected",
         "blocked", "factory:blocked", "factory:stalled"}
errors = (ValueError, KeyError, TypeError, RuntimeError, AttributeError, IndexError, OSError)

def gh(*args, issue=False, codes=(0,)):
    env = os.environ | {"GH_TOKEN": issue_token} if issue else os.environ
    result = subprocess.run(["gh", *args], env=env, capture_output=True, text=True)
    if args[:2] == ("pr", "checks") and result.returncode == 1 and not result.stdout.strip():
        if re.match(r"no (required )?checks reported on ", result.stderr):
            return "[]"
        raise RuntimeError("Cannot verify required checks")
    if result.returncode not in codes:
        raise RuntimeError("GitHub operation failed")
    return result.stdout

def api(path, *, pages=False, issue=False):
    if not pages:
        return json.loads(gh("api", f"repos/{repo}/{path}", issue=issue))
    groups = json.loads(gh("api", "--paginate", "--slurp", f"repos/{repo}/{path}", issue=issue))
    if not isinstance(groups, list) or not groups or not all(type(page) is list for page in groups):
        raise ValueError("Invalid pages")
    return [row for page in groups for row in page]

def queue_rules():
    rules = api("rules/branches/main", pages=True)
    checks = [c for r in rules if r["type"] == "required_status_checks"
              for c in r["parameters"]["required_status_checks"]]
    return checks if {"ci-core", "ci-ios"} <= {c["context"] for c in checks} else []

def required(n):
    raw = gh("pr", "checks", str(n), "--repo", repo, "--required", "--json", "name,state", codes=(0, 1, 8))
    checks = json.loads(raw)
    if not isinstance(checks, list) or not all(type(c["state"]) is str and type(c["name"]) is str for c in checks):
        raise ValueError("Invalid required checks")
    return checks

def red(checks):
    pending = {"SUCCESS", "EXPECTED", "PENDING", "QUEUED", "IN_PROGRESS", "WAITING", "REQUESTED", "SKIPPED", "NEUTRAL"}
    return any(c["state"] not in pending for c in checks)

def check_runs(head):
    pages = json.loads(gh("api", "--paginate", "--slurp",
                          f"repos/{repo}/commits/{head}/check-runs?filter=latest&per_page=100"))
    if (not pages or type(pages) is not list or
            any(type(page["total_count"]) is not int or page["total_count"] != pages[0]["total_count"]
                or type(page["check_runs"]) is not list for page in pages)):
        raise ValueError("Invalid check run pages")
    runs = [c for page in pages for c in page["check_runs"]]
    if (len(runs) != pages[0]["total_count"] or any(type(c["id"]) is not int or c["id"] < 1 for c in runs)
            or len({c["id"] for c in runs}) != len(runs)):
        raise ValueError("Incomplete check run pages")
    return newest(runs)

def timer_red(head):
    """#598: the optional ci-ios-timer really failed on `head` (it ran and went red). Unacquired (cancelled, #588) and
    running captures never hold admission."""
    return any(c["name"] == "ci-ios-timer" and c["app"]["id"] == 15368 and c["status"] == "completed"
               and c["conclusion"] in {"failure", "timed_out", "action_required"} for c in check_runs(head))

def core_passed(head, checks):
    """ci-core passed on `head` and nothing there is red: a red check brings another push, which needs its own review."""
    runs = {c["name"]: c for c in check_runs(head) if c["app"]["id"] == 15368 and c["status"] == "completed"}
    return not red(checks) and "ci-core" in runs and runs["ci-core"]["conclusion"] == "success" and not any(
        runs[name]["conclusion"] in {"failure", "timed_out", "action_required"}
        for name in (*SHARDS["ci-ios"], "ci-ios-timer") if name in runs)

# Owner 2026-12-15: ci-ios skips on PRs and merge groups touching no app, test or build path (scripts/ci_paths.py).
SKIPPABLE = {"ci-ios"}
# Coordinator 2026-12-16: required ci-ios gates two macOS shards and fails when either does, starved or not.
SHARDS = {"ci-ios": ("ci-ios-test", "ci-ios-screens")}

def green(head, rules, checks):
    if {r["context"] for r in rules} - {c["name"] for c in checks} or any(
            c["state"] != "SUCCESS" and not (c["state"] == "SKIPPED" and c["name"] in SKIPPABLE) for c in checks):
        return False
    runs = check_runs(head)
    for rule in rules:
        issuer = rule.get("integration_id")
        matches = [c for c in runs if c["name"] == rule["context"] and
                   (issuer in (None, -1) or c["app"]["id"] == issuer)]
        ok = {"success", "skipped"} if rule["context"] in SKIPPABLE else {"success"}
        if (not matches and issuer not in (None, -1) or
                any(c["status"] != "completed" or c["conclusion"] not in ok for c in matches)):
            return False
    return True

def labels(p):
    return {label["name"] for label in p["labels"]}

def managed(p):
    u = p["user"]
    return (u["type"] == "Bot" and u["id"] == 198982749 or
            u["type"] == "User" and u["login"] in allowed and
            any(a["id"] == 198982749 for a in p["assignees"]))

SHARED = re.compile(r"<!-- factory-ci-shared:v1:([1-9]\d*):([a-f0-9]{40}):([1-9]\d*) -->\Z")

def refresh_shared(n, head):
    """#552/#553 (coordinator 2026-12-23): `stop` held this head for `main`'s own failure (bot marker). Once that fix
    idea closed as completed, update the branch once (expected head guards a racing push), so CI tests the fixed main;
    a re-run would reuse the old merge commit. Not completed, already done, or the update refused → nothing. A PR restarted
    for its full failure list (parking.resume_stalled) gets the same update."""
    comments = api(f"issues/{n}/comments?per_page=100", pages=True)
    def bot(c):
        return (c.get("user") or {}).get("id") == 41898282 and c.get("created_at") == c.get("updated_at")
    found = [m for c in comments if bot(c) and (m := SHARED.search(c["body"])) and int(m[1]) == n and m[2] == head]
    done = f"<!-- factory-ci-refreshed:v1:{n}:{head} -->"
    restarted = diagnose.since_restart(comments)[0] == head
    if not (found or restarted) or any(bot(c) and c["body"].endswith(done) for c in comments):
        return False
    if not restarted:
        idea = api(f"issues/{int(found[-1][3])}")
        if idea.get("state") != "closed" or idea.get("state_reason") != "completed":
            return False
    try:
        gh("api", "--method", "PUT", f"repos/{repo}/pulls/{n}/update-branch", "-f", f"expected_head_sha={head}")
    except RuntimeError:
        return False  # Conflict or moved head: conflict repair or the new head's CI takes over.
    issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
        ("CI no longer stops at the first failure here" if restarted else f"`main`'s fix (#{int(found[-1][3])}) merged")
        + f", so the factory updated this branch; CI runs again.\n\n{done}")})
    return True

def closing_refs(n):
    links = json.loads(gh("pr", "view", str(n), "--repo", repo, "--json", "closingIssuesReferences"))
    return {(i["repository"]["owner"]["login"] + "/" + i["repository"]["name"]).lower() + f"#{int(i['number'])}"
            for i in links["closingIssuesReferences"]}

def suffix_parts(body):
    """Numbers on generated `- Part of #N` suffix lines: Copilot can't edit its suffix, so only `demote` writes them."""
    return {int(m) for m in re.findall(r"(?m)^- Part of #([1-9]\d*)$", body.split(SUFFIX)[1])} if body.count(
        SUFFIX) == 1 else set()

def closing_mismatch(n, p):
    """#323's prose "once their blockers close: #292" closed #292 on merge (coordinator 2026-12-16). GitHub's
    closing references must be exactly the explicit `Fixes #N` lines; a factory-only PR closes nothing. #613
    (2026-12-23): a demoted suffix line may still carry Copilot's Development link until `demote` removes it; the
    delivery gate holds that PR meanwhile. Returns the references that differ."""
    refs, body = closing_refs(n), p.get("body") or ""
    fixes = {f"{repo.lower()}#{int(m)}" for m in FIXES.findall(body)}
    parts = {f"{repo.lower()}#{m}" for m in suffix_parts(body)} if managed(p) else set()
    return sorted(ref.replace(f"{repo.lower()}#", "#") for ref in (fixes - refs) | (refs - fixes - parts))

DEVICE_CHECKS = Path(".github/factory/device-checks.json")

def device_issues():
    """Ideas whose last proof is an owner device check (ADR 0022): a merge never closes them; a passed check does."""
    try:
        return {int(c["issue"]) for c in json.loads(DEVICE_CHECKS.read_text(encoding="utf-8"))["checks"]}
    except FileNotFoundError:
        return set()

FINAL = "<!-- factory-delivery-final:v1:{} -->"
EPOCH = datetime(1970, 1, 1, tzinfo=timezone.utc)

def settled_at(head, rules, checks):
    """When this head's required checks last completed, all green (the critic's final evidence: captures), else None."""
    if red(checks) or not green(head, rules, checks):
        return None
    contexts = {r["context"] for r in rules}
    return max((review.timestamp(c["completed_at"]) for c in check_runs(head)
                if c["name"] in contexts and c.get("completed_at")), default=EPOCH)

def delivery_gate(n, head, p, settled=lambda: EPOCH):
    """Owner 2026-12-23 (coordinator relay): a merge may complete an idea only when a full critic review of this very
    head reports it `complete` (`Delivery:`, source criteria verified, nothing cut). Live same-repo closing refs only.
    No verdict for this head (new head after a complete one, e.g. a scope deletion) → one re-review; a verdict from
    before `Delivery:` → one re-check; both wait at most review.WAIT. #631/#626 (coordinator 2026-12-23): a verdict
    that holds an idea acts only on final evidence: it waits while required checks run, and if it predates their
    green completion (judged before the captures existed) → one re-review of this head, same wait. Code may still
    merge (fail-open): unconfirmed closers are demotable on Copilot PRs and held on local ones.
    Returns (held, demotable, waiting)."""
    prefix, task = f"{repo.lower()}#", design.bound_task(api, p)
    closes = sorted(int(r[len(prefix):]) for r in closing_refs(n) if r.startswith(prefix) and r != f"{prefix}{task}")
    if not closes:
        return [], [], False
    comments = api(f"issues/{n}/comments?per_page=100", pages=True)
    found = [r for r in [*review.rounds(comments), *(review.strict_rounds(comments, last=True) or [])] if r[0] == head]
    mine, pending = [r[2] for r in review.verdicts(found)], any(r[1] == "pending" for r in found)
    mark = review.partial_mark(head, mine[-1] if mine else None)
    partial = any(review.bot(c) and c["body"] == mark for c in comments)
    # The last review ends the critic's work on this PR: what it left unconfirmed stays unconfirmed.
    can_ask = not review.spent(comments) and not review.strict_rounds(comments, last=True)
    report = review.delivery(mine[-1]["body"]) if mine else None
    devices = device_issues()
    if report is not None and not partial:
        held = [m for m in closes if report.get(m) != "complete" or m in devices]
        done = settled() if held else EPOCH
        if done is None:
            return closes, [], True  # CI first: its result and captures are the evidence.
        judged = review.timestamp(mine[-1]["created_at"])
        final = [review.timestamp(c["created_at"]) for c in comments if review.bot(c) and c["body"] == FINAL.format(head)]
        if held and not final and judged < done and can_ask:
            if not conflicting(n):
                issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": FINAL.format(head)})
                review.request(repo, n, head, issue_write)
            return closes, [], True
        if held and final and judged < final[-1] and pending:
            return closes, [], True
        return held, [m for m in held if report.get(m) in ("partial", "device", "complete")], False
    recheck = f"<!-- factory-delivery-recheck:v1:{head} -->"
    rechecked = any(review.bot(c) and c["body"] == recheck for c in comments)
    if not partial and can_ask and (not found or mine and not rechecked):
        if not conflicting(n):
            if mine:
                issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": recheck})
            review.request(repo, n, head, issue_write)
        return closes, [], True
    if not partial and pending:
        return closes, [], True
    named, vague = review.partial(mine[-1]["body"]) if mine else (set(), False)
    if not managed(p) or vague and not named:
        return closes, [], False
    return closes, [m for m in closes if m in named or not named], False

SUFFIX = "<!-- START COPILOT CODING AGENT SUFFIX -->"
CLOSER = r"(?i)\b(?:close[sd]?|fix(?:e[sd])?|resolve[sd]?)\b[ :`-]*#{}\b"

LINKED = """query($owner:String!,$name:String!,$n:Int!){repository(owner:$owner,name:$name){pullRequest(number:$n){
 id closingIssuesReferences(first:25,userLinkedOnly:true){nodes{id number repository{nameWithOwner}}}}}}"""
UNLINK = ("mutation($issue:ID!,$pr:ID!){removeCloseIssueReferences(input:{issueId:$issue,pullRequestIds:[$pr]})"
          "{issue{number}}}")
LINK_NOTE = "<!-- factory-closing-link:v1:{}:{} -->"

def unlink(n, numbers):
    """#613, #612, #605 (2026-12-23): Copilot links the idea it was assigned under Development, and that link closes
    it on merge whatever the body says. Remove only this PR's manual links to `numbers` with GitHub's
    `removeCloseIssueReferences`; keyword links and other issues stay. False when GitHub refuses."""
    owner, name = repo.split("/")
    pr = json.loads(gh("api", "graphql", "-f", f"query={LINKED}", "-f", f"owner={owner}", "-f", f"name={name}",
                       "-F", f"n={int(n)}"))["data"]["repository"]["pullRequest"]
    for node in pr["closingIssuesReferences"]["nodes"]:
        if node["repository"]["nameWithOwner"].lower() == repo.lower() and node["number"] in numbers:
            try:
                gh("api", "graphql", "-f", f"query={UNLINK}", "-f", f"issue={node['id']}", "-f", f"pr={pr['id']}",
                   issue=True)
            except RuntimeError:
                return False
    return True

def demote(n, head, numbers):
    """#587, #613 (coordinator 2026-12-23): Copilot can't edit the closing line it generates. For closers the delivery
    gate may not complete, the App rewrites only those generated `- Fixes #N` suffix lines to `- Part of #N`, then
    removes Copilot's Development link to each N. Done only once GitHub's closing refs drop them. Never adds a
    closer or touches other text or links. Doubt (another closer in body or commits, body or head moved, not one
    suffix line) changes nothing → False, hold stays visible. GitHub refused the unlink → one note per head, None."""
    p = api(f"pulls/{n}")
    body = p.get("body") or ""
    if p["head"]["sha"] != head or body.count(SUFFIX) != 1:
        return False
    top, suffix = body.split(SUFFIX)
    lines = suffix.split("\n")
    messages = [c["commit"]["message"] for c in api(f"pulls/{n}/commits?per_page=100", pages=True)]
    for m in numbers:
        own = (f"- Fixes #{m}", f"- Part of #{m}")
        if (sum(lines.count(x) for x in own) != 1 or re.search(CLOSER.format(m), top)
                or any(re.search(CLOSER.format(m), x) for x in lines if x not in own)
                or any(re.search(CLOSER.format(m), x) for x in messages)):
            return False
    new = top + SUFFIX + "\n".join(f"- Part of #{x[len('- Fixes #'):]}" if x in {f"- Fixes #{m}" for m in numbers}
                                   else x for x in lines)
    if new != body:
        live = api(f"pulls/{n}")
        if live["head"]["sha"] != head or (live.get("body") or "") != body:
            return False
        gh("api", "--method", "PATCH", f"repos/{repo}/pulls/{n}", "-f", f"body={new}")
        if (api(f"pulls/{n}").get("body") or "") != new:
            return False
    refs = ", ".join(f"#{m}" for m in numbers)
    unlinked = unlink(n, numbers)
    if {f"{repo.lower()}#{m}" for m in numbers} & closing_refs(n):
        if unlinked:
            return False
        marker = LINK_NOTE.format(head, ",".join(str(m) for m in numbers))
        if not any((c.get("user") or {}).get("id") == 41898282 and marker in (c["body"] or "")
                   for c in api(f"issues/{n}/comments?per_page=100", pages=True)):
            issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
                f"Still held: GitHub refused to remove this pull request's Development link to {refs}, which closes "
                f"{'it' if len(numbers) == 1 else 'them'} on merge whatever the description says. Unlink it under "
                f"Development; the factory re-checks on its next pass.\n\n{marker}")})
        return None
    issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
        f"{refs} no longer {'closes' if len(numbers) == 1 else 'close'} on merge: the generated closing line reads "
        "`Part of` and Copilot's Development link is removed. The factory review didn't confirm every acceptance "
        "criterion on this head, or a device check verifies it after a TestFlight build. The idea stays open; "
        "anything left becomes one follow-up idea after merge."
        f"\n\n<!-- factory-closing-demoted:v1:{head}:{','.join(str(m) for m in numbers)} -->")})
    return True

def task_only(n, p):
    """ADR 0020: a bot-bound design PR closes exactly its task, live (Astra on #675: an idea closer added at the final
    read, or a Development link that survived `Part of`, enqueued with the idea)."""
    bound = design.binding(api(f"issues/{n}/comments?per_page=100", pages=True))
    if bound is None:
        return True
    if not isinstance(bound, tuple):
        return False
    task, idea = bound
    return (design.task_idea(api(f"issues/{task}")) == idea
            and {int(m) for m in FIXES.findall(p.get("body") or "")} == {task}
            and closing_refs(n) == {f"{repo.lower()}#{task}"})

BLOCKER = "<!-- factory-admission-blocker:v1:{}:{}:{} -->"
STUCK = {
    # #587 (2026-12-22): Copilot can't edit the closing line it generates at the end of its description.
    "partial_delivery": "Still held: after the description round this pull request still completes {refs} on merge, "
                        "and the factory review didn't confirm every acceptance criterion here. Copilot can't edit the "
                        "closing line it generates, so a person needs to change it to `Part of` with what remains, or "
                        "Copilot finishes the plan. The factory re-checks on its next pass.",
    "batch_incomplete": "Still held: after the description round the description still doesn't name {refs}, batched "
                        "into this task. Add a `Fixes` line for each finished idea or a `Part of` line with what "
                        "remains. The factory re-checks on its next pass.",
}

def say_once(n, marker, text):
    if not any((c.get("user") or {}).get("id") == 41898282 and marker in (c["body"] or "")
               for c in api(f"issues/{n}/comments?per_page=100", pages=True)):
        issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": f"{text}\n\n{marker}"})

def scope_note(n, head):
    """One note per head on a self-fix PR held for files outside its idea's list (ADR 0024); nothing releases it but
    a head inside the list."""
    say_once(n, selffix.SCOPE.format(head), f"Held at `{head[:7]}`: this self-fix changes files outside its idea's list. "
                                            "Keep the change inside that list, or a person takes it over.")

HELD = "<!-- factory-held:v1:{}:{} -->"
WAY_OUT = {
    "closing_mismatch": "GitHub's closing links and the `Fixes` lines in the description differ on {refs}. Give every issue "
                        "this pull request finishes its own line that starts with `Fixes #N`. Reword any other text that "
                        "closes one, such as `close: #N`, and unlink it under Development.",
    "batch_incomplete": "the description doesn't name {refs}, which this work also covers. Add a line that starts with "
                        "`Fixes #N` if it is finished, or `Part of #N` if something remains.",
    "partial_delivery": "merging would close {refs}, but the factory review didn't confirm all of its plan, or a device "
                        "check comes later. Change `Fixes` to `Part of` in the description to merge what is here, or push "
                        "what is missing.",
    "conflict": "this version conflicts with `main`. Merge `main` into the branch and push; the factory review waits for that.",
}

def held_note(n, p, code, refs=()):
    """A person's pull request that waits for its author: the reason and the way out, once per version and reason (#749
    waited 150 minutes without a word). Copilot's get a round from repair instead."""
    if not managed(p) and p["user"]["type"] == "User" and not p["draft"]:
        say_once(n, HELD.format(p["head"]["sha"], code), "Held: " + WAY_OUT[code].format(refs=", ".join(refs)))

def blocker(n, head, code, numbers):
    """Admission's last builder-fixable blocker, once per head and code: repair turns it into one body-only
    `@copilot` round (owner credential). Still held after a Copilot session that followed that round: one visible
    note, never a release (coordinator 2026-12-23). Repeated sweeps post nothing more."""
    comments = api(f"issues/{n}/comments?per_page=100", pages=True)
    body = BLOCKER.format(head, code, ",".join(str(int(x)) for x in numbers))
    def mine(c):
        return (c.get("user") or {}).get("id") == 41898282 and c["created_at"] == c["updated_at"]
    if not any(mine(c) and c["body"] == body for c in comments):
        issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": body})
        return
    asked = [c["created_at"] for c in comments if is_owner(c.get("user") or {})
             and f"<!-- factory-blocker-fix:v1:{head}:{code} -->" in c["body"]]
    stuck = f"<!-- factory-blocker-stuck:v1:{head}:{code} -->"
    if not asked or any(mine(c) and c["body"].endswith(stuck) for c in comments):
        return
    timeline = api(f"issues/{n}/timeline?per_page=100", pages=True)
    ended = [e for e in timeline if (e.get("performed_via_github_app") or {}).get("id") == ci_flow.COPILOT_APP
             and e.get("event") in ci_flow.SESSION_ENDS and (e.get("created_at") or "") > asked[-1]]
    if ended and not ci_flow.working(timeline):
        refs = ", ".join(f"#{int(x)}" for x in numbers)
        issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": f"{STUCK[code].format(refs=refs)}\n\n{stuck}"})

def batch_gap(n, p):
    """#352 closed host #299 with `Fixes #299` only; partner #346 stayed open and, its host closed, would have
    re-entered FIFO as a duplicate build (coordinator 2026-12-16). Every open idea batched into a linked host
    needs its own `Fixes #P` or `Part of #P` line. Partners mention the host, so its timeline lists them."""
    body = p.get("body") or ""
    named, missing = {int(m) for m in LINKS.findall(body)}, set()
    for host in sorted(named):
        marker = f"Batched into #{host}'s Copilot task (factory).\n\n<!-- factory-batch:v1:{host} -->"
        for event in api(f"issues/{host}/timeline?per_page=100", pages=True):
            source = (event.get("source") or {}).get("issue") or {}
            # Partners are planned ideas; the label skips status issues like #147 and their long comment lists.
            if (event.get("event") != "cross-referenced" or "pull_request" in source or source.get("state") != "open"
                    or (source.get("repository") or {}).get("full_name", "").lower() != repo.lower()
                    or "plan:posted" not in {label["name"] for label in source.get("labels", [])}
                    or int(source["number"]) in named):
                continue
            if any(is_owner(c["user"]) and c["created_at"] == c["updated_at"] and c["body"] == marker
                   for c in api(f"issues/{int(source['number'])}/comments?per_page=100", pages=True)):
                missing.add(int(source["number"]))
    return sorted(missing)

def local_idea(p):
    """Coordinator 2026-12-16: local idea PRs get the build critic. An allowlisted human's PR without Copilot whose
    body closes exactly one open idea with a posted plan (#278, #279 built on the owner's laptop)."""
    u = p["user"]
    if managed(p) or u["type"] != "User" or u["login"] not in allowed:
        return False
    links = FIXES.findall(p.get("body") or "")
    if len(links) != 1:
        return False
    issue = api(f"issues/{int(links[0])}")
    return "pull_request" not in issue and issue["state"] == "open" and "plan:posted" in labels(issue)

# Owner 2026-12-17: always latest. The factory App's model bump PR (factory-models.yml) changes pins only; ci-core
# recompiles every lock from its .md, so a lock can't carry anything the pins don't produce.
MODEL_FILES = {".github/factory/models.yml", *(f".github/workflows/factory-{w}.{ext}"
               for w in ("planner", "review", "diagnose", "qa-judge") for ext in ("md", "lock.yml"))}
MODEL_LINE = re.compile(r"[-+](?:\s*model: |  (?:opus|sonnet|astra|sol): )[a-z0-9][a-z0-9.?=-]*")
# factory-review.md picks one of two pins in one line; a bump replaces that line and only its versions.
REVIEW_PINS = re.compile(r"(?m)^-(  model: \$\{\{ inputs\.mode == 'last' && 'gpt-)[\d.]+(-astra' \|\| 'claude-sonnet-)[\d.]+(' \}\})\n"
                         r"\+\1[\d.]+\2[\d.]+\3$")

def model_bump(p):
    if not (p["user"]["type"] == "Bot" and p["user"]["id"] == 368122559 and p["head"]["ref"].startswith("factory/models-")):
        return False
    files = api(f"pulls/{p['number']}/files?per_page=100", pages=True)
    if not files or any(f["filename"] not in MODEL_FILES or f["status"] != "modified" for f in files):
        return False
    for f in files:
        if f["filename"].endswith(".lock.yml"):
            continue
        diff = f.get("patch") or ""
        if f["filename"] == ".github/workflows/factory-review.md":
            diff = REVIEW_PINS.sub("-model: old", diff, count=1)
        lines = [line for line in diff.splitlines() if line[:1] in "+-"]
        if not lines or not all(MODEL_LINE.fullmatch(line) for line in lines):
            return False
    receipt = f"<!-- factory-models-ready:v1:{p['head']['sha']} -->"
    return any(c["user"]["id"] == 41898282 and c["created_at"] == c["updated_at"] and c["body"] == receipt
               for c in api(f"issues/{p['number']}/comments?per_page=100", pages=True))

def authorized(p):
    u, tags = p["user"], labels(p)
    if u["type"] == "Bot" and u["id"] == 368122559:
        return model_bump(p)
    if u["type"] == "Bot" and u["id"] == 49699333:
        receipt = f"<!-- factory-dependabot-ready:v2:{p['head']['sha']} -->"
        return "factory:dependabot-ready" in tags and any(
            c["user"]["id"] == 41898282 and c["created_at"] == c["updated_at"] and c["body"] == receipt
            for c in api(f"issues/{p['number']}/comments?per_page=100", pages=True))
    return managed(p) or u["type"] == "User" and u["login"] in allowed

def same(p, head):
    return (p["state"] == "open" and p["base"]["ref"] == "main" and
            (p["head"]["repo"] or {}).get("full_name") == repo and p["head"]["sha"] == head)

def pushed(p):
    """Time of the push that produced the live head, or None when GitHub kept no record."""
    ref = "refs/heads/" + p["head"]["ref"]
    rows = api("activity?direction=desc&per_page=1&ref=" + quote(ref, safe=""))
    if not rows:
        return None
    [activity] = rows
    if activity["ref"] != ref or activity["after"] != p["head"]["sha"]:
        raise ValueError("Cannot verify current head push")
    return datetime.fromisoformat(activity["timestamp"])

def version_at(p, when, default):
    """The version this branch had at `when`; `default` when GitHub's newest 100 pushes don't go back that far."""
    ref, head = "refs/heads/" + p["head"]["ref"], p["head"]["sha"]
    rows = [row for row in api("activity?direction=desc&per_page=100&ref=" + quote(ref, safe="")) if row["ref"] == ref]
    if rows and rows[0]["after"] != head:
        raise ValueError("Cannot verify current head push")
    for row in rows:
        if datetime.fromisoformat(row["timestamp"]) <= when:
            return head
        head = row["before"]
    return default

def session_mark(event):
    """#409 20:08Z: a session that died ends with `copilot_work_finished_failure`; that still ends it (parity)."""
    return "copilot_work_finished" if event == "copilot_work_finished_failure" else event


def finished(n, p):
    events = api(f"issues/{n}/timeline?per_page=100", pages=True)
    work = sorted((e for e in events if e["event"].startswith("copilot_work_")), key=lambda e: e["created_at"])
    if not work or len(work) % 2:
        return False
    times = [datetime.fromisoformat(e["created_at"]) for e in work]
    if (any(e["performed_via_github_app"]["id"] != 1143301 or
            session_mark(e["event"]) != ("copilot_work_finished" if i % 2 else "copilot_work_started")
            for i, e in enumerate(work)) or any(a >= b for a, b in zip(times, times[1:]))):
        return False
    if work[-1]["event"] != "copilot_work_finished":
        return False  # Died (`_failure`) or unknown end: inactive, never done. Wait for a later success (#409).
    # A push after the last session (owner fix, conflict merge: #253) is fine; only a running session or a
    # pending @copilot request waits.
    if pushed(p) is None:
        return False
    inline = api(f"pulls/{n}/comments?per_page=100", pages=True)
    for e in [*events, *inline]:
        kind = e.get("event", "commented")
        if (kind == "convert_to_draft" or kind in {"commented", "reviewed"} and
                re.search(r"@copilot\b", e.get("body") or "", re.I)):
            when = e.get("updated_at") or e.get("submitted_at") or e["created_at"]
            if datetime.fromisoformat(when) >= times[-1]:
                return False
    return True

query = """query($owner:String!,$repo:String!,$n:Int!){repository(owner:$owner,name:$repo){
  pullRequest(number:$n){id headRefOid isMergeQueueEnabled autoMergeRequest{enabledBy{login}} mergeQueueEntry{id}
    timelineItems(last:1,itemTypes:[ADDED_TO_MERGE_QUEUE_EVENT,REMOVED_FROM_MERGE_QUEUE_EVENT]){
      nodes{__typename ... on RemovedFromMergeQueueEvent{reason createdAt actor{login}
        beforeCommit{oid parents(first:2){totalCount nodes{oid}}}}}}}}}"""

def queue(n):
    response = json.loads(gh("api", "graphql", "-f", "query=" + query, "-f", "owner=" + owner,
                             "-f", "repo=" + name, "-F", f"n={n}"))
    if response.get("errors"):
        raise ValueError("Incomplete queue response")
    q = response["data"]["repository"]["pullRequest"]
    if (type(q["id"]) is not str or not q["id"] or not re.fullmatch("[0-9a-f]{40}", q["headRefOid"]) or
            type(q["isMergeQueueEnabled"]) is not bool or
            not isinstance(q["timelineItems"]["nodes"], list) or len(q["timelineItems"]["nodes"]) > 1):
        raise ValueError("Invalid queue state")
    for key in ("autoMergeRequest", "mergeQueueEntry"):
        if q[key] is not None and not isinstance(q[key], dict):
            raise ValueError("Invalid queue state")
    return q

def dequeue(pr_id):
    gh("api", "graphql", "-f", "query=mutation($id:ID!){dequeuePullRequest(input:{id:$id}){clientMutationId}}",
       "-f", "id=" + pr_id)

def withdrawn(n, q):
    if q["mergeQueueEntry"] is not None:
        dequeue(q["id"])
        q = queue(n)
        if q["mergeQueueEntry"] is not None:
            raise RuntimeError("Queue withdrawal not verified")
    if q["autoMergeRequest"] is not None:
        gh("pr", "merge", str(n), "--repo", repo, "--disable-auto")
        q = queue(n)
        if q["autoMergeRequest"] is not None or q["mergeQueueEntry"] is not None:
            raise RuntimeError("Auto-merge withdrawal not verified")

# "Not acquired" costs no runner minutes and says nothing about the code: re-queue every REQUEUE_GAP, no limit
# (coordinator 2026-12-25, as for PR runs; was 6 h per head). The group's only Mac job is the one that starved.
REQUEUE_GAP = timedelta(minutes=5)

def utcnow():
    return datetime.now(timezone.utc)

def requeue_starved(p, group, removed_at, rules):
    """Merge group removed only because required jobs never got a runner (cancelled, no runner, no steps):
    re-enqueue REQUEUE_GAP apart. Returns True (re-enqueue), "wait" (gap not over) or False (normal hold: any
    failure, timeout, missing check or job that ran)."""
    if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", removed_at or ""):
        return False
    runs = check_runs(group)
    contexts = {r["context"] for r in rules}
    for rule in rules:
        issuer = rule.get("integration_id")
        names, ok = (rule["context"],), ("success", "cancelled")
        if rule["context"] in SHARDS and any(c["name"] == rule["context"] and c["conclusion"] == "failure" for c in runs):
            # A failed gate is judged by its shards: starved shards re-queue, a failed or timed-out one holds.
            names, ok = SHARDS[rule["context"]], ("success", "cancelled", "skipped")
            contexts |= set(names)
        matches = [c for c in runs if c["name"] in names and (issuer in (None, -1) or c["app"]["id"] == issuer)]
        if not matches or any(c["status"] != "completed" or c["conclusion"] not in ok for c in matches):
            return False
    cancelled = [c for c in runs if c["name"] in contexts and c["conclusion"] == "cancelled"]
    if not cancelled:
        return False
    for c in cancelled:
        # An Actions check run id is its job id. A job that got a runner or ran a step was cancelled, not starved.
        job = c["app"]["id"] == 15368 and api(f"actions/jobs/{c['id']}", issue=True)
        if not job or job["id"] != c["id"] or job["conclusion"] != "cancelled" or job["runner_name"] or job["steps"]:
            return False
    head = p["head"]["sha"]
    prefix = f"<!-- factory-requeue:v1:{head}:"
    marker = f"{prefix}{removed_at} -->"
    seen = [c for c in api(f"issues/{p['number']}/comments?per_page=100", pages=True)
            if c["user"]["id"] == 41898282 and prefix in (c["body"] or "")]
    if any(marker in c["body"] for c in seen):
        return True
    if seen and utcnow() - max(datetime.fromisoformat(c["created_at"]) for c in seen) < REQUEUE_GAP:
        return "wait"
    count = f"re-queue {len(seen) + 1}"
    issue_write(f"repos/{repo}/issues/{p['number']}/comments", "POST", {"body": (
        f"A required merge queue job never got a runner. Re-queued ({count}).\n\n{marker}")})
    return True

def removal_gate(p, q, rules):
    nodes = q["timelineItems"]["nodes"]
    if not nodes:
        return None
    [event] = nodes
    if event["__typename"] == "AddedToMergeQueueEvent":
        return None
    if event["__typename"] != "RemovedFromMergeQueueEvent":
        raise ValueError("Unknown queue event")
    reason = (event["reason"] or "").lower()
    if reason == "manual" and (event["actor"] or {}).get("login") == "changelog-factory[bot]":
        return None  # Hold released after our own dequeue.
    group = event["beforeCommit"]
    if group is None:
        # No merge group formed (e.g. merge_conflict): only a newer push readmits.
        last = pushed(p)
        return None if last and last > datetime.fromisoformat(event["createdAt"]) else "queue_unverified"
    parents = group.get("parents") or {}
    nodes = parents.get("nodes", [])
    if (not re.fullmatch("[0-9a-f]{40}", group.get("oid") or "") or parents.get("totalCount") != 2 or len(nodes) != 2 or
            not all(re.fullmatch("[0-9a-f]{40}", c["oid"]) for c in nodes)):
        return "queue_unverified"
    if p["head"]["sha"] == nodes[1]["oid"] and reason == "checks_timed_out":
        return None if requeue_timed_out(p, event["createdAt"]) else f"queue_timed_out:{p['head']['sha']}"
    if p["head"]["sha"] == nodes[1]["oid"] and reason == "failed_checks":
        retry = requeue_starved(p, group["oid"], event["createdAt"], rules)
        if retry is False and requeue_infra(p, group["oid"], event["createdAt"]):
            return None
        return None if retry is True else f"queue_{'starved' if retry == 'wait' else 'failed'}:{p['head']['sha']}"
    last = None if p["head"]["sha"] in {c["oid"] for c in nodes} else pushed(p)
    if last is None or last <= datetime.fromisoformat(event["createdAt"]):
        return "queue_unverified"
    return None

def requeue_infra(p, group, removed_at):
    """#472 (2026-12-20: parked after its merge group failed, merged 11 min after a hand re-queue): the group's CI run
    failed only outside its tests (setup or upload step, lost runner, simulator host; guardrail_report.infra). Re-queue
    once per head, one PR note; repair waits on the same marker. A test failure, or a second infra failure, holds."""
    if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", removed_at or ""):
        return False
    runs = [r for r in api(f"actions/runs?head_sha={group}&event=merge_group&per_page=10")["workflow_runs"]
            if r.get("path") == guardrail_report.CI]
    def request(method, path, body=None):
        if method != "GET":
            raise ValueError("Read only")
        return api(path)
    if len(runs) != 1 or runs[0].get("conclusion") != "failure" or not guardrail_report.infra(request, runs[0]):
        return False
    head = p["head"]["sha"]
    prefix = f"<!-- factory-requeue-infra:v1:{head}:"
    marker = f"{prefix}{removed_at} -->"
    seen = [c for c in api(f"issues/{p['number']}/comments?per_page=100", pages=True)
            if c["user"]["id"] == 41898282 and prefix in (c["body"] or "")]
    if any(marker in c["body"] for c in seen):
        return True
    if seen:
        return False
    note = f"Re-queued #{p['number']} at {head[:7]}: its merge group failed outside its tests (CI infra)."
    issue_write(f"repos/{repo}/issues/{p['number']}/comments", "POST", {"body": f"{note}\n\n{marker}"})
    return True

def requeue_timed_out(p, removed_at):
    """Owner 2026-12-18 (#385: dropped at 04:13Z for `checks_timed_out`, its merge group went green after, then sat 4 h
    and went DIRTY): a Mac wait outran the queue's check timeout. Re-queue once per head, one PR note. True
    re-enqueues (also for the same removal after a lost enqueue); False holds."""
    if not re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", removed_at or ""):
        return False
    head = p["head"]["sha"]
    prefix = f"<!-- factory-requeue-timeout:v1:{head}:"
    marker = f"{prefix}{removed_at} -->"
    seen = [c for c in api(f"issues/{p['number']}/comments?per_page=100", pages=True)
            if c["user"]["id"] == 41898282 and prefix in (c["body"] or "")]
    if any(marker in c["body"] for c in seen):
        return True
    if seen:
        return False
    note = f"Re-queued #{p['number']} at {head[:7]}: merge queue checks outran the queue's check timeout."
    issue_write(f"repos/{repo}/issues/{p['number']}/comments", "POST", {"body": f"{note}\n\n{marker}"})
    return True

def issue_write(path, method, body):
    """Actions-token write; nested objects become `key[sub]=value` fields."""
    fields = [("%s[%s]" % (key, sub), item) for key, value in body.items()
              for sub, item in (value.items() if isinstance(value, dict) else [(None, value)])]
    args = [a for key, value in fields for a in ("-f", f"{key.replace('[None]', '')}={value}")]
    return gh("api", "--method", method, path, *args, issue=True)

ORIGIN = "https://github.com/{}.git"

def changed_since(reviewed, head, counts=lambda path: ci_paths.touches([path])):
    """True when commits after the reviewed head change paths that count (default: ci-ios triggers). Merging `main`
    changes nothing when the merge is exactly what Git makes of its two parents: a hand edit (#252: 6 App files) or a
    dropped `main` change counts, `main`'s own commits don't. Reads commits and trees into a temporary store, never the
    PR's files into this checkout. Doubt (rebase, conflict, 50 commits) counts as a change. A failed read or download raises,
    so the next pass decides: a network error must not cause a hold nothing lifts."""
    with tempfile.TemporaryDirectory() as store:
        def git(*args):
            env = {k: v for k, v in os.environ.items() if not k.startswith(("GIT_", "GH_", "GITHUB_TOKEN"))} | {
                "GIT_TERMINAL_PROMPT": "0", "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}
            return subprocess.run(["git", "--git-dir", store, *args], check=True, capture_output=True, text=True,
                                  timeout=120, env=env).stdout.rstrip("\n")
        try:
            git("init", "-q", "--bare")
            for key, value in (("url", ORIGIN.format(repo)), ("promisor", "true"), ("partialclonefilter", "blob:none")):
                git("config", f"remote.origin.{key}", value)
            git("fetch", "-q", "--no-tags", "--filter=blob:none", "origin", head, "refs/heads/main:refs/heads/main")
            for _ in range(50):
                if head == reviewed:
                    return False
                parents = git("show", "-s", "--format=%P", head).split()
                if len(parents) == 2:
                    git("merge-base", "--is-ancestor", parents[1], "refs/heads/main")
                    if git("merge-tree", "--write-tree", *parents) != git("rev-parse", head + "^{tree}"):
                        return True
                elif len(parents) != 1 or any(counts(path) for path in git(
                        "diff", "--no-renames", "--name-only", "-z", parents[0], head).split("\0") if path):
                    return True
                head = parents[0]
        except (OSError, subprocess.SubprocessError) as error:
            if getattr(error, "returncode", None) == 1 and error.cmd[3] in ("merge-base", "merge-tree"):
                return True  # Git's answer: not main's commit, or a conflict.
            raise RuntimeError("Could not read the pull request's history") from None
    return True

def design_deferred(n, head, p):
    """Coordinator 2026-12-21 (#541 drifted from #528's mockups): a PR whose plan maps approved mockups to screenshots
    gets its critic once this head's CI run has completed, so the critic sees the screenshots. No Mac time: shards
    still run. Bounded: no run, a completed run (any conclusion) or a lookup error requests the critic now."""
    try:
        return bool(review.design_shots(repo, p.get("body"))) and review.ci_running(repo, n, head)
    except (*errors, subprocess.SubprocessError):
        print(f"::warning::Design fidelity check skipped on #{n}; requesting the critic now.")
        return False

def before_tests(n, head, p, comments, core):
    """A sensitive PR's second review runs before the iPhone tests, not after them (owner request 2026-12-25), when the
    first was a must-fix, this version changed more than merging `main`, ci-core passed and no approved mockups wait for
    this version's screenshots. Doubt → after green CI, like every later review."""
    reviewed = review.second(comments, head)
    try:
        return bool(reviewed) and core() and not review.design_shots(repo, p.get("body")) and changed_since(
            reviewed, head, lambda path: True)
    except (*errors, subprocess.SubprocessError):
        print(f"::warning::Second review of #{n} waits for green CI: could not check this version.")
        return False

def review_hold(n, head, why):
    """A PR no review could clear: one note, and the park label frees its seat. Nothing lifts it (owner 2026-12-24: he
    doesn't tap PRs); the way out is a new pull request."""
    issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
        f"Held: this pull request needs a clean factory review, and {why}. A new push doesn't lift this. Open a new, "
        "smaller pull request or try a different approach, then close this one.\n\n"
        f"<!-- factory-review-hold:v1:{head} -->")})
    issue_write(f"repos/{repo}/issues/{n}/labels", "POST", {"labels[]": "factory:parked"})
    return "review_hold"

def last_review(n, head, files, comments, settled):
    """Before a hold, one last verdict by another model family (coordinator 2026-12-24): it gets every earlier must-fix, the
    author's replies and every sensitive file, and rules on each must-fix. A failed one is asked once more. Anything but
    clean holds; so does any later push that needs a new verdict, seen while it runs or after, or a sensitive file even it
    can't be shown."""
    tries = review.strict_rounds(comments, last=True) or []
    reviewed, outcome, _ = tries[-1] if tries else (None, None, None)
    same = reviewed == head or tries and not changed_since(reviewed, head, lambda path: not review.plain_docs(path))
    if same and outcome in ("pending", "clean"):
        return "review_waiting" if outcome == "pending" else None
    unseen = [path for path in review.diff_sections(files, **review.LAST_VIEW)[1] if review.sensitive(path)]
    if not unseen and (not tries or len(tries) == 1 and same and outcome in review.UNUSABLE):
        # Green CI first: a push that fixes it after this verdict would hold the PR (review of #705).
        return "review_waiting" if settled() is None else ask_review(n, head, last=True)
    shown = ", ".join(f"`{path}`" for path in unseen[:5] if review.PLAIN_PATH.fullmatch(path)) or "a sensitive file"
    return review_hold(n, head, f"its diff is too large for a review to show {shown}" if unseen else
                       "neither the factory review nor the last review by another model cleared this version")

THIRD = "<!-- factory-review-third:v1:{} -->"

def third_round(n, head, p, comments, reviewed, answer):
    """Decided by factory 2026-12-25: a must-fix in the third verdict gets its fix round like the first two, because the
    last review could only confirm it on the same version (#699, #718 held). Open until a push after it changed more than
    merging `main` (one from while it ran can't answer it), the author replied instead, or STALL passed: then the last
    review judges what is there."""
    given = review.timestamp(answer["created_at"])
    if (datetime.now(timezone.utc) - given >= health_cards.STALL
            or review.answered(comments, answer, None if managed(p) else p["user"]["id"])):
        return False
    seen = reviewed if reviewed == head else version_at(p, given, reviewed)
    if seen != head and changed_since(seen, head, lambda path: True):
        return False
    note = THIRD.format(answer["id"])
    if not managed(p) and not any(review.bot(c) and c["body"].endswith(note) for c in comments):  # Copilot: repair asks.
        issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
            "That was the third review. One last review by another model decides on your next version, so push the whole fix "
            f"at once. If a finding is wrong, reply with the reason and a link to [that review]({answer['html_url']}); the "
            "last review then judges this version with your reply. Without either, it does so after "
            f"{health_cards.STALL.seconds // 3600} hours.\n\n{note}")})
    return True

def conflicting(n):
    """No review of a version that conflicts with `main`: solving that makes a new one. #741 got its last review on such a
    version, which any later change turns into a hold. Right after `main` moved GitHub needs a moment to know."""
    for _ in range(3):
        p = api(f"pulls/{n}")
        if p.get("mergeable_state") != "unknown":
            break
        time.sleep(2)
    if p.get("mergeable_state") != "dirty":
        return False
    held_note(n, p, "conflict")
    return True

def ask_review(n, head, last=False):
    if conflicting(n):
        return "review_waiting"
    try:
        review.request(repo, n, head, issue_write, last)
    except (*errors, KeyError):  # Marker written: it times out as a failed review. Not written: asked on the next pass.
        print(f"::warning::Build critic request failed on #{n}; it counts as a failed review.")
    return "review_waiting"

def review_gate(n, head, p, settled=lambda: EPOCH, core=lambda: False):
    """Critic for every PR people or Copilot open (owner 2026-12-24). Every failed review, a declined one too, is asked
    once more, unchanged; one request at a time. Most PRs: admit clean, hold must-fix for one fix round, one re-review of
    a changed clean PR, admit with a label after two failures. Sensitive PRs: only a clean verdict on this version admits,
    see review.py; three verdicts without one (a must-fix in the third gets its fix round first), two failures in a row or
    a clean verdict that missed a sensitive file go to the last review. Reviews after the first verdict and the last review wait for green CI, so
    pushes that only fix CI spend none; before_tests is the one exception."""
    comments = api(f"issues/{n}/comments?per_page=100", pages=True)
    if any(review.bot(c) and review.HELD.search(c["body"]) for c in comments):
        if "factory:parked" not in labels(p):  # The label write failed after the note.
            issue_write(f"repos/{repo}/issues/{n}/labels", "POST", {"labels[]": "factory:parked"})
        return "review_hold"
    files = api(f"pulls/{n}/files?per_page=100", pages=True)
    if not review.complete_files(files, p["changed_files"]):
        if p["changed_files"] > ci_paths.PR_FILES_CAP:
            return review_hold(n, head, f"GitHub lists only {ci_paths.PR_FILES_CAP} of its files")
        return "review_waiting"  # A push between the two reads: the next pass sees one version.
    if review.strict_rounds(comments, last=True):  # Once asked, only it decides, whatever a later push contains.
        return last_review(n, head, files, comments, settled)
    paths = ci_paths.names(files)
    if not managed(p) and not review.LINKS.search(p.get("body") or "") and files and all(map(review.plain_docs, paths)):
        return None
    strict = any(map(review.sensitive, paths))
    recent = review.strict_rounds(comments)
    if strict and recent is None:
        issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
            "This pull request touches sync, server, restore, consent, workflow or factory code. It merges only with a "
            f"clean factory review of its final version, after at most {review.MAX_VERDICTS} reviews.\n\n{review.STRICT}")})
        recent = []
    asked = review.rounds(comments)
    if any(r[1] == "pending" for r in asked):
        return "review_waiting"  # Before a clean verdict is reused: the delivery check could ask for another one.
    if not strict and recent is None and not any(review.bot(c) and c["body"] == review.BOUND for c in comments):
        issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": review.BOUND})
    counts = [lambda path: not review.plain_docs(path)] if strict else []
    # A late answer counts for this head only: a review of a replaced head stops without one.
    tries = [r for r in (recent if strict else asked) if r[1] != "late" or r[0] == head]
    twice = len(tries) > 1 and all(r[1] in review.UNUSABLE for r in tries[-2:])
    def tests_first():
        return strict and review.verdicts(recent) and settled() is None and not before_tests(n, head, p, comments, core)
    if tries and tries[-1][0] == head and tries[-1][1] in review.UNUSABLE and not twice:
        # The one retry, before an older clean verdict is reused: the delivery check asked for this one.
        if strict and review.spent(comments):
            return last_review(n, head, files, comments, settled)
        return "review_waiting" if tests_first() else ask_review(n, head)
    if twice and tries[-1][0] == head:
        return last_review(n, head, files, comments, settled) if strict else skip_critic(n, p)
    given, heads = review.verdicts(asked), {r[0] for r in asked}
    if strict:  # An older must-fix had its own rules and fix round; an older clean verdict still stands.
        given = review.verdicts(recent) or [v for v in given[-1:] if v[1] == "clean"]
    if not strict and any(review.is_owner(c.get("user") or {}) and review.FIX in c["body"] for c in comments):
        return None
    reviewed, last, answer = given[-1] if given else (None, None, None)
    if last == "clean" and (reviewed == head or not changed_since(reviewed, head, *counts)):
        missed = strict and any(map(review.sensitive, review.diff_sections(files)[1]))
        return last_review(n, head, files, comments, settled) if missed else None
    used = strict and review.spent(comments)
    if last == "must-fix" and not used:
        # Local PR: no Copilot round; the author's next head after the verdict is the fix. Copilot may answer without one,
        # with evidence for a description it can't edit: the next review judges that (#684 waited for a push forever).
        if (reviewed == head or managed(p) and not strict) and not (strict and managed(p) and review.answered(comments, answer)):
            return "review_fix"
        if not strict:
            return None
    if last == "must-fix" and used and third_round(n, head, p, comments, reviewed, answer):
        return "review_fix"
    if used:
        return last_review(n, head, files, comments, settled)
    if twice:  # The second one on an older version: a push doesn't reset the count.
        return last_review(n, head, files, comments, settled) if strict else skip_critic(n, p)
    if not strict and last == "clean" and len(heads) > 1 and head not in heads:
        return None  # One re-review per PR.
    if head not in heads and design_deferred(n, head, p) or tests_first():
        return "review_waiting"
    return ask_review(n, head)

def skip_critic(n, p):
    """Two failed reviews: admit, but only once the label says so."""
    if review.SKIPPED not in labels(p):
        try:
            issue_write(f"repos/{repo}/issues/{n}/labels", "POST", {"labels[]": review.SKIPPED})
        except errors:
            print(f"::warning::Could not label #{n} {review.SKIPPED}.")
            return "review_waiting"
    return None

def link_screenshots(n, head):
    """The critic now runs before CI ends, so its route rarely finds screenshots: link them once the head is green."""
    try:
        comments = api(f"issues/{n}/comments?per_page=100", pages=True)
        if any(c["body"].startswith(f"Factory review screenshots (v1) {head}: ") for c in comments):
            return
        url = review.screenshot_status(repo, n, head)
        if url and url != "pending":
            issue_write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": f"Factory review screenshots (v1) {head}: {url}"})
    except errors:
        print(f"::warning::Could not link screenshots on #{n}.")

def blocked(p):
    return managed(p) and (p["title"] or "").startswith("Blocked:")

def reconcile_blocked(n, p):
    count, head, base = p["changed_files"], p["head"]["sha"], p["base"]["sha"]
    files = api(f"pulls/{n}/files?per_page=100", pages=True)
    paths = set()
    if type(count) is not int or len(files) != count or len({f["filename"] for f in files}) != count:
        raise ValueError("Incomplete diff")
    for f in files:
        if f["status"] in {"renamed", "copied"}:
            paths.add(f["previous_filename"])
        elif f["status"] not in {"added", "modified", "removed", "changed"}:
            raise ValueError("Invalid file status")
        paths.add(f["filename"])
    if not all(type(path) is str and path for path in paths):
        raise ValueError("Missing diff path")

    def live():
        row = api(f"pulls/{n}")
        return (row if same(row, head) and blocked(row) and not labels(row) & holds and
                row["base"]["sha"] == base and row["changed_files"] == count and row["auto_merge"] is None
                else None)

    def comment(path, text, *, issue=False, verify):
        comments = api(path + "/comments?per_page=100", pages=True, issue=issue)
        if not any((c["user"]["id"] == 41898282 or not issue and os.environ["FACTORY_APP_ID"] and
                    str((c.get("performed_via_github_app") or {}).get("id")) == os.environ["FACTORY_APP_ID"])
                   and c["body"] == text for c in comments) and verify():
            gh("api", "--method", "POST", f"repos/{repo}/{path}/comments", "-f", "body=" + text, "--silent", issue=issue)

    row = live()
    if not row:
        return
    real = bool(paths - {".swift-version", ".xcode-version", ".tool-versions"})
    if real and not row["draft"]:
        gh("pr", "ready", str(n), "--repo", repo, "--undo")
    elif not real and not row["draft"]:
        return
    links = json.loads(gh("pr", "view", str(n), "--repo", repo, "--json", "closingIssuesReferences"))
    issues = {i["number"] for i in links["closingIssuesReferences"] if
              (i["repository"]["owner"]["login"] + "/" + i["repository"]["name"]).lower() == repo.lower()}
    if len(issues) == 1:
        [i] = issues
        if type(i) is not int or i <= 0:
            raise ValueError("Invalid issue")
        path = f"issues/{i}"

        def target():
            issue = api(path, issue=True)
            return live() and issue["state"] == "open" and "pull_request" not in issue and "factory:halt" not in labels(issue)

        if target():
            if "factory:parked" not in labels(api(path, issue=True)):
                try:
                    gh("api", f"repos/{repo}/labels/factory%3Aparked", "--silent", issue=True)
                except RuntimeError:
                    if not target():
                        return
                    gh("label", "create", "factory:parked", "--repo", repo, issue=True)
                if not target():
                    return
                gh("api", "--method", "POST", f"repos/{repo}/{path}/labels", "-f", "labels[]=factory:parked", "--silent", issue=True)
            comment(path, f"Copilot reported blocked work in #{n}. The issue stays open for manual review.",
                    issue=True, verify=target)
    if real:
        comment(f"issues/{n}", "Keeping this draft open because it contains changes beyond toolchain pins. The blocker needs manual review.", verify=live)
    elif (live() or {}).get("draft") is True:
        gh("pr", "close", str(n), "--repo", repo, "--comment", "Closing this draft because Copilot marked the work blocked.")

def reconcile(n):
    q = queue(n)

    def verify(fn, *args):
        try:
            return fn(*args)
        except errors:
            withdrawn(n, q)
            raise

    p = verify(api, f"pulls/{n}")
    if p["number"] != n or p["state"] != "open" or p["base"]["ref"] != "main":
        return
    head, base = p["head"]["sha"], p["base"]["sha"]
    if not all(re.fullmatch("[a-f0-9]{40}", sha) for sha in (head, base)):
        withdrawn(n, q)
        raise ValueError("Invalid PR revision")

    def eligible(p):
        return same(p, head) and p["base"]["sha"] == base and not labels(p) & holds and authorized(p) and not blocked(p)

    if not verify(eligible, p):
        withdrawn(n, q)
        if same(p, head) and not labels(p) & holds and blocked(p):
            reconcile_blocked(n, p)
        return
    if verify(refresh_shared, n, head):
        withdrawn(n, q)
        return f"checks_waiting:{head}:{base}"
    for draft in ([True, False] if p["draft"] else [False]):
        rules = verify(queue_rules)
        checks = verify(required, n)
        reason = None
        q = verify(queue, n)
        p = verify(api, f"pulls/{n}")
        if not rules or not q["isMergeQueueEnabled"]:
            withdrawn(n, q)
            raise ValueError("Native queue not verified")
        if not verify(eligible, p) or p["draft"] != draft or q["headRefOid"] != head:
            reason = "stale_revision"
        elif not reason:
            if differ := verify(closing_mismatch, n, p):
                reason = f"closing_mismatch:{head}:{base}"
                verify(held_note, n, p, "closing_mismatch", differ)
            elif missing := verify(batch_gap, n, p):
                reason = f"batch_incomplete:{head}:{base}"
                if managed(p):
                    verify(blocker, n, head, "batch_incomplete", missing)
                verify(held_note, n, p, "batch_incomplete", [f"#{m}" for m in missing])
            elif held := verify(design.gate, api, p):
                # Owner 2026-12-21 (ADR 0020): a designer docs PR waits for the owner's approval and the finalize push.
                reason = f"{held}:{head}:{base}"
            elif held := verify(selffix.scope, api, p):
                # Owner-approved plan 2026-12-23 (ADR 0024): a self-fix PR stays inside its idea's files.
                reason = f"{held}:{head}:{base}"
                verify(scope_note, n, head)
            elif draft and not managed(p) or managed(p) and not verify(finished, n, p):
                reason = f"session_waiting:{head}:{base}"
            else:
                # Retro 2026-12-17: the build critic starts at the first finished head, beside CI, so its must-fix
                # and any red CI share one Copilot round (repair). Reasons keep their order.
                critic = managed(p) or verify(local_idea, p)  # Closes a planned idea: delivery and full green too.
                people = managed(p) or p["user"]["type"] == "User"  # Dependabot and model pins bring their own proof.
                gate = verify(review_gate, n, head, p, lambda: verify(settled_at, head, rules, checks),
                              lambda: core_passed(head, checks)) if people else None
                partial, demotable, waiting = verify(delivery_gate, n, head, p, lambda: verify(
                    settled_at, head, rules, checks)) if critic and not gate else ([], [], 0)
                if partial and managed(p) and not waiting:
                    rest = [m for m in partial if m not in demotable]
                    if demotable and verify(demote, n, head, demotable) is False:
                        rest = partial  # None: GitHub kept the link; its own note, no Copilot round.
                    if rest:
                        verify(blocker, n, head, "partial_delivery", rest)
                if red(checks) or critic and verify(timer_red, head):
                    reason = f"checks_failed:{head}:{base}"
                elif critic and not verify(green, head, rules, checks):
                    reason = f"checks_waiting:{head}:{base}"
                elif gate:
                    reason = f"{gate}:{head}:{base}"
                elif waiting:
                    reason = f"review_waiting:{head}:{base}"
                elif partial:
                    reason = f"partial_delivery:{head}:{base}"
                    verify(held_note, n, p, "partial_delivery", [f"#{m}" for m in partial])
                elif q["mergeQueueEntry"] is None:
                    if critic:
                        link_screenshots(n, head)
                    reason = verify(removal_gate, p, q, rules)
        if not reason:
            # Recheck the PR after the slower session and queue reads.
            live = verify(api, f"pulls/{n}")
            if not verify(eligible, live) or live["draft"] != draft or managed(live) != managed(p):
                reason = "stale_revision"
            elif not verify(task_only, n, live):
                reason = f"design_scope:{head}:{base}"
        if reason:
            withdrawn(n, q)
            return reason
        if q["mergeQueueEntry"] is not None:
            return
        if q["autoMergeRequest"] is not None:
            withdrawn(n, q)
            return  # Fresh reconciliation after withdrawing a pending request.
        if draft:
            gh("pr", "ready", str(n), "--repo", repo)
    # No strategy or --admin fallback; gh must observe the queue too.
    submission_failed = False
    try:
        gh("pr", "merge", str(n), "--repo", repo, "--auto", "--match-head-commit", head)
    except RuntimeError:
        # The response may be lost after GitHub accepted the request.
        submission_failed = True
    try:
        after = queue(n)
    except (RuntimeError, ValueError, TypeError, KeyError):
        # No receipt. Attempt both withdrawals; neither write can admit a PR.
        try:
            dequeue(q["id"])
        finally:
            gh("pr", "merge", str(n), "--repo", repo, "--disable-auto")
        raise
    q = after
    p = verify(api, f"pulls/{n}")
    if p["state"] == "closed":
        return
    if (q["headRefOid"] != head or not verify(eligible, p) or p["draft"] or not q["isMergeQueueEnabled"]
            or not verify(task_only, n, p)):
        withdrawn(n, q)
        return "stale_revision"
    if q["mergeQueueEntry"] is None:
        withdrawn(n, q)
        if submission_failed:
            raise RuntimeError("Admission not confirmed")
        return f"checks_waiting:{head}:{base}"

def public_reason(row, reason):
    """Only publish fixed codes and revision IDs from the PR inventory."""
    for code in ("merge_error", "stale_revision", "queue_unverified"):
        if reason == code:
            return code
    head, base = row["head"]["sha"], row["base"]["sha"]
    if not all(re.fullmatch(r"[a-f0-9]{40}", sha) for sha in (head, base)):
        return "merge_error"
    if reason in (f"queue_failed:{head}", f"queue_starved:{head}", f"queue_timed_out:{head}"):
        return reason
    codes = [f"{code}:{head}:{base}" for code in ("checks_failed", "checks_waiting", "session_waiting",
                                                  "review_waiting", "review_fix", "closing_mismatch",
                                                  "batch_incomplete", "partial_delivery", "design_open",
                                                  "design_scope", "self_fix_scope", "review_hold")]
    return reason if reason in codes else "stale_revision"


SETTLE, SETTLE_POLL = 300, 20


def settle(sleep=time.sleep, clock=time.monotonic):
    """Copilot replies ~2 min before its session ends (#409: reply 21:26:39, `copilot_work_finished` 21:28:31) and
    nothing else wakes the controller then, so the review request waited for cron (median 3.9 min, p75 8.2, up to
    17.5; coordinator 2026-12-18). On a verified Copilot reply, wait <=5 min for that session to end, then reconcile."""
    if os.environ.get("GITHUB_EVENT_NAME") != "issue_comment":
        return
    with open(os.environ["GITHUB_EVENT_PATH"], encoding="utf-8") as source:
        event = json.load(source)
    issue, cid = event.get("issue") or {}, (event.get("comment") or {}).get("id")
    if event.get("action") != "created" or "pull_request" not in issue or type(cid) is not int or cid <= 0:
        return
    c = api(f"issues/comments/{cid}")
    if ((c.get("user") or {}).get("id") != 198982749 or (c.get("performed_via_github_app") or {}).get("id") != 1143301
            or c.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{int(issue['number'])}"):
        return
    start = clock()
    while ci_flow.working(api(f"issues/{int(issue['number'])}/timeline?per_page=100", pages=True)):
        if clock() - start >= SETTLE:
            return
        sleep(SETTLE_POLL)


def main():
    global repo, owner, name, allowed, issue_token
    repo = os.environ["GH_REPO"]
    owner, name = repo.split("/")
    allowed = json.loads(os.environ["ALLOWED_AUTHORS"])
    if not os.environ["GH_TOKEN"] or not isinstance(allowed, list) or not all(type(a) is str for a in allowed):
        raise SystemExit("Invalid merge credentials or author configuration")
    issue_token = os.environ.pop("ISSUE_TOKEN")
    try:
        settle()
    except errors:
        print("::warning::Copilot session settle skipped.")
    skipped, reasons = [], []
    for row in api("pulls?state=open&base=main&per_page=100", pages=True):
        n = row["number"]
        if type(n) is not int or n <= 0:
            raise ValueError("Invalid PR number")
        try:
            reason = reconcile(n)
        except errors:
            skipped.append(str(n))
            reason = "merge_error"
        if reason:
            reasons.append(f"{n}:{public_reason(row, reason)}")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print("reasons=" + " ".join(reasons), file=output)
    if skipped:
        raise SystemExit("Could not reconcile PRs: " + ", ".join(skipped))

if __name__ == "__main__":
    main()
