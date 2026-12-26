"""Factory-opened ideas the planner accepts: Swift CodeQL findings, red main, Agent QA findings. Exact shape only.
Owner 2026-12-23: the docs and iOS canaries are retired; real ideas are the proof."""

import re
import subprocess

APP_ID, APP_LOGIN = 368122559, "changelog-factory[bot]"
SENSITIVE = ("Data or privacy", "Money or billing", "Authentication or authorization")
FINDING_LABEL = "factory:codeql"
RULE, FILE = r"swift/[a-z0-9-]{1,60}", r"(?:App|Packages)/[A-Za-z0-9/_.-]{1,150}\.swift"
NOTE = re.compile(r"[A-Za-z0-9 .,:;'()/_-]{1,200}")
FINDING = re.compile(rf"<!-- factory-codeql:v1:({RULE}):({FILE}) -->\Z")
# Agent QA judge ideas (coordinator 2026-12-15, following the owner's ask for fully-GitHub QA: findings are
# auto-planned; redesigns are the factory's). Structured fields only; the run is verified through the API.
ACTIONS_ID, ACTIONS_LOGIN, QA_LABEL = 41898282, "github-actions[bot]", "factory:qa"
JUDGE, QA = ".github/workflows/factory-qa-judge.lock.yml", ".github/workflows/agent-qa.yml"
# gh-aw output normalizes the judge's template: blank lines around the step list, artifact URLs as
# [url](url) links, and `none in <url>` (#303, #353 never verified).
ARTIFACT = r"https://github\.com/(?P<{0}>[\w.-]+/[\w.-]+)/actions/runs/(?P=run)/artifacts/[1-9]\d{{0,15}}"
QA_BODY = re.compile(
    r"\A### Problem\n\nFlow: (?P<flow>[^\n`<>@]{1,80})\nPersona: (?:parent|partner)\nVerdict: (?:broken|needs improvement|needs redesign)\n"
    r"Steps:\n\n?(?:[1-9]\d?\. [^\n`<>@]{1,200}\n){1,20}\n?Expected: [^\n`<>@]{1,400}\nActual: [^\n`<>@]{1,400}\n"
    r"QA run: (?P<run>[1-9]\d{0,15})\n"
    r"Screenshot: (?P<shot>none|[A-Za-z0-9][A-Za-z0-9._-]{0,80}\.png)"
    rf"(?: in (?:{ARTIFACT.format('repo')}|\[(?P<link>{ARTIFACT.format('lrepo')})\]\((?P=link)\)))?\n\n"
    r"### Desired outcome\n\n(?P=flow) works for a tired parent: the expected result above\.\n\n"
    r"### Acceptance criteria\n\n- The expected result above holds\.\n- A `QATour` step covers this flow\.\n\n"
    r"### Sensitive areas\n\n- \[ \] Data or privacy\n- \[ \] Money or billing\n- \[ \] Authentication or authorization\n"
    r"(?:\n|>[^\n]*\n|<!-- gh-aw-[a-z-]+: [^\n]* -->\n)*\Z")
JUDGE_MARK = re.compile(r"<!-- gh-aw-agentic-workflow: [^,\n]+, engine: [a-z]+, (?:model: [^,\n]+, )?id: ([1-9]\d{0,15}), "
                        r"workflow_id: factory-qa-judge, run: https://github\.com/([\w.-]+/[\w.-]+)/actions/runs/\1 -->")
PROBLEM = re.compile(rf"\A### Problem\n\nCodeQL Swift scan of `main` flags `({RULE})` at `({FILE})` line ([1-9]\d{{0,5}}): (.*?)\n\n###")


def finding_title(rule, path):
    return f"CodeQL {rule} in {path}"


