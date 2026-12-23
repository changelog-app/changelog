"""Factory flow facts from a `flow_fetch` snapshot: kind, stage, dates, CI rounds, where time goes, CI health and
interventions. Pure, no I/O. The Project sync and the local dashboard share it, so both use the same definitions."""

from bisect import bisect_right
from collections import defaultdict
from datetime import datetime, timedelta, timezone
import re

COPILOT = "Copilot"
STAGES = ("Idea", "Design", "Planned", "Building", "In CI", "Fixing", "Merge queue", "Shipped", "Shelved")
KINDS = ("Idea", "App PR", "Design PR", "Factory PR", "Dependabot", "Ask")
MAC = re.compile(r"\A(?:xcode|macos)", re.I)
QUEUE_BRANCH = re.compile(r"\Agh-readonly-queue/main/pr-([1-9]\d*)-")
CI = ".github/workflows/ci.yml"
AGENT_QA = ".github/workflows/agent-qa.yml"
CONTROLLER = ".github/workflows/factory-controller.yml"
DESIGNING = {"design:needed", "design:iterating"}
ASK = "needs:decision"
# Where time goes, highest priority first: a moment counts once, for the first segment active then.
SEGMENTS = ("Merge queue", "Owner wait", "Design", "Fix rounds", "Copilot coding", "CI running", "Mac wait",
            "Gate wait", "Seat wait", "Planning", "TestFlight", "Other")
INTERVENTIONS = {"a": "Answers and comments", "b": "Steering Copilot", "c": "Reruns and dispatches",
                 "d": "Queue and label ops", "e": "Laptop-built PRs", "f": "Pushes to Copilot branches"}
OPS = {"labeled", "unlabeled", "closed", "reopened", "added_to_merge_queue", "removed_from_merge_queue", "merged",
       "ready_for_review", "convert_to_draft", "head_ref_force_pushed"}
# Copilot assigns itself and the owner as the owner when it opens its PR; the controller assigns as the owner too.
CREATION = timedelta(seconds=60)
PUSH_LAG = timedelta(minutes=10)


