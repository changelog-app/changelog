"""GitHub reads for factory flow metrics: the Project sync and the local dashboard share them.

Keeps facts only (flags, times, numbers, titles), never comment text. With a cache directory every read is kept on disk
and refreshed incrementally; without one (the Action) reads stay in memory under a call budget."""

from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path
import re
import subprocess
import threading
import time
from urllib.parse import urlencode

from .retro import CLOSES
from .watchdog import GitHubOperationError

CI = ".github/workflows/ci.yml"
CONTROLLER = ".github/workflows/factory-controller.yml"
AGENT_QA = ".github/workflows/agent-qa.yml"
# Owner and factory ideas use the idea form; bot design tasks name their idea in a marker.
IDEA = re.compile(r"(?m)^### Problem\s*$")
DESIGN_TASK = re.compile(r"<!-- factory-design:v1:([1-9]\d*) -->")
MARKER = "<!-- factory-"
MENTION = re.compile(r"@copilot\b", re.I)
WEB_FLOW = "noreply@github.com"
FMT = "%Y-%m-%dT%H:%M:%SZ"
# Runs list answers at most 1000 rows per filtered query.
RUN_CAP = 1000
# Back-off before each retry of a read: rate limits, server errors and errors with no HTTP status (network).
RETRY = (2, 10, 30)
FINAL = re.compile(r"\bHTTP (?!403|429|5\d\d)\d{3}\b")


class BudgetExceeded(RuntimeError):
    pass


def stamp(when):
    return when.astimezone(timezone.utc).strftime(FMT)


class Source:
    """Counted GET reads; `cache` is a directory for incremental local runs."""

    def __init__(self, repo, cache=None, budget=None, workers=8):
        self.repo, self.budget, self.workers, self.calls = repo, budget, workers, 0
        self.cache = Path(cache) if cache else None
        self._lock = threading.Lock()
        if self.cache:
            for sub in ("timeline", "jobs", "annotations", "attempts"):
                (self.cache / sub).mkdir(parents=True, exist_ok=True)

    def get(self, path, *headers):
        with self._lock:
            if self.budget is not None and self.calls >= self.budget:
                raise BudgetExceeded(path)
            self.calls += 1
        argv = ["gh", "api", *[a for h in headers for a in ("-H", h)], path]
        env = {k: v for k, v in os.environ.items() if k != "GH_DEBUG"}
        why = "no response"
        for delay in (0,) + RETRY:
            time.sleep(delay)
            try:
                result = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=90)
            except subprocess.TimeoutExpired:
                why = "timed out"
                continue
            if result.returncode == 0:
                return json.loads(result.stdout)
            # gh's stderr is the API's message and status, never the token.
            why = (result.stderr.strip().splitlines() or ["no response"])[-1][:200]
            if FINAL.search(why):
                break
        raise GitHubOperationError(f"{path.split('?')[0]}: {why}")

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
    return {"head": row["head"]["ref"], "merged": row.get("merged_at"), "draft": row.get("draft", False),
            "merge_sha": row.get("merge_commit_sha"),
            "fixes": sorted({int(n) for n in CLOSES.findall(row.get("body") or "")})}


def items(source, since=None):
    """Issues and PRs by number. Incremental with a cache: only rows updated since the last read are fetched."""
    known = {int(k): v for k, v in source.load("items.json", {}).items()}
    last = source.load("meta.json", {}).get("items")
    start = since or last
    query = {"state": "all", "sort": "updated", "direction": "asc"}
    if start:
        query["since"] = start
    begun = stamp(datetime.now(timezone.utc) - timedelta(minutes=5))
    for row in source.pages("repos/" + source.repo + "/issues?" + urlencode(query)):
        known[row["number"]] = issue_facts(row) | {k: v for k, v in known.get(row["number"], {}).items()
                                                   if k in ("head", "merged", "draft", "merge_sha", "fixes")}
    page = 1
    while True:
        batch = source.get(f"repos/{source.repo}/pulls?state=all&sort=updated&direction=desc&per_page=100&page={page}")
        for row in batch:
            if row["number"] in known:
                known[row["number"]].update(pull_facts(row))
        if len(batch) < 100 or start and batch[-1]["updated_at"] < start:
            break
        page += 1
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
        out.update(copilot=bool(MENTION.search(body)), marker=MARKER in body, url=row.get("html_url"))
    elif event == "reviewed":
        out.update(url=row.get("html_url"), state=row.get("state"))
    elif event == "committed":
        committer = row.get("committer") or {}
        out.update(t=committer.get("date"), web=committer.get("email") == WEB_FLOW, url=row.get("html_url"),
                   human=False)
    elif event == "closed":
        out["reason"] = row.get("state_reason")
    return out


KEEP = {"labeled", "unlabeled", "assigned", "unassigned", "commented", "reviewed", "committed", "closed", "reopened",
        "merged", "added_to_merge_queue", "removed_from_merge_queue", "ready_for_review", "convert_to_draft",
        "head_ref_force_pushed", "copilot_work_started", "copilot_work_finished", "copilot_work_finished_failure"}