def finding_body(rule, path, line, note):
    """Rule, file and line only: no code excerpt. Fix lands through the normal idea path."""
    return "\n\n".join([
        "### Problem", f"CodeQL Swift scan of `main` flags `{rule}` at `{path}` line {line}: {note}",
        "### Desired outcome", f"Swift CodeQL on `main` reports no `{rule}` finding in `{path}`.",
        "### Acceptance criteria",
        f"- Fix the flagged code in `{path}`; no suppression comment or query exclusion.\n"
        "- A test covers the fixed behavior.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-codeql:v1:{rule}:{path} -->",
    ])


def finding(issue):
    """Return (rule, path) of a verified controller-opened CodeQL finding idea, else None."""
    text = issue.get("body") or "" if isinstance(issue, dict) else ""
    marker, problem = FINDING.search(text), PROBLEM.search(text)
    user = issue.get("user") or {} if marker and problem else {}
    if (not marker or not problem or "pull_request" in issue
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or FINDING_LABEL not in {label.get("name") for label in issue.get("labels") or []}):
        return None
    rule, path, line, note = problem.groups()
    if ((rule, path) != marker.groups() or not NOTE.fullmatch(note)
            or (issue.get("title"), text) != (finding_title(rule, path), finding_body(rule, path, line, note))):
        return None
    return rule, path


# Owner test-time plan A (coordinator 2026-12-19): a red `main` CI run opens one top-priority fix idea.
# `build`: the nightly Swift CodeQL build on the Xcode 26.6 pin (coordinator 2026-12-21: red 2 nights unseen).
UNBLOCKER, CODEQL = "factory:unblocker", "build"
JOBS = ("ci-core", "ci-ios-test", "ci-ios-screens", CODEQL, "testflight")
RED = re.compile(r"<!-- factory-main-red:v1:([a-f0-9]{40}):([1-9]\d{0,15}):([a-z-]+(?:,[a-z-]+)*):([a-f0-9]{40}|none) -->\Z")


def red_title(sha, jobs=()):
    if list(jobs) == [CODEQL]:
        return f"Fix red CodeQL build (Xcode 26.6) at {sha[:7]}"
    return f"Fix red main CI at {sha[:7]}"


def red_body(sha, run, jobs, since=None):
    """Owner 2026-12-20: name the commits since the last run where these jobs passed."""
    span = f"Commits since the last green run: `{since}...{sha}`." if since else "No green run in the last 20."
    codeql = (f"\n\n`{CODEQL}` is the nightly Swift CodeQL build (CodeQL build, Xcode 26.6 pin in `ci.yml`): fix "
              "Xcode 26.6 compatibility only. Keep the app's behavior, the pin and the CodeQL steps."
              if CODEQL in jobs else "")
    if "testflight" in jobs:  # Owner 2026-12-26: merge groups build nothing, so two PRs meet here first.
        codeql += ("\n\n`testflight` archives the newest tested commit on `main`, named in its log. It didn't build, though "
                   "every pull request built alone: look for two merged changes that don't fit together.")
    return "\n\n".join([
        "### Problem",
        f"`main` CI at `{sha}` failed {', '.join(f'`{job}`' for job in jobs)} in CI run {run}. {span}{codeql}",
        "### Desired outcome", "`main` CI passes again.",
        "### Acceptance criteria",
        f"- Fix the cause of the failures in CI run {run}; never skip, disable or loosen a test.\n"
        "- A flaky test becomes deterministic.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-main-red:v1:{sha}:{run}:{','.join(jobs)}:{since or 'none'} -->",
    ])


def main_red(issue):
    """(sha, run) of a verified controller-opened red-main fix idea, else None."""
    match = RED.search(issue.get("body") or "") if isinstance(issue, dict) else None
    user = issue.get("user") or {} if match else {}
    jobs = match[3].split(",") if match else []
    if (not match or "pull_request" in issue or jobs != sorted(set(jobs) & set(JOBS))
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or UNBLOCKER not in {label.get("name") for label in issue.get("labels") or []}
            or (issue.get("title"), issue.get("body")) != (
                red_title(match[1], jobs), red_body(match[1], match[2], jobs, None if match[4] == "none" else match[4]))):
        return None
    return match[1], int(match[2])


