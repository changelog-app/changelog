"""GitHub reads for factory flow metrics: the Project sync and the local dashboard share them.

Keeps facts only (flags, times, numbers, titles), never comment text. With a cache directory every read is kept on disk
and refreshed incrementally; without one (the Action) reads stay in memory under a call budget."""

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import io
import json
import os
from pathlib import Path
import re
import subprocess
import threading
import time
from urllib.parse import urlencode
import zipfile

from . import assignment
from .assignment import STANDS
from .decisions import CUSTOM, RECEIPT
from .flow import ASK as ASKED, BUILDER, cause
from .owner_identity import owner_login
from .retro import CLOSES
from .watchdog import PART_LINE, GitHubOperationError

CI = ".github/workflows/ci.yml"
CONTROLLER = ".github/workflows/factory-controller.yml"
AGENT_QA = ".github/workflows/agent-qa.yml"  # Retired 2026-12-29 (ADR 0018); its old runs stay in the charts.
# Owner and factory ideas use the idea form; bot design tasks name their idea in a marker.
IDEA = re.compile(r"(?m)^### Problem\s*$")
DESIGN_TASK = re.compile(r"<!-- factory-design:v1:([1-9]\d*) -->")
# Comments the factory posts with the owner's token end with one of these markers (a quote elsewhere doesn't count).
AUTOMATION = re.compile(r"<!-- factory-(?:watchdog:(?:nudge|conflict)|review-fix|diagnose-fix|copilot-retry|batch|"
                        r"dependabot-launch|design-(?:feedback|approved|final|fix)|repair:(?:parked|unparked)|heartbeat|"
                        r"input):v\d[^>]*-->\s*\Z")
# Bot comments that ask the owner something on the item.
ASK = re.compile(r"<!-- factory-(?:decision:v3|design-round:v1|design-ask:v1|dependabot-decision:v3):")
# A laptop agent posting for the owner says so (coordinator relays); a flag only, the text isn't kept.
RELAY = re.compile(r"(?i)\b(?:relay(?:ed|ing)?|on the owner's behalf|on behalf of the owner|owner (?:says|asked|decided))\b")
ANSWER_KIND = re.compile(r"<!-- factory-answer:v1:[^>]*:(reaction|source|inbox):[1-9]\d*:")
# Cache layout versions: older timeline, attempt and annotation files are read again.
VERSION, TIMELINE = 2, 7
MENTION = re.compile(r"@copilot\b", re.I)
# The factory's agents name their workflow and run in the comment they leave.
AGENT = re.compile(r'<!-- gh-aw-execution: \{[^>]*"aw_workflow_id":"([a-z-]+)","run_id":"([1-9]\d*)"')
# What the factory's own comments say about where an item stands (`Flow.step`): {fact: pattern}, the value from its group.
FACTS = {name: re.compile(rx) for name, rx in {
    "dropped": r"<!-- factory-dropped:v1:(\d+) -->", "no_mac": r"<!-- factory-no-mac:v1:(\d+) -->",
    "review": r"<!-- factory-(?:last-)?review-(requested|failed):v1:", "fix": r"\AFix round (\d) of 2 for ",
    "repair": r"<!-- factory-repair-waits:v1:(\w+) -->", "part": r"<!-- factory-part:v1:\d+:\d+:(\w+) -->",
    "final": r"<!-- (factory-review-hold):v1:", "held": r"<!-- factory-held:v1:[a-f0-9]{40}:(?!conflict)(\w+) -->",
    "conflict": r"<!-- factory-held:v1:([a-f0-9]{40}):conflict -->",
    "verdict": r"\AFactory (?:last )?review \(v1\) ([a-f0-9]{40}\s+Verdict: (?:clean|must-fix))\n",
    "parked": r"\AParked: [^\n]+\nResume when: (?:issue #(\d+) is completed|the owner answers)"}.items()}
WEB_FLOW = "noreply@github.com"
FMT = "%Y-%m-%dT%H:%M:%SZ"
# Runs list answers at most 1000 rows per filtered query.
RUN_CAP = 1000
# Back-off before each retry of a read: rate limits, server errors and errors with no HTTP status (network).
RETRY = (2, 10, 30)
STATUS = re.compile(r"\bHTTP (\d{3})\b")
FINAL = re.compile(r"\bHTTP (?!403|429|5\d\d)\d{3}\b")