def ts(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00")) if value else None


def hours(a, b):
    return round((b - a).total_seconds() / 3600, 2) if a and b else None


def first(events, kind, **match):
    return min((ts(e["t"]) for e in events if e["e"] == kind and all(e.get(k) == v for k, v in match.items())),
               default=None)


def spans(events, on, off, now, **match):
    """[(start, end)] between matching on/off events (open span ends at `now`)."""
    out, start = [], None
    for e in sorted(events, key=lambda e: e["t"] or ""):
        if not all(e.get(k) == v for k, v in match.items()):
            continue
        if e["e"] == on and start is None:
            start = ts(e["t"])
        elif e["e"] in off and start is not None:
            out.append((start, ts(e["t"])))
            start = None
    if start is not None:
        out.append((start, now))
    return out


def kind(item):
    if not item["pr"]:
        return "Idea" if item["idea"] else "Ask"
    if item["head"].startswith("dependabot/"):
        return "Dependabot"
    return "App PR" if item["head"].startswith("copilot/") else "Factory PR"


class Flow:
    """Indexes one snapshot. `now` bounds open spans."""

    def __init__(self, snap, now):
        self.snap, self.now = snap, now
        self.items, self.events = snap["items"], snap["events"]
        self.runs, self.jobs = snap["runs"], snap["jobs"]
        tasks = {n: i["design_for"] for n, i in self.items.items() if i.get("design_for")}
        self.ideas_of, self.prs_of, self.design_prs = defaultdict(set), defaultdict(set), defaultdict(set)
        for n, item in self.items.items():
            if not item["pr"]:
                continue
            for target in item.get("fixes", []):
                if target in tasks:
                    self.design_prs[tasks[target]].add(n)
                elif self.items.get(target, {}).get("idea"):
                    self.ideas_of[n].add(target)
                    self.prs_of[target].add(n)
        self.tasks = defaultdict(set)
        for task, idea in tasks.items():
            self.tasks[idea].add(task)
        self.ci_runs = self._ci_runs()

    def kind(self, n):
        item = self.items[n]
        if item["pr"] and kind(item) == "App PR" and not self.ideas_of[n] and any(n in prs for prs in self.design_prs.values()):
            return "Design PR"
        return kind(item)

    def _ci_runs(self):
        """CI runs per PR: pull_request runs on its branch while it was open, plus merge-group runs for it."""
        heads = defaultdict(list)
        for n, item in self.items.items():
            if item["pr"] and item.get("head"):
                heads[item["head"]].append(n)
        out = defaultdict(list)
        for run in self.runs.values():
            if run["path"] != CI:
                continue
            if run["event"] == "merge_group":
                match = QUEUE_BRANCH.match(run["branch"] or "")
                if match and int(match[1]) in self.items:
                    out[int(match[1])].append(run)
            elif run["event"] == "pull_request":
                for n in heads.get(run["branch"], []):
                    item = self.items[n]
                    if item["created"] <= run["created"] <= (item.get("merged") or item["closed"] or "9999"):
                        out[n].append(run)
        return out

    def rounds(self, n):
        """[(start, end, 'green'|'red')] per concluded PR CI attempt, oldest first. Cancelled attempts don't count."""
        out = []
        for run in self.ci_runs[n]:
            if run["event"] != "pull_request":
                continue
            rows = self.jobs.get(run["id"])
            if rows is None:
                if run["conclusion"] in ("success", "failure"):
                    out.append((ts(run["created"]), ts(run["updated"]), "green" if run["conclusion"] == "success" else "red"))
                continue
            by = defaultdict(list)
            for job in rows:
                by[job["attempt"]].append(job)
            for group in by.values():
                ran = [j for j in group if j["conclusion"] not in ("skipped", None)]
                verdict = ("red" if any(j["conclusion"] == "failure" for j in ran) else
                           "green" if ran and all(j["conclusion"] == "success" for j in ran) else None)
                if verdict:
                    out.append((min(ts(j["created"]) for j in group), max(ts(j["completed"]) for j in ran), verdict))
        return sorted(out)

    def mac_minutes(self, n):
        return round(sum(job_minutes(j) for run in self.ci_runs[n] for j in self.jobs.get(run["id"], []) if is_mac(j)))

    def pushes(self):
        if not hasattr(self, "_pushes"):
            self._pushes = sorted((r for r in self.runs.values() if r["path"] == CI and r["event"] == "push"
                                   and r["branch"] == "main"), key=lambda r: r["created"])
        return self._pushes

    def own_push(self, n):
        """Index in pushes() of the main push run that carries the PR's merge: same SHA, else (a queue group merged
        several PRs in one push) the first push within PUSH_LAG of the merge."""
        item, pushes = self.items[n], self.pushes()
        if not item.get("merged"):
            return None
        same = next((i for i, r in enumerate(pushes) if r["sha"] == item.get("merge_sha")), None)
        if same is not None:
            return same
        merged = ts(item["merged"])
        return next((i for i, r in enumerate(pushes) if merged <= ts(r["created"]) <= merged + PUSH_LAG), None)

    def testflight(self, n):
        """(uploaded at, build number) for the PR's merge: its own main push run, else the next upload after it
        (newest pending wins). None when that push's TestFlight skipped (no app change) or no upload yet."""
        own = self.own_push(n)
        if own is None:
            return None
        for i, run in enumerate(self.pushes()[own:]):
            job = next((j for j in self.jobs.get(run["id"], []) if j["name"] == "testflight"), None)
            if job is None:
                return None
            if i == 0 and job["conclusion"] == "skipped":
                return None
            if job["conclusion"] == "success":
                return ts(job["completed"]), run["number"]
        return None

    def pr_stage(self, n):
        item, events = self.items[n], self.events.get(n, [])
        if item.get("merged"):
            return "Shipped"
        if item["state"] == "closed":
            return "Shelved"
        queue = spans(events, "added_to_merge_queue", {"removed_from_merge_queue", "merged"}, self.now)
        if queue and queue[-1][1] == self.now:
            return "Merge queue"
        rounds = self.rounds(n)
        work = [e for e in events if e["e"].startswith("copilot_work_")]
        working = bool(work) and max(work, key=lambda e: e["t"])["e"] == "copilot_work_started"
        if rounds and rounds[-1][2] == "red" or "factory:stalled" in item["labels"] or working and any(
                r[2] == "red" for r in rounds):
            return "Fixing"
        return "Building" if working or (item.get("draft") and not rounds) else "In CI"

    def stage(self, n):
        item = self.items[n]
        if item["pr"]:
            return self.pr_stage(n)
        if item["state"] == "closed":
            return "Shelved" if item["reason"] == "not_planned" else "Shipped"
        if any(self.items[p].get("merged") for p in self.prs_of[n]):
            return "Shipped"
        open_prs = sorted(p for p in self.prs_of[n] if self.items[p]["state"] == "open")
        if open_prs:
            return self.pr_stage(open_prs[-1])
        if DESIGNING & set(item["labels"]):
            return "Design"
        if COPILOT in item["assignees"]:
            return "Building"
        return "Planned" if "plan:posted" in item["labels"] else "Idea"

    def record(self, n):
        """Project fields and dashboard facts for one item."""
        item, events = self.items[n], self.events.get(n, [])
        prs = sorted(self.prs_of[n]) if not item["pr"] else [n]
        pr_events = [e for p in prs for e in self.events.get(p, [])]
        merged = [ts(self.items[p]["merged"]) for p in prs if self.items[p].get("merged")]
        merged_at = max(merged, default=None)
        if not item["pr"] and merged_at is None and item["state"] == "closed" and item["reason"] != "not_planned":
            merged_at = ts(item["closed"])
        started = [t for t in (first(events, "assigned", to=COPILOT), first(pr_events, "copilot_work_started")) if t]
        upload = max((u for u in (self.testflight(p) for p in prs) if u), default=None)
        rounds = [r for p in prs for r in self.rounds(p)]
        filed = ts(item["created"])
        return {
            "n": n, "title": item["title"], "url": item["url"], "kind": self.kind(n), "stage": self.stage(n),
            "open": item["state"] == "open", "ask": ASK in item["labels"] or any(ASK in self.items[p]["labels"] for p in prs
                                                                              if self.items[p]["state"] == "open"),
            "filed": filed, "design_approved": first(events, "labeled", label="design:approved"),
            "planned": first(events, "labeled", label="plan:posted"), "build_started": min(started, default=None),
            "pr_opened": min((ts(self.items[p]["created"]) for p in prs), default=None), "merged": merged_at,
            "testflight": upload[0] if upload else None, "build": upload[1] if upload else None,
            "rounds": len(rounds), "red": sum(r[2] == "red" for r in rounds),
            "mac": sum(self.mac_minutes(p) for p in prs), "lead_h": hours(filed, merged_at), "prs": prs,
            "closed": ts(item["closed"]),
        }

    def segments(self, n):
        """[(start, end, segment)] for an idea from filing to TestFlight (or now), merged where adjacent."""
        rec = self.record(n)
        events = self.events.get(n, [])
        prs = rec["prs"]
        end = rec["testflight"] or rec["merged"] or self.now
        if rec["stage"] == "Shelved":
            end = ts(self.items[n]["closed"])
        windows = defaultdict(list)
        for p in [n] + prs:
            windows["Owner wait"] += spans(self.events.get(p, []), "labeled", {"unlabeled"}, self.now, label=ASK)
        designing = [ts(e["t"]) for e in events if e["e"] == "labeled" and e["label"] in DESIGNING]
        if designing:
            windows["Design"].append((min(designing), rec["design_approved"] or rec["planned"] or self.now))
        build = rec["build_started"] or rec["pr_opened"]
        if rec["planned"]:
            windows["Seat wait"].append((rec["planned"], build or self.now))
        windows["Planning"].append((rec["filed"], rec["planned"] or build or self.now))
        if rec["merged"]:
            windows["TestFlight"].append((rec["merged"], rec["testflight"] or self.now))
        for p in prs:
            pe = self.events.get(p, [])
            windows["Merge queue"] += spans(pe, "added_to_merge_queue", {"removed_from_merge_queue", "merged"}, self.now)
            windows["Copilot coding"] += spans(pe, "copilot_work_started",
                                               {"copilot_work_finished", "copilot_work_finished_failure"}, self.now)
            rounds = self.rounds(p)
            red = [r for r in rounds if r[2] == "red"]
            if red:
                last_green = max((r[0] for r in rounds if r[2] == "green" and r[0] > red[0][1]), default=None)
                done = ts(self.items[p].get("merged") or self.items[p]["closed"])
                windows["Fix rounds"].append((red[0][1], last_green or done or self.now))
            for run in self.ci_runs[p]:
                for job in self.jobs.get(run["id"], []):
                    if job["conclusion"] == "skipped" or not job["started"]:
                        continue
                    a, b = ts(job["started"]), ts(job["completed"]) or self.now
                    windows["Gate wait" if job["name"] == "paths" else "CI running"].append((a, b))
                    if is_mac(job) and job["created"]:
                        windows["Mac wait"].append((ts(job["created"]), a))
        if build:
            windows["Other"].append((build, rec["merged"] or self.now))
        return sweep(windows, rec["filed"], end)


def merged_spans(spans_):
    out = []
    for a, b in sorted(s for s in spans_ if s[0] and s[1] and s[0] < s[1]):
        if out and a <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out


def sweep(windows, start, end):
    """Label each moment in [start, end) with the first active segment in SEGMENTS order."""
    merged = {name: merged_spans(windows.get(name, [])) for name in SEGMENTS}
    starts = {name: [a for a, _ in spans_] for name, spans_ in merged.items()}
    cuts = sorted({start, end} | {t for spans_ in merged.values() for s in spans_ for t in s if start < t < end})
    out = []
    for a, b in zip(cuts, cuts[1:]):
        mid = a + (b - a) / 2
        name = "Other"
        for seg in SEGMENTS:
            i = bisect_right(starts[seg], mid) - 1
            if i >= 0 and mid < merged[seg][i][1]:
                name = seg
                break
        if out and out[-1][2] == name and out[-1][1] == a:
            out[-1] = (out[-1][0], b, name)
        else:
            out.append((a, b, name))
    return out


def is_mac(job):
    return any(MAC.match(label) for label in job["labels"])


def job_minutes(job):
    if job["conclusion"] == "skipped" or not job["started"] or not job["completed"]:
        return 0
    return max(0.0, (ts(job["completed"]) - ts(job["started"])).total_seconds() / 60)


def mac_category(run, job):
    if run["path"] == AGENT_QA:
        return "Agent QA"
    if run["event"] == "pull_request":
        return "PR shards"
    if run["event"] == "merge_group":
        return "Merge queue"
    if job["name"] == "testflight":
        return "TestFlight"
    if job["name"] == "build":
        return "CodeQL build"
    if job["name"].startswith("qa-tour"):
        return "QA tour"
    if job["name"].startswith("ci-ios"):
        return "Full suite"
    return "Other"


def mac_jobs(snap):
    """One row per Mac job that ran or was meant to: day, category, minutes, queue wait, never got a runner."""
    out = []
    for run_id, rows in snap["jobs"].items():
        run = snap["runs"].get(run_id)
        if not run:
            continue
        for job in rows:
            if not is_mac(job) or job["conclusion"] == "skipped":
                continue
            waited = (ts(job["started"]) - ts(job["created"])).total_seconds() / 60 if job["runner"] and job["started"] \
                and job["created"] else None
            out.append({"at": ts(job["started"] or job["created"]), "category": mac_category(run, job),
                        "minutes": job_minutes(job) if job["runner"] else 0, "wait": waited,
                        # Not acquired (guardrail_report.unacquired): cancelled with no runner in a red or re-run
                        # attempt. A newer push cancels the whole run instead.
                        "starved": not job["runner"] and job["conclusion"] == "cancelled" and (
                            run["conclusion"] == "failure" or job["attempt"] < run["attempt"])})
    return out


# First match wins. A shard stopped by its sibling says "Fast fail: ci-ios-… failed first"; the sibling's own
# annotation names the cause. The ci-ios gate names each shard's result ("cancelled", older runs "abandoned").
CAUSES = (("Test failed", re.compile(r"Fast fail: (?!ci-ios-(?:test|screens) failed first)")),
          ("Build or test failed", re.compile(r"exit code 65")),
          ("ci-core", re.compile(r"ci-core failed on this head")),
          ("Timed out", re.compile(r"maximum execution time|timed out", re.I)),
          ("No runner or shard cancelled", re.compile(
              r"not acquired|lost communication|shutdown signal|capacity constraints|ci-ios-\w+ (?:abandoned|cancelled)",
              re.I)),
          ("Other shard failed", re.compile(r"failed first")),
          ("Shard failed, no detail", re.compile(r"Process completed with exit code")))


def red_causes(snap):
    """(when, cause) per red PR CI attempt: ci-core first, then the first matching Mac-job annotation."""
    out = []
    for run_id, rows in snap["jobs"].items():
        run = snap["runs"].get(run_id)
        if not run or run["path"] != CI or run["event"] != "pull_request":
            continue
        by = defaultdict(list)
        for job in rows:
            by[job["attempt"]].append(job)
        for group in by.values():
            failed = [j for j in group if j["conclusion"] == "failure"]
            if not failed:
                continue
            names = {j["name"] for j in failed}
            when = max(ts(j["completed"]) for j in failed if j["completed"])
            if names & {"ci-core", "paths"}:
                out.append((when, "ci-core"))
                continue
            text = " | ".join(m for j in failed for m in snap["annotations"].get(j["id"], []))
            out.append((when, next((c for c, rx in CAUSES if rx.search(text)), "Other")))
    return out


def controller_busy(snap):
    spans_ = sorted((ts(r["created"]), ts(r["updated"]) + timedelta(seconds=60)) for r in snap["runs"].values()
                    if r["path"] == CONTROLLER and r["branch"] == "main")
    def busy(when):
        return any(a <= when <= b for a, b in spans_ if a <= when)
    return busy


def interventions(snap):
    """Human-identity actions on the factory, by kind (everyone acts as one login). See INTERVENTIONS."""
    busy = controller_busy(snap)
    out = []
    def add(code, when, n, what, url):
        out.append({"at": ts(when) if isinstance(when, str) else when, "code": code, "n": n, "what": what, "url": url})
    for n, item in snap["items"].items():
        made = ts(item["created"])
        copilot_branch = item["pr"] and item.get("head", "").startswith("copilot/")
        for e in snap["events"].get(n, []):
            event = e["e"]
            if event == "committed":
                if copilot_branch and not e.get("web"):
                    add("f", e["t"], n, "Push to a Copilot branch", e.get("url") or item["url"])
                continue
            if not e["human"] or e["app"] or not e["t"]:
                continue
            when = ts(e["t"])
            if event == "commented" and not e["marker"]:
                add("b" if e["copilot"] else "a", when, n, "@copilot comment" if e["copilot"] else "Comment",
                    e.get("url") or item["url"])
            elif event == "reviewed":
                add("b", when, n, "PR review", e.get("url") or item["url"])
            elif event in ("assigned", "unassigned"):
                # Assigning Copilot also assigns the requester: one act, judged by the Copilot assignment.
                if abs(when - made) <= CREATION or e.get("to") == COPILOT and busy(when) or e.get("to") != COPILOT and any(
                        c["e"] == "assigned" and c.get("to") == COPILOT and abs(ts(c["t"]) - when) <= CREATION
                        for c in snap["events"][n]):
                    continue
                add("d", when, n, f"{event.capitalize()} {e.get('to') or ''}".strip(), item["url"])
            elif event in OPS:
                what = event.replace("_", " ").capitalize() + (f" {e['label']}" if e.get("label") else "")
                add("d", when, n, what, item["url"])
        if item["pr"] and item["human"] and not item.get("head", "").startswith(("copilot/", "dependabot/")):
            add("e", item["created"], n, "PR built off-factory", item["url"])
    for run in snap["runs"].values():
        if run["event"] == "workflow_dispatch" and run["human"] and run["attempt"] == 1:
            add("c", run["created"], None, "Dispatched " + run["path"].rsplit("/", 1)[-1], run["url"])
        earlier = snap["attempts"].get(run["id"], [])
        triggers = [(a, login, is_human, when) for a, login, is_human, when in earlier] + (
            [(run["attempt"], run["trigger"], run["human"], run["updated"])] if run["attempt"] > 1 else [])
        for attempt, _, is_human, when in triggers:
            if attempt > 1 and is_human:
                add("c", when, None, f"Re-ran {run['path'].rsplit('/', 1)[-1]} (attempt {attempt})", run["url"])
            elif attempt == 1 and is_human and run["event"] == "workflow_dispatch" and run["attempt"] > 1:
                add("c", when, None, "Dispatched " + run["path"].rsplit("/", 1)[-1], run["url"])
    return sorted(out, key=lambda r: r["at"])