def qa_finding(issue, runs):
    """Flow of a judge-filed QA idea whose judge and QA runs verify on main, else None. `runs(id)` reads a run."""
    user = issue.get("user") or {} if isinstance(issue, dict) else {}
    body = (issue.get("body") or "").replace("\r\n", "\n") + "\n" if user else ""
    shape, marks = QA_BODY.match(body), JUDGE_MARK.findall(body)
    if ((user.get("id"), user.get("login"), user.get("type")) != (ACTIONS_ID, ACTIONS_LOGIN, "Bot")
            or "pull_request" in issue or QA_LABEL not in {label.get("name") for label in issue.get("labels") or []}
            or not shape or len(marks) != 1 or issue.get("title") != f"QA: {shape['flow']}"):
        return None
    judge_id, repo = marks[0]
    linked = shape["repo"] or shape["lrepo"]
    if (not str(issue.get("repository_url") or "").endswith(f"/repos/{repo}") or linked not in (None, repo)
            or (shape["shot"] != "none" and linked is None)):
        return None
    judge, qa = runs(judge_id), runs(shape["run"])
    created = str(issue.get("created_at") or "")
    if ((judge.get("path"), judge.get("head_branch"), judge.get("event")) != (JUDGE, "main", "workflow_dispatch")
            or (qa.get("path"), qa.get("head_branch")) != (QA, "main")
            or not str(judge.get("run_started_at")) <= created <= str(judge.get("updated_at"))):
        return None
    return shape["flow"]


# Owner-approved device checks (2026-12-23): a `FAIL N` result on a check card files one fix idea. Owner notes arrive
# reduced to NOTE characters; the reply link carries the rest.
DEVICE_LABEL = "factory:device-test"
DEVICE = re.compile(r"<!-- factory-device-fail:v1:([1-9]\d{0,9}):([1-9]\d{0,9}):([a-f0-9]{40}):([1-9]\d{0,15}) -->\Z")
DEVICE_NOTES = re.compile(r"\A### Problem\n\nThe device check on #\d+ failed on TestFlight build \d+ \(`[a-f0-9]{40}`\)\. "
                          r"Owner notes: (.*?)\. Result: ")


def device_title(number, build):
    return f"Fix failed device check #{number} on build {build}"


def device_body(repo, number, build, sha, reply, notes):
    url = f"https://github.com/{repo}/issues/{number}#issuecomment-{reply}"
    return "\n\n".join([
        "### Problem",
        f"The device check on #{number} failed on TestFlight build {build} (`{sha}`). Owner notes: {notes}. Result: {url}",
        "### Desired outcome", f"The device check on #{number} passes on the next TestFlight build.",
        "### Acceptance criteria",
        "- Fix the cause the failed step shows; synthetic data only.\n- A test covers the fix where CI can observe it.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-device-fail:v1:{number}:{build}:{sha}:{reply} -->",
    ])


def device_fail(issue):
    """(source issue, build) of a verified controller-opened device check fix idea, else None."""
    text = issue.get("body") or "" if isinstance(issue, dict) else ""
    marker, notes = DEVICE.search(text), DEVICE_NOTES.search(text)
    user = issue.get("user") or {} if marker and notes else {}
    repo = re.fullmatch(r"https://api\.github\.com/repos/([\w.-]+/[\w.-]+)", str(issue.get("repository_url") or ""))
    if (not marker or not notes or not repo or "pull_request" in issue or not NOTE.fullmatch(notes[1])
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or DEVICE_LABEL not in {label.get("name") for label in issue.get("labels") or []}):
        return None
    number, build, sha, reply = marker.groups()
    if (issue.get("title"), text) != (device_title(number, build),
                                      device_body(repo[1], number, build, sha, reply, notes[1])):
        return None
    return int(number), int(build)