class BudgetExceeded(RuntimeError):
    pass


def stamp(when):
    return when.astimezone(timezone.utc).strftime(FMT)


class Source:
    """Counted GET reads; `cache` is a directory for incremental local runs. `once`: a path asked again gets the first answer,
    for a short run whose parts need the same lists."""

    def __init__(self, repo, cache=None, budget=None, workers=8, once=False):
        self.repo, self.budget, self.workers, self.calls = repo, budget, workers, 0
        self.kept = {} if once else None
        self.cache = Path(cache) if cache else None
        self._lock = threading.Lock()
        if self.cache:
            # Titles, logins and times stay readable by this user only.
            os.umask(0o077)
            for sub in ("", "timeline", "jobs", "annotations", "attempts", "builds"):
                (self.cache / sub).mkdir(parents=True, exist_ok=True)
                os.chmod(self.cache / sub, 0o700)

    def run(self, argv, what):
        """One gh call; every attempt counts toward the budget. Errors carry the HTTP status only (logs are public)."""
        env = {k: v for k, v in os.environ.items() if k != "GH_DEBUG"}
        why, raw = "no response", argv[-1].endswith("/zip")
        for delay in (0,) + RETRY:
            with self._lock:
                if self.budget is not None and self.calls >= self.budget:
                    raise BudgetExceeded(what)
                self.calls += 1
            time.sleep(delay)
            try:
                result = subprocess.run(argv, env=env, capture_output=True, text=not raw, timeout=90)
            except subprocess.TimeoutExpired:
                why = "timed out"
                continue
            if result.returncode == 0:
                return result.stdout if raw else json.loads(result.stdout)
            if raw:
                result.stdout, result.stderr = "", result.stderr.decode(errors="replace")
            try:
                partial = json.loads(result.stdout) if result.stdout.strip().startswith("{") else None
            except ValueError:
                partial = None
            if isinstance(partial, dict) and "data" in partial:
                return partial  # GraphQL answered with errors beside data; graphql() decides.
            status = STATUS.search(result.stderr)
            why = f"HTTP {status[1]}" if status else "API error" if result.stderr.startswith("gh:") else "network error"
            if FINAL.search(result.stderr) or why == "API error":
                break
        raise GitHubOperationError(f"{what}: {why}")

    def get(self, path, *headers):
        if self.kept and path in self.kept:
            return self.kept[path]
        out = self.run(["gh", "api", *[a for h in headers for a in ("-H", h)], path], path.split("?")[0])
        if self.kept is not None:
            self.kept[path] = out
        return out

    def graphql(self, query):
        out = self.run(["gh", "api", "graphql", "-f", f"query={query}"], "graphql")
        # A number that isn't a PR any more resolves to null; anything else stops the read.
        errors = {e.get("type", "ERROR") for e in out.get("errors") or []} - {"NOT_FOUND"}
        if errors or not out.get("data"):
            raise GitHubOperationError("graphql: " + ",".join(sorted(errors or {"NO_DATA"})))
        return out["data"]

    def pages(self, path, key=None):
        rows, page = [], 1
        while True:
            sep = "&" if "?" in path else "?"
            batch = self.get(f"{path}{sep}per_page=100&page={page}")
            items = batch[key] if key else batch
            if not isinstance(items, list):
                raise ValueError("Invalid page")
            rows += items
            if len(items) < 100:
                return rows
            page += 1

    def load(self, name, default):
        if not self.cache or not (self.cache / name).exists():
            return default
        return json.loads((self.cache / name).read_text())

    def save(self, name, data):
        if self.cache:
            tmp = self.cache / f"{name}.tmp"
            tmp.write_text(json.dumps(data, separators=(",", ":")))
            os.replace(tmp, self.cache / name)

    def each(self, fn, values):
        with ThreadPoolExecutor(max_workers=self.workers) as pool:
            return list(pool.map(fn, values))