def timelines(source, rows):
    """Normalized timeline events per item, refetched only when the item's updated_at moved."""
    def one(item):
        name = f"timeline/{item['n']}.json"
        cached = source.load(name, None)
        if cached and cached["updated"] == item["updated"]:
            return item["n"], cached["events"]
        events = [event_facts(e) for e in source.pages(f"repos/{source.repo}/issues/{item['n']}/timeline")
                  if e.get("event") in KEEP]
        source.save(name, {"updated": item["updated"], "events": events})
        return item["n"], events
    return dict(source.each(one, rows))


def run_facts(row):
    trigger = row.get("triggering_actor") or row.get("actor") or {}
    return {"id": row["id"], "path": row["path"], "event": row["event"], "attempt": row["run_attempt"],
            "number": row["run_number"], "branch": row.get("head_branch"), "sha": row["head_sha"],
            "created": row["created_at"], "updated": row["updated_at"], "status": row["status"],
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
    windows = [(start, end)]
    while windows:
        a, b = windows.pop()
        query = urlencode({"created": f"{stamp(a)}..{stamp(b - timedelta(seconds=1))}"})
        first = source.get(f"{base}?{query}&per_page=100&page=1")
        if first["total_count"] >= RUN_CAP and b - a > timedelta(minutes=10):
            windows += [(a, a + (b - a) / 2), (a + (b - a) / 2, b)]
            continue
        rows = first["workflow_runs"]
        page = 2
        while len(rows) < first["total_count"] and len(rows) == 100 * (page - 1):
            rows += source.get(f"{base}?{query}&per_page=100&page={page}")["workflow_runs"]
            page += 1
        for row in rows:
            known[row["id"]] = run_facts(row)
    source.save(name, known)
    source.save("meta.json", source.load("meta.json", {}) | {name: stamp(end - timedelta(minutes=5))})
    return known


def job_facts(row):
    out = {"id": row["id"], "name": row["name"], "attempt": row.get("run_attempt", 1), "labels": row["labels"],
           "created": row.get("created_at"), "started": row.get("started_at"), "completed": row.get("completed_at"),
           "conclusion": row.get("conclusion"), "runner": bool(row.get("runner_name"))}
    if row["name"] == "testflight":
        out["steps"] = [[s["name"], s.get("conclusion")] for s in row.get("steps") or []]
    return out


def jobs(source, selected):
    """Jobs of every attempt for completed runs; a run with a newer attempt is read again."""
    def one(run):
        name = f"jobs/{run['id']}.json"
        cached = source.load(name, None)
        if cached and cached["attempt"] == run["attempt"]:
            return run["id"], cached["jobs"]
        try:
            rows = [job_facts(j) for j in source.pages(
                f"repos/{source.repo}/actions/runs/{run['id']}/jobs?filter=all", "jobs")]
        except GitHubOperationError as error:
            # One unreadable run costs its Mac minutes and per-attempt rounds (run conclusion stands in), not the sync.
            print(f"::warning::Jobs unread for run {run['id']}: {error}")
            return run["id"], None
        if run["status"] == "completed":
            source.save(name, {"attempt": run["attempt"], "jobs": rows})
        return run["id"], rows
    return {rid: rows for rid, rows in source.each(one, selected) if rows is not None}


def annotations(source, job_ids):
    """First 300 characters of each check-run annotation on failed jobs (public CI output)."""
    def one(job_id):
        name = f"annotations/{job_id}.json"
        cached = source.load(name, None)
        if cached is not None:
            return job_id, cached
        rows = [(a.get("message") or "")[:300] for a in source.get(f"repos/{source.repo}/check-runs/{job_id}/annotations")]
        source.save(name, rows)
        return job_id, rows
    return dict(source.each(one, job_ids))


def attempts(source, selected):
    """Who triggered each earlier attempt of a re-run run: [(attempt, login, human, created)]."""
    def one(run):
        name = f"attempts/{run['id']}.json"
        cached = source.load(name, None)
        if cached and len(cached) == run["attempt"] - 1:
            return run["id"], cached
        rows = []
        for n in range(1, run["attempt"]):
            row = source.get(f"repos/{source.repo}/actions/runs/{run['id']}/attempts/{n}")
            trigger = row.get("triggering_actor") or {}
            rows.append([n, trigger.get("login"), human(trigger), row.get("run_started_at") or row["created_at"]])
        source.save(name, rows)
        return run["id"], rows
    return dict(source.each(one, selected))


def snapshot(source, start, now, deep=True):
    """Everything the dashboard reads. `deep` adds all-workflow runs, re-run attempts and failed-job annotations."""
    known = items(source)
    events = timelines(source, list(known.values()))
    ci = runs(source, start, now, "ci.yml")
    qa = runs(source, start, now, "agent-qa.yml")
    every = runs(source, start, now) if deep else {}
    selected = [r for r in list(ci.values()) + list(qa.values()) if r["status"] == "completed"]
    job_rows = jobs(source, selected)
    failed = [j["id"] for rid, rows in job_rows.items() for j in rows
              if j["conclusion"] == "failure" and ci.get(rid, {}).get("event") == "pull_request"] if deep else []
    notes = annotations(source, failed) if deep else {}
    reruns = attempts(source, [r for r in every.values() if r["attempt"] > 1 and r["status"] == "completed"]) if deep else {}
    return {"items": known, "events": events, "runs": {**every, **ci, **qa}, "jobs": job_rows,
            "annotations": notes, "attempts": reruns}