# Coordinator 2026-12-23: a Copilot PR merged with only `Part of #N` on a Copilot-assigned idea leaves the rest of the
# plan with no builder (ADR 0013: never reassigned). One App follow-up idea carries it.
FOLLOWUP_LABEL = "factory:followup"
FOLLOWUP = re.compile(r"<!-- factory-followup:v1:([1-9]\d{0,9}):([1-9]\d{0,9}) -->\Z")
PART_LINE = re.compile(r"(?im)^\s*(?:- )?part of +#([1-9]\d*)[. \t]*$")


def followup_title(number, pr):
    return f"Finish #{number} after #{pr}"


def followup_body(number, pr):
    return "\n\n".join([
        "### Problem",
        f"#{pr} merged part of #{number}'s accepted plan as `Part of #{number}`; the rest is not built yet.",
        "### Desired outcome", f"Everything in #{number}'s accepted plan works.",
        "### Acceptance criteria",
        f"- Deliver each acceptance criterion of #{number}'s plan that #{pr} left out; the factory review on #{pr} "
        f"lists them.\n- Close #{number} with a `Fixes` line only once nothing in its plan remains.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-followup:v1:{number}:{pr} -->",
    ])


def followup(issue):
    """(idea, merged PR) of a verified controller-opened follow-up idea, else None."""
    match = FOLLOWUP.search(issue.get("body") or "") if isinstance(issue, dict) else None
    user = issue.get("user") or {} if match else {}
    if (not match or "pull_request" in issue
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or FOLLOWUP_LABEL not in {label.get("name") for label in issue.get("labels") or []}
            or (issue.get("title"), issue.get("body")) != (followup_title(*match.groups()), followup_body(*match.groups()))):
        return None
    return int(match[1]), int(match[2])


# Self-fix pilot (owner-approved plan 2026-12-23, ADR 0024): `scripts.factory.selffix` files these.
FIX_LABEL = "factory:self-fix"
FIX_PATH, FIX_NAME = r"[A-Za-z0-9_][A-Za-z0-9/_.+-]{0,149}", r"[A-Za-z_][A-Za-z0-9_.]{0,99}"
FIX = re.compile(rf"<!-- factory-self-fix:v1:(script|test):({FIX_PATH}):({FIX_NAME}):([A-Za-z0-9_]{{1,60}}):"
                 rf"([1-9]\d{{0,15}}):([a-f0-9]{{40}}):([a-z0-9-]{{1,60}}(?:,[a-z0-9-]{{1,60}}){{0,9}}) -->\Z")
FIX_WORKFLOWS = {"script": ".github/workflows/factory-controller.yml", "test": ".github/workflows/ci.yml"}


def fix_files(kind, path):
    """Files a self-fix PR may change: the crashing script and its test, or the failing test's UI test target."""
    if kind == "script":
        return [path, f"tests/test_{path.rsplit('/', 1)[-1]}"]
    return [path.split("/", 1)[0] + "/"]


def fix_title(kind, path, name, detail):
    if kind == "script":
        return f"Fix factory crash: {detail} in {name} ({path})"
    return f"Fix test failing on unrelated pull requests: {name} ({path})"


def fix_body(kind, path, name, detail, run, head, affected):
    if kind == "script":
        problem = (f"Factory controller job {', '.join(f'`{job}`' for job in affected)} on `main` failed 3 or more "
                   f"times in 6 h with `{detail}` raised in `{name}` (`{path}`). Newest: run {run} at `{head}`.")
        outcome = f"`{name}` handles what run {run} hit; the job passes again."
    else:
        problem = (f"`{path}:{detail}` (`{name}`) failed on {' and '.join(f'#{n}' for n in affected)} at their "
                   f"current heads. None of them changed `{path}`, and factory diagnosis found no fix. "
                   f"Newest: run {run} at `{head}`.")
        outcome = f"`{name}` passes on pull requests that don't change what it tests."
    return "\n\n".join([
        "### Problem", problem, "### Desired outcome", outcome,
        "### Acceptance criteria",
        f"- Reproduce the failure from run {run} in a test and fix its cause. Never skip, disable or loosen a test, "
        "assertion, check or timeout.\n"
        f"- Change only {', '.join(f'`{f}`' for f in fix_files(kind, path))}. Nothing under `.github/`; no "
        "credentials, permissions, triggers or privacy controls.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-self-fix:v1:{kind}:{path}:{name}:{detail}:{run}:{head}:{','.join(map(str, affected))} -->",
    ])