def human(user):
    return bool(user) and user.get("type") == "User"


def issue_facts(row):
    body = row.get("body") or ""
    design = DESIGN_TASK.search(body)
    return {"n": row["number"], "node": row["node_id"], "pr": "pull_request" in row, "title": row["title"],
            "url": row["html_url"],
            "by": row["user"]["login"], "human": human(row["user"]), "created": row["created_at"],
            "updated": row["updated_at"], "closed": row.get("closed_at"), "state": row["state"],
            "reason": row.get("state_reason"), "labels": sorted(label["name"] for label in row["labels"]),
            "assignees": sorted(a["login"] for a in row["assignees"]),
            "idea": not row.get("pull_request") and bool(IDEA.search(body)),
            "design_for": int(design[1]) if design and not row.get("pull_request") else None}


def pull_facts(row):
    # `fixes` from the body is a fallback; `closing_links` replaces it with GitHub's own same-repository links.
    base = (row.get("base") or {}).get("repo") or {}
    fork = (row["head"].get("repo", base) or {}).get("id") != base.get("id")
    return {"head": row["head"]["ref"], "sha": row["head"].get("sha"), "fork": fork, "merged": row.get("merged_at"), "draft": row.get("draft", False),
            "merge_sha": row.get("merge_commit_sha"),
            "fixes": sorted({int(n) for n in CLOSES.findall(row.get("body") or "")}),
            "part": sorted({int(n) for n in PART_LINE.findall(row.get("body") or "")})}


def closing_links(source, numbers):
    """{PR: [issue numbers it closes in this repository]} from GitHub's closing references, 40 PRs a query."""
    owner, name = source.repo.split("/")
    out = {}
    numbers = sorted(numbers)
    for i in range(0, len(numbers), 40):
        fields = " ".join(f"p{n}:pullRequest(number:{int(n)}){{closingIssuesReferences(first:20){{nodes{{number "
                          "repository{nameWithOwner}}}}" for n in numbers[i:i + 40])
        data = source.graphql(f'query{{repository(owner:{json.dumps(owner)},name:{json.dumps(name)}){{{fields}}}}}')
        for n in numbers[i:i + 40]:
            nodes = ((data["repository"].get(f"p{n}") or {}).get("closingIssuesReferences") or {}).get("nodes") or []
            out[n] = sorted({x["number"] for x in nodes if x["repository"]["nameWithOwner"] == source.repo})
    return out


def items(source, since=None):
    """Issues and PRs by number. Incremental with a cache: only rows updated since the last read are fetched."""
    known = {int(k): v for k, v in source.load("items.json", {}).items()}
    # An older cache has PRs without `part`: read every PR once.
    old = any(i["pr"] and "part" not in i for i in known.values())
    last = source.load("meta.json", {}).get("items")
    start = since or last
    query = {"state": "all", "sort": "updated", "direction": "asc"}
    if start:
        query["since"] = start
    begun = stamp(datetime.now(timezone.utc) - timedelta(minutes=5))
    for row in source.pages("repos/" + source.repo + "/issues?" + urlencode(query)):
        known[row["number"]] = issue_facts(row) | {k: v for k, v in known.get(row["number"], {}).items()
                                                   if k in ("head", "sha", "fork", "merged", "draft", "merge_sha", "fixes", "part")}
    page, touched = 1, set()
    while True:
        batch = source.get(f"repos/{source.repo}/pulls?state=all&sort=updated&direction=desc&per_page=100&page={page}")
        for row in batch:
            if row["number"] in known:
                known[row["number"]].update(pull_facts(row))
                touched.add(row["number"])
        if len(batch) < 100 or start and not old and batch[-1]["updated_at"] < start:
            break
        page += 1
    stale = touched | {n for n, i in known.items() if i["pr"] and "links" not in i}
    for n, links in closing_links(source, stale).items():
        known[n].update(fixes=links, links=True)
    source.save("items.json", known)
    source.save("meta.json", source.load("meta.json", {}) | {"items": begun})
    return known