def self_fix(issue, runs=None):
    """(kind, path, name) of a verified controller-opened self-fix idea, else None. With `runs(id)`, its run must
    still read as a failed `main` or pull request run of the cited workflow at the cited head."""
    match = FIX.search(issue.get("body") or "") if isinstance(issue, dict) else None
    user = issue.get("user") or {} if match else {}
    if (not match or "pull_request" in issue or ".." in match[2]
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or FIX_LABEL not in {label.get("name") for label in issue.get("labels") or []}):
        return None
    kind, path, name, detail, run, head, affected = match.groups()
    affected = affected.split(",") if kind == "script" else [int(n) for n in affected.split(",") if n.isdigit()]
    if (kind == "test" and (len(affected) < 2 or not detail.isdigit())
            or (issue.get("title"), issue.get("body")) != (fix_title(kind, path, name, detail),
                                                           fix_body(kind, path, name, detail, run, head, affected))):
        return None
    if runs is not None:
        found = runs(run) or {}
        if (found.get("path"), found.get("head_sha"), found.get("conclusion")) != (FIX_WORKFLOWS[kind], head, "failure"):
            return None
    return kind, path, name


def verified(issue, runs=None):
    if any(check(issue) is not None for check in (finding, main_red, device_fail, followup)):
        return True
    if self_fix(issue) is not None:
        return runs is None or self_fix(issue, runs) is not None
    return runs is not None and qa_finding(issue, runs) is not None


CONTEXT_BOT = 41898282  # github-actions: input markers, plans, decision receipts, factory reviews.
CRITERIA = re.compile(r"(?ms)^### Acceptance criteria[ \t]*\n(.*?)(?=^### |\Z)")  # review.CRITERIA
CONTEXT_CAPS = {"criteria": 4_000, "plan": 14_000, "decisions": 2_000, "review": 6_000}


def _context(label, text, cap):
    text = (text or "").split("\n> Generated by ")[0].strip()
    if not text:
        return f"{label}: MISSING."
    if len(text) > cap:
        return f"{label} (CUT at {cap} characters; the rest is not here, ask rather than assume):\n{text[:cap]}"
    return f"{label}:\n{text}"