def event_facts(row):
    actor = row.get("actor") or row.get("user") or {}
    event = row.get("event")
    out = {"e": event, "t": row.get("created_at") or row.get("submitted_at"), "by": actor.get("login"),
           "human": human(actor), "app": (row.get("performed_via_github_app") or {}).get("slug")}
    if event in ("labeled", "unlabeled"):
        out["label"] = row["label"]["name"]
    elif event in ("assigned", "unassigned"):
        out["to"] = (row.get("assignee") or {}).get("login")
    elif event == "commented":
        body = row.get("body") or ""
        out.update(copilot=bool(MENTION.search(body)), marker=bool(AUTOMATION.search(body)), ask=bool(ASK.search(body)),
                   relay=bool(RELAY.search(body)), url=row.get("html_url"))
        answer = RECEIPT.search(body) or CUSTOM.search(body)
        if answer and not out["human"]:
            kind = ANSWER_KIND.search(body)
            out.update(answer=kind[1] if kind else "custom", answered=answer[2] if answer.re is RECEIPT else answer[1])
        for name, rx in FACTS.items() if not out["human"] else ():
            if match := rx.search(body):
                out[name] = int(match[1]) if (match[1] or "").isdigit() else match[1] or "answer"
        agent = None if out["human"] else AGENT.search(body)
        if agent:
            out["agent"] = [agent[1], int(agent[2])]
    elif event == "reviewed":
        out.update(url=row.get("html_url"), state=row.get("state"))
    elif event == "committed":
        committer = row.get("committer") or {}
        out.update(t=committer.get("date"), web=committer.get("email") == WEB_FLOW, url=row.get("html_url"),
                   human=False)
    elif event == "closed":
        out["reason"] = row.get("state_reason")
    elif event in ("blocked_by_added", "blocked_by_removed"):
        # A blocker in another repository is left out: its close can't be seen here.
        other = row.get("blocked_by") or {}
        here = f"/repos/{(other.get('repository') or {}).get('full_name')}/" in (row.get("url") or "")
        out["blocker"] = other.get("number") if here else None
    return out


KEEP = {"labeled", "unlabeled", "assigned", "unassigned", "commented", "reviewed", "committed", "closed", "reopened",
        "merged", "added_to_merge_queue", "removed_from_merge_queue", "ready_for_review", "convert_to_draft",
        "head_ref_force_pushed", "blocked_by_added", "blocked_by_removed", "copilot_work_started",
        "copilot_work_finished", "copilot_work_finished_failure"}


def timelines(source, rows):
    """Normalized timeline events per item, refetched only when the item's updated_at moved."""
    def one(item):
        name = f"timeline/{item['n']}.json"
        cached = source.load(name, None)
        # Versions 4 to 6 lack only what an open item waits for.
        if cached and cached["updated"] == item["updated"] and (cached.get("v") == TIMELINE or item["state"] == "closed" and cached.get("v") in (4, 5, 6)):
            return item["n"], cached["events"]
        events = [event_facts(e) for e in source.pages(f"repos/{source.repo}/issues/{item['n']}/timeline")
                  if e.get("event") in KEEP]
        source.save(name, {"updated": item["updated"], "events": events, "v": TIMELINE})
        return item["n"], events
    return dict(source.each(one, rows))


def run_facts(row):
    trigger = row.get("triggering_actor") or row.get("actor") or {}
    return {"id": row["id"], "path": row["path"], "event": row["event"], "attempt": row["run_attempt"],
            "number": row["run_number"], "branch": row.get("head_branch"), "sha": row["head_sha"],
            "created": row["created_at"], "updated": row["updated_at"], "status": row["status"],
            "started": row.get("run_started_at") or row["created_at"],
            "conclusion": row.get("conclusion"), "trigger": trigger.get("login"), "human": human(trigger),
            "url": row["html_url"], "title": row["display_title"] if row["event"] == "workflow_dispatch" else None}