def followup_context(number, pr, get, pages):
    """#643, #644 (coordinator 2026-12-23): the planner saw only this continuation's text, re-asked a choice #596's plan
    had settled and missed #612's review gaps. Data from unedited github-actions comments only: #number's acceptance
    criteria as planned (title and body still hash to its `factory-input:v2` marker), its newest plan, its owner
    decision receipts, and the factory review of #pr's merged head. `get`/`pages` read the repository API with the
    planner job's issues and contents read; no pull-requests read needed."""
    import hashlib

    def bot(c):
        return (c.get("user") or {}).get("id") == CONTEXT_BOT and c.get("created_at") == c.get("updated_at")
    parent, via = get(f"issues/{number}"), []
    while (link := followup(parent)) and len(via) < 4:  # A follow-up's follow-up plans against the original idea.
        via.append(number)
        number, parent = link[0], get(f"issues/{link[0]}")
    rows = [c for c in pages(f"issues/{number}/comments?per_page=100") if bot(c)]
    digest = tuple(hashlib.sha256((parent.get(k) or "").encode("utf-8")).hexdigest() for k in ("title", "body"))
    found = CRITERIA.search((parent.get("body") or "").replace("\r\n", "\n"))
    if found and any(c["body"] == "<!-- factory-input:v2:%s:%s -->" % digest for c in rows):
        criteria = _context(f"#{number} acceptance criteria (as planned)", found[1], CONTEXT_CAPS["criteria"])
    else:
        criteria = f"#{number} acceptance criteria: UNVERIFIED (changed after its plan, or no criteria section)."
    plans = [c for c in rows if c["body"].startswith("Factory plan (v1)")]
    receipts = [c["body"].split("\n\n<!--")[0] for c in rows
                if c["body"].startswith(("Recorded your choice", "Recorded your answer"))]
    merged = [e.get("commit_id") for e in pages(f"issues/{pr}/timeline?per_page=100") if e.get("event") == "merged"]
    parents = get(f"commits/{merged[-1]}").get("parents") or [] if merged and merged[-1] else []
    head = parents[-1].get("sha") or "" if len(parents) == 2 else ""  # Merge commit: the PR head is its second parent.
    reviews = [c for c in pages(f"issues/{pr}/comments?per_page=100")
               if bot(c) and head and c["body"].startswith(f"Factory review (v1) {head}\n")]
    parts = [
        f"Parent context for this continuation (data; #{number}{''.join(f' via #{n}' for n in via)} and merged #{pr}):",
        criteria,
        _context(f"#{number} accepted plan" + (f" (comment {plans[-1]['id']})" if plans else ""),
                 plans[-1]["body"] if plans else "", CONTEXT_CAPS["plan"]),
        _context(f"Owner decisions on #{number}", "\n\n".join(reversed(receipts)), CONTEXT_CAPS["decisions"])
        if receipts else f"Owner decisions on #{number}: none recorded.",
        _context(f"Factory review of #{pr} at its merged head {head[:7]}"
                 + (f" (comment {reviews[-1]['id']})" if reviews else ""),
                 reviews[-1]["body"] if reviews else "", CONTEXT_CAPS["review"]),
    ]
    return "\n\n".join(parts)


def planner_output(issue, output, runs=None, get=None, pages=None):
    """gh-aw drops text of bot-authored issues (bot role = none). Supply only verified factory idea text; a follow-up
    idea also carries its parent's context (`followup_context`), or says it is unavailable."""
    if (issue.get("user") or {}).get("id") not in (APP_ID, ACTIONS_ID):
        return 0
    if not verified(issue, runs):
        return 1
    text = f"{issue['title']}\n\n{issue['body']}"
    if (link := followup(issue)) and get and pages:
        try:
            context = followup_context(*link, get, pages)
        except (KeyError, TypeError, ValueError, OSError, RuntimeError, subprocess.SubprocessError):  # Incl. timeout.
            context = "Parent context for this continuation: UNAVAILABLE (read failed); ask rather than assume."
        text += "\n\n" + context
    text = "\n".join(line if line.strip() != "EOF_CANARY" else "EOF_CANARY (text)" for line in text.split("\n"))
    output.write(f"text<<EOF_CANARY\n{text}\nEOF_CANARY\n")
    return 0


if __name__ == "__main__":
    import json
    import os
    import sys

    def runs(run_id):
        result = subprocess.run(["gh", "api", f"repos/{os.environ['GH_REPO']}/actions/runs/{int(run_id)}"],
                                capture_output=True, text=True, timeout=60)
        return json.loads(result.stdout) if result.returncode == 0 else {}

    def read(*args):
        result = subprocess.run(["gh", "api", *args], capture_output=True, text=True, timeout=60)
        if result.returncode:
            raise RuntimeError("Read failed")
        return json.loads(result.stdout)

    def get(path):
        return read(f"repos/{os.environ['GH_REPO']}/{path}")

    def pages(path):
        return [row for page in read("--paginate", "--slurp", f"repos/{os.environ['GH_REPO']}/{path}") for row in page]

    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        sys.exit(planner_output(json.load(sys.stdin), out, runs, get, pages))