def runs(source, start, end, workflow=None):
    """Workflow runs created in [start, end), split so no window hits the list cap. Cached runs from windows older
    than the last read minus three days (late re-runs) are kept as they are."""
    base = f"repos/{source.repo}/actions/" + (f"workflows/{workflow}/runs" if workflow else "runs")
    name = f"runs-{workflow or 'all'}.json"
    known = {int(k): v for k, v in source.load(name, {}).items()}
    last = source.load("meta.json", {}).get(name)
    if last:
        start = max(start, datetime.fromisoformat(last.replace("Z", "+00:00")) - timedelta(days=3))
    def read(window, page):
        a, b = window
        query = urlencode({"created": f"{stamp(a)}..{stamp(b - timedelta(seconds=1))}"})
        return source.get(f"{base}?{query}&per_page=100&page={page}")
    windows, rows, rest = [(start, end)], [], []
    while windows:
        split = []
        for (a, b), first in zip(windows, source.each(lambda w: read(w, 1), windows)):
            if first["total_count"] >= RUN_CAP and b - a > timedelta(minutes=10):
                split += [(a, a + (b - a) / 2), (a + (b - a) / 2, b)]
                continue
            rows.append((a, 1, first["workflow_runs"]))
            last_page = -(-min(first["total_count"], RUN_CAP) // 100)
            rest += [((a, b), page) for page in range(2, last_page + 1)]
        windows = split
    # Pages are slow (about 2 s each), so they are read side by side.
    for (window, page), batch in zip(rest, source.each(lambda job: read(*job), rest)):
        rows.append((window[0], page, batch["workflow_runs"]))
    # Newest first: metrics break ties between runs of the same second by this order.
    for _, _, batch in sorted(rows, key=lambda r: (-r[0].timestamp(), r[1])):
        known.update((row["id"], run_facts(row)) for row in batch)
    source.save(name, known)
    source.save("meta.json", source.load("meta.json", {}) | {name: stamp(end - timedelta(minutes=5))})
    return known


def builds(get, repo):
    """The Mac builder's newest hundred runs: what moved lately. An idea's own may be older, see `runs`."""
    rows = get(f"repos/{repo}/actions/workflows/{Path(BUILDER).name}/runs?per_page=100")["workflow_runs"]
    return {row["id"]: run_facts(row) for row in rows}


def pushed(get, repo):
    """{the Mac builder's branches: the one each was built on top of, or None}. A merge deletes its own."""
    out = {}
    for row in get(f"repos/{repo}/git/matching-refs/heads/mac-builder/"):
        stands = STANDS.fullmatch(get(f"repos/{repo}/commits/{row['object']['sha']}")["commit"]["message"].strip())
        out[row["ref"].removeprefix("refs/heads/")] = stands and stands[2]
    return out


class Reads(assignment.Reads):
    """`assignment`'s reads through a Source: its retries and budget, lists page by page."""

    def __init__(self, source):
        super().__init__(source.repo)
        self.source = source

    def __call__(self, path):
        full = f"repos/{self.repo}/{path}"
        if path.startswith(("issues", "pulls")) and path.endswith("per_page=100"):
            return self.source.pages(full.removesuffix("per_page=100").rstrip("?&"))
        return self.source.get(full)


def same_files(read):
    """{planned idea: [the current work it waits for because of its app files, if that is certain]}. `assignment.start_on` decides,
    and its reason names them: the one the controller logs."""
    allowed = frozenset(json.loads(os.environ.get("ALLOWED_AUTHORS") or json.dumps([owner_login()])))
    issues, pulls, _, taken = assignment.survey(read)
    stands, out = assignment.standing(read, issues), {}
    busy = assignment.in_flight(read, issues, pulls, taken, allowed, stands)
    for issue in issues:
        n, on = issue["number"], assignment.labels(issue)
        # The others have an earlier reason (`Flow.step`): no need to read their plans.
        if "plan:posted" not in on or on & (assignment.STOP | assignment.DESIGN_HOLD | {ASKED}) or assignment.waiting(issue) or n in busy:
            continue
        why, base = assignment.start_on(read, issue, None, issues, pulls, busy, stands)
        if why and not base:
            sure = re.findall(r"#(\d+) changes ", why)
            out[n] = [sorted(map(int, sure or re.findall(r"#(\d+)", why))), bool(sure)]
    return out


def starts(source):
    """What a planned idea's line says before its build. `first`: who gets the next Mac before it. `same`: `same_files`."""
    read, out = Reads(source), {"first": ("", []), "same": {}}
    for name, ask in (("first", lambda: assignment.finishing(read, read.repo)), ("same", lambda: same_files(read))):
        try:
            out[name] = ask()
        except (GitHubOperationError, AttributeError, KeyError, TypeError, ValueError):
            pass  # Only a line's words: the rest of the board goes on.
    return out


def job_facts(row, timed=False):
    out = {"id": row["id"], "name": row["name"], "attempt": row.get("run_attempt", 1), "labels": row["labels"],
           "created": row.get("created_at"), "started": row.get("started_at"), "completed": row.get("completed_at"),
           "conclusion": row.get("conclusion"), "runner": bool(row.get("runner_name"))}
    if row["name"] == "testflight":
        out["steps"] = [[s["name"], s.get("conclusion")] for s in row.get("steps") or []]
    elif timed:
        out["steps"] = [[s["name"], s.get("started_at"), s.get("completed_at")] for s in row.get("steps") or []
                        if s.get("conclusion") != "skipped"]
    return out


def jobs(source, selected):
    """Jobs of every attempt; a run still going at the last read or with a newer attempt is read again."""
    def one(run):
        name = f"jobs/{run['id']}.json"
        cached = source.load(name, None)
        whole = cached and (run["path"] != BUILDER or all("steps" in j for j in cached["jobs"]))  # Older files have none.
        if whole and cached["attempt"] == run["attempt"] and not cached.get("open"):
            return run["id"], cached["jobs"]
        try:
            rows = [job_facts(j, run["path"] == BUILDER) for j in source.pages(
                f"repos/{source.repo}/actions/runs/{run['id']}/jobs?filter=all", "jobs")]
        except GitHubOperationError as error:
            # One unreadable run costs its Mac minutes and per-attempt rounds (run conclusion stands in), not the sync.
            print(f"::warning::Jobs unread for run {run['id']}: {error}")
            return run["id"], None
        # A run still going is kept for the picked idea, and read again.
        source.save(name, {"attempt": run["attempt"], "jobs": rows, "open": run["status"] != "completed"})
        return run["id"], rows
    return {rid: rows for rid, rows in source.each(one, selected) if rows is not None}


COMMAND = re.compile(r"(?:^|[;&({]|\b(?:do|time)\b)\s*(?:\w+=\S+ +)*(?:/[\w./-]*/)?builder (build|look|unit|ui|round|lint)\b")
SAID = re.compile(r"(\d{4}-\d\d-\d\dT[\d:]{8})\.\d+Z \w+: ")


def build_steps(data):
    """[[command, start, end]] of the agent's builds and tests, oldest first, from the files a Mac build saved. File times
    are the ends. Starts: the log's name (`20261228T101500.123456-look.log`); before #794 logs were only numbered, so the
    agent's own command list has them, and a command starts at the end of the one before at the earliest."""
    with zipfile.ZipFile(io.BytesIO(data)) as files:
        ends = {i.filename: datetime(*i.date_time, tzinfo=timezone.utc) for i in files.infolist()}
        asked, when = [], None
        for line in files.read("commands.txt").decode(errors="replace").splitlines() if "commands.txt" in ends else []:
            said = SAID.match(line)
            when = datetime.fromisoformat(said[1] + "+00:00") if said else when
            # A search for "builder build" in quotes runs nothing.
            for name in COMMAND.findall(re.sub(r"'[^']*'|\"[^\"]*\"", "", line[said.end():] if said else line)):
                asked.append((name, when))
    out, free = [], None
    logs = sorted(name for name in ends if re.fullmatch(r"logs/[\dT.]+-\w+\.log", name))
    named = lambda log: datetime.strptime(Path(log).stem[:15], "%Y%m%dT%H%M%S").replace(tzinfo=timezone.utc)
    for log, later in zip(logs, logs[1:] + [None]):
        stem, name = Path(log).stem.split("-")
        end = ends.get(log[:-3] + "exit", ends[log])
        if name == "first":  # Runs while the agent writes; from its next command on, the agent waits for it.
            if not later or named(later) >= end:
                continue
            name, start = "build", named(later)
        elif "T" in stem:
            start = named(log)
        else:
            i = next((i for i, (known, _) in enumerate(asked) if known == name), None)
            start = asked[i][1] if i is not None else end
            asked = asked[i + 1:] if i is not None else asked
        start = min(max(start, free or start), end)
        out.append([name, stamp(start), stamp(end)])
        free = end
    return out


def build_log(source, run):
    """`build_steps` of one finished Mac build, read once. Empty when its files are gone (kept 14 days) or damaged."""
    name = f"builds/{run['id']}-{run['attempt']}.json"
    cached = source.load(name, None)
    if cached is not None:
        return cached
    saved = [a for a in source.pages(f"repos/{source.repo}/actions/runs/{run['id']}/artifacts", "artifacts")
             if a["name"].startswith("mac-builder") and not a["expired"]]
    newest = max(saved, key=lambda a: a["created_at"], default=None)
    try:
        steps = build_steps(source.get(f"repos/{source.repo}/actions/artifacts/{newest['id']}/zip")) if newest else []
    except zipfile.BadZipFile:
        steps = []
    source.save(name, steps)
    return steps


def annotations(source, job_ids):
    """Cause code per failed job from its check-run annotations (`flow.CAUSES`); no message text is kept."""
    def one(job_id):
        name = f"annotations/{job_id}.json"
        cached = source.load(name, None)
        if isinstance(cached, dict) and cached.get("v") == VERSION:
            return job_id, cached["cause"]
        rows = cached if isinstance(cached, list) else [
            (a.get("message") or "")[:300] for a in source.get(f"repos/{source.repo}/check-runs/{job_id}/annotations")]
        code = cause(rows)
        source.save(name, {"v": VERSION, "cause": code})
        return job_id, code
    return dict(source.each(one, job_ids))


def attempts(source, selected):
    """Earlier attempts of a re-run run: [(attempt, login, human, started, conclusion)]."""
    def one(run):
        name = f"attempts/{run['id']}.json"
        cached = source.load(name, None)
        if isinstance(cached, dict) and cached.get("v") == VERSION and len(cached["rows"]) == run["attempt"] - 1:
            return run["id"], cached["rows"]
        rows = []
        try:
            for n in range(1, run["attempt"]):
                row = source.get(f"repos/{source.repo}/actions/runs/{run['id']}/attempts/{n}")
                trigger = row.get("triggering_actor") or {}
                rows.append([n, trigger.get("login"), human(trigger), row.get("run_started_at") or row["created_at"],
                             row.get("conclusion")])
        except GitHubOperationError as error:
            print(f"::warning::Attempts unread for run {run['id']}: {error}")
            return run["id"], None
        source.save(name, {"v": VERSION, "rows": rows})
        return run["id"], rows
    return {rid: rows for rid, rows in source.each(one, selected) if rows is not None}


def snapshot(source, start, now, deep=True):
    """Everything the dashboard reads. `deep` adds all-workflow runs, re-run attempts and failed-job annotations."""
    known = items(source)
    events = timelines(source, list(known.values()))
    ci = runs(source, start, now, "ci.yml")
    every = runs(source, start, now) if deep else {}
    # Tests of an open PR and a Mac build count while they run.
    selected = [r for r in ci.values() if r["status"] == "completed"
                or r["event"] == "pull_request" and r["path"] == CI]
    selected += [r for r in every.values() if r["path"] in (BUILDER, AGENT_QA)]
    job_rows = jobs(source, selected)
    failed = [j["id"] for rid, rows in job_rows.items() for j in rows
              if j["conclusion"] == "failure" and ci.get(rid, {}).get("event") == "pull_request"] if deep else []
    notes = annotations(source, failed) if deep else {}
    reruns = attempts(source, [r for r in ({**every, **ci}).values() if r["attempt"] > 1])
    return {"items": known, "events": events, "runs": {**every, **ci}, "jobs": job_rows,
            "annotations": notes, "attempts": reruns, "pushed": pushed(source.get, source.repo)} | starts(source)
