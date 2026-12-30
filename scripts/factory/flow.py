"""Factory flow facts from a `flow_fetch` snapshot: kind, stage, dates, CI rounds, where time goes, CI health and
interventions. Pure, no I/O. The Project sync and the local dashboard share it, so both use the same definitions."""

from bisect import bisect_right
from collections import defaultdict
from datetime import datetime, timedelta, timezone
import re
import textwrap

COPILOT = "Copilot"
STAGES = ("Idea", "Design", "Planned", "Building", "Built, waiting", "In CI", "Fixing", "Merge queue", "Shipped", "Done, no PR",
          "Shelved")
KINDS = ("Idea", "App PR", "Design PR", "Off-factory PR", "Dependabot", "Ask")
# Pull requests with a card and a line of their own; an idea stands for the others. The factory starts no fix round for them.
OWN = ("Off-factory PR", "Dependabot")
MAC = re.compile(r"\A(?:xcode|macos)", re.I)
# Title of a PR that changes the factory or CI: its merge marks the charts.
FACTORY_PR = re.compile(r"(?:ci(?:\([^)]*\))?|(?:feat|fix|perf|refactor)\((?:factory|ci)\))!?:\s*")
QUEUE_BRANCH = re.compile(r"\Agh-readonly-queue/main/pr-([1-9]\d*)-")
# Factory canaries (retired 2026-12-23) were test ideas, not app work: left out of every count.
CANARY = re.compile(r"\bcanary\b", re.I)
CI = ".github/workflows/ci.yml"
AGENT_QA = ".github/workflows/agent-qa.yml"
CONTROLLER = ".github/workflows/factory-controller.yml"
# The Mac builder (ADR 0026): run title and pushed branch both name the idea, a closed idea's run is a replay.
BUILDER = ".github/workflows/mac-builder.yml"
BUILDER_RUN = re.compile(r"\bidea #?([1-9]\d*)\b", re.I)
BUILDER_BRANCH = re.compile(r"\Amac-builder/([1-9]\d*)-\d+\Z")
PLANNER, REVIEW = "factory-planner", "factory-review"
DESIGNING = {"design:needed", "design:iterating"}
ASK = "needs:decision"
# Filing to merge, highest priority first: a moment counts once, for the first segment active then. Actual work
# (Copilot, Mac queue, CI) shows before the waits around it; upload to TestFlight is reported apart.
SEGMENTS = ("Merge queue", "Owner wait", "Design", "Copilot coding", "Mac wait", "CI running", "Review", "Gate wait",
            "Fix rounds", "Blocked", "On hold", "Seat wait", "Planning", "Other")
# Finer names for one idea's own view, same order: parts of a segment add up to it.
PARTS = {"Copilot coding": ("Mac build", "Copilot coding"), "CI running": ("iPhone tests", "Quick checks"),
         "Planning": ("Planning", "Plan wait")}
SEGMENT_OF = {part: seg for seg in SEGMENTS for part in PARTS.get(seg, (seg,))}
# Code: (label, group). Recovery = hands on the machine; decisions = answers to factory asks; other = not proof of
# a manual fix (comments, unclear assignments, factory work built off-factory).
INTERVENTIONS = {"c": ("Reruns and dispatches", "recovery"), "b": ("Steering Copilot", "recovery"),
                 "f": ("Commits on Copilot branches", "recovery"), "d": ("Queue and label ops", "recovery"),
                 "g": ("Decisions", "decision"), "a": ("Other comments", "other"),
                 "u": ("Assignments, unclear", "other"), "e": ("Off-factory PRs", "other"),
                 "x": ("Automation side effects", "automation")}
# Incident classes, in reading order. Only `recovery` makes an incident; the rest stay visible underneath.
CLASSES = {"recovery": "Confirmed recovery", "unknown": "Unknown", "owner": "Owner input", "relay": "Relays",
           "delivery": "Off-factory delivery", "automation": "Automation side effects"}
# Holds the factory sets; a person removing one is a manual unstick. Holds a person sets are owner input.
BOT_HOLDS = {"factory:stalled", "factory:parked", "factory:blocked", "factory:plan-failed", "factory:unblocker"}
# The factory starts and builds nothing under these (`assignment.STOP`; a shelved idea is closed).
IDEA_HOLDS = ("factory:halt", "factory:parked", "factory:rejected", "factory:blocked", "blocked")
# The factory gave up on its own.
STUCK = ("factory:stalled", "factory:plan-failed")
NO_MAC = "Got no Mac, needs a restart by hand"
OWNER_LABELS = {"factory:halt", "factory:blocked", "shelved", "design:approved", "decision:made"}
# Starting a deploy, a Mac build or the feed timer by hand is planned work, unless the one before it failed. With each job's time limit.
BY_HAND = {"supabase-deploy.yml": timedelta(minutes=15), "mac-builder.yml": timedelta(minutes=180),
           "feed-timer.yml": timedelta(minutes=40)}
RECOVERED = {"failure", "cancelled", "timed_out", "startup_failure"}
OPS = {"labeled", "unlabeled", "closed", "reopened", "added_to_merge_queue", "removed_from_merge_queue", "merged",
       "ready_for_review", "convert_to_draft", "head_ref_force_pushed"}
# Copilot assigns itself and the owner as the owner when it opens its PR; the controller assigns as the owner too.
CREATION = timedelta(seconds=60)
PUSH_LAG = timedelta(minutes=10)
# A merge closes its PR and the issues it links in the same second or so; those closures are the merge, not new acts.
AUTO_CLOSE = timedelta(seconds=120)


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


def refs(numbers):
    """#1, #2 and #3"""
    *rest, last = (f"#{n}" for n in sorted(numbers))
    return f"{', '.join(rest)} and {last}" if rest else last


def without(a, b, cuts):
    """The parts of [a, b) outside every span in `cuts`."""
    out = []
    for c, d in merged_spans(cuts):
        if c >= b:
            break
        if c > a:
            out.append((a, c))
        a = max(a, d)
    return out + ([(a, b)] if a < b else [])


def canary(item):
    return bool(item.get("idea")) and bool(CANARY.search(item["title"]))


def markers(items, listed, since):
    """Chart markers, oldest first: `listed` (`.github/factory/changes.json`) plus every factory or CI PR merged from
    `since` on. A PR in the list keeps its own label."""
    known, out = {mk.get("pr") for mk in listed}, list(listed)
    for n, item in items.items():
        title = FACTORY_PR.match(item["title"]) if item["pr"] and item.get("merged") and n not in known else None
        if title and ts(item["merged"]) >= since:
            out.append({"at": item["merged"], "pr": n,
                        "label": textwrap.shorten(item["title"][title.end():], 60, placeholder="…")})
    return sorted(out, key=lambda mk: ts(mk["at"]))


def built_idea(head):
    """The idea a Mac builder branch names, whatever its PR says."""
    match = BUILDER_BRANCH.match(head or "")
    return int(match[1]) if match else None


def build_for(run):
    """The idea a Mac builder run names in its title."""
    match = BUILDER_RUN.search(run["title"] or "") if run["path"] == BUILDER else None
    return int(match[1]) if match else None


def attempts_of(snap, run):
    """[(attempt, started, conclusion)] for every attempt of a run; earlier ones from the attempts read."""
    out = [(row[0], ts(row[3]), row[4] if len(row) > 4 else None) for row in snap.get("attempts", {}).get(run["id"], [])]
    latest = run["conclusion"] if run["status"] == "completed" else None
    return out + [(run["attempt"], ts(run.get("started") or run["created"]), latest)]


def kind(item):
    if not item["pr"]:
        return "Idea" if item["idea"] else "Ask"
    if item["head"].startswith("dependabot/"):
        return "Dependabot"
    built = item["head"].startswith("copilot/") or built_idea(item["head"]) and not item.get("fork")
    return "App PR" if built else "Off-factory PR"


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
            # A PR that delivers an idea in parts says `Part of #N`; the idea closes later, after a check.
            for target in dict.fromkeys(self._targets(item)):
                if target in tasks:
                    self.design_prs[tasks[target]].add(n)
                elif self.items.get(target, {}).get("idea"):
                    self.ideas_of[n].add(target)
                    self.prs_of[target].add(n)
        self.ci_runs, self.builds = self._ci_runs(), self._builds()

    def _targets(self, item):
        """Issues a PR closes, says `Part of` or was built for on a Mac. A replay's own idea stays out, whatever the text
        says: it was closed before. Anyone can name a fork's branch."""
        named = item.get("fixes", []) + item.get("part", [])
        idea = None if item.get("fork") else self.items.get(built_idea(item.get("head")))
        if not idea:
            return named
        replay = item["created"] > (idea["closed"] or "9999")
        return [n for n in named if n != idea["n"]] + ([] if replay else [idea["n"]])

    def _builds(self):
        """Mac builder runs per idea, oldest first, without replays."""
        out = defaultdict(list)
        for run in sorted(self.runs.values(), key=lambda r: r["created"]):
            idea = self.items.get(build_for(run))
            if idea and run["created"] <= (idea["closed"] or "9999"):
                out[idea["n"]].append(run)
        return out

    def holds(self, n, pr):
        """{item: its labels that stop the factory}, of an idea and its open pull request, if any. Until 2026-12-28 the builder's ideas
        carried `factory:parked` only so that nothing else started them; since then it stops the first start there, not a build or its
        pull request (ADR 0026). On the pull request itself it does (`mac_builder.held`)."""
        begun = {"factory:parked"} if pr and self.builds.get(n) else set()
        found = {m: set(IDEA_HOLDS) & set(self.items[m]["labels"]) - (begun if m == n else set()) for m in {n, pr or n}}
        return {m: names for m, names in found.items() if names}

    def in_hand(self, n):
        """A Mac build of this idea runs or its PR is open: `factory:parked` is no stall then."""
        return bool(self.builds.get(n)) and (any(r["status"] != "completed" for r in self.builds[n])
                                             or any(self.items[p]["state"] == "open" for p in self.prs_of[n]))

    def waits(self, n):
        """The branch of a Mac build that has no pull request yet: it opens once the one the build stands on has merged (ADR 0026)."""
        gone = {f"mac-builder/{n}-{e['dropped']}" for e in self.events.get(n, []) if e.get("dropped")}
        gone |= {self.items[p].get("head") for p in self.prs_of[n]}
        return next((branch for branch in self.snap.get("pushed", {}) if built_idea(branch) == n and branch not in gone), None)

    def agent(self, n, name):
        """[(start, end)] of the factory's own agent runs that ended in a comment here, by workflow (`event_facts`)."""
        return [(ts(self.runs[e["agent"][1]]["created"]), ts(e["t"])) for e in self.events.get(n, [])
                if e.get("agent") and e["agent"][0] == name and e["agent"][1] in self.runs]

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
        """[(start, end, 'green'|'red')] per PR CI attempt that concluded success or failure, from the run's own
        conclusion per attempt (cancelled and superseded attempts don't count). End = next attempt's start. A run that
        never got a job is no round (`guardrail_report.jobless`)."""
        out = []
        for run in self.ci_runs[n]:
            if run["event"] != "pull_request" or self.jobs.get(run["id"]) == []:
                continue
            tries = attempts_of(self.snap, run)
            for i, (_, start, conclusion) in enumerate(tries):
                end = tries[i + 1][1] if i + 1 < len(tries) else ts(run["updated"])
                if conclusion in ("success", "failure"):
                    out.append((start, max(start, end), "green" if conclusion == "success" else "red"))
        return sorted(out)

    def ci_running(self, n):
        return any(r["event"] == "pull_request" and r["status"] != "completed" for r in self.ci_runs[n])

    def mac_minutes(self, n):
        """Occupied Mac minutes (a runner was assigned) on the PR's own and merge-group runs, or an idea's builds."""
        runs = self.ci_runs.get(n, []) + self.builds.get(n, [])
        return round(sum(job_minutes(j) for run in runs for j in physical(self.jobs.get(run["id"], [])) if is_mac(j)))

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
        if self.ci_running(n):
            return "In CI"
        rounds = self.rounds(n)
        work = [e for e in events if e["e"].startswith("copilot_work_")]
        working = bool(work) and max(work, key=lambda e: e["t"])["e"] == "copilot_work_started"
        if rounds and rounds[-1][2] == "red" or "factory:stalled" in item["labels"] or working and any(
                r[2] == "red" for r in rounds):
            return "Fixing"
        return "Building" if working or (item.get("draft") and not rounds) else "In CI"

    def stage(self, n):
        """Open ideas are never Shipped (a reopen overrides an earlier merge). A completed idea is Shipped only with a
        merged linked PR; otherwise "Done, no PR"."""
        item = self.items[n]
        if item["pr"]:
            return self.pr_stage(n)
        if item["state"] == "closed":
            if item["reason"] == "not_planned":
                return "Shelved"
            return "Shipped" if any(self.items[p].get("merged") for p in self.prs_of[n]) else "Done, no PR"
        open_prs = sorted(p for p in self.prs_of[n] if self.items[p]["state"] == "open")
        if open_prs:
            return self.pr_stage(open_prs[-1])
        if DESIGNING & set(item["labels"]):
            return "Design"
        if COPILOT in item["assignees"] or any(r["status"] != "completed" for r in self.builds.get(n, [])):
            return "Building"
        if self.waits(n):
            return "Built, waiting"
        return "Planned" if "plan:posted" in item["labels"] else "Idea"

    def record(self, n):
        """Project fields and dashboard facts for one item. Merged and lead time only with a merged linked PR."""
        item, events = self.items[n], self.events.get(n, [])
        prs = sorted(self.prs_of[n]) if not item["pr"] else [n]
        pr_events = [e for p in prs for e in self.events.get(p, [])]
        stage = self.stage(n)
        merged_at = max((ts(self.items[p]["merged"]) for p in prs if self.items[p].get("merged")), default=None) \
            if stage == "Shipped" else None
        builds = self.builds.get(n, [])
        started = [t for t in (first(events, "assigned", to=COPILOT), first(pr_events, "copilot_work_started"),
                               ts(builds[0]["created"]) if builds else None) if t]
        upload = max((u for u in (self.testflight(p) for p in prs) if u), default=None) if merged_at else None
        rounds = [r for p in prs for r in self.rounds(p)]
        filed = ts(item["created"])
        return {
            "n": n, "title": item["title"], "url": item["url"], "kind": self.kind(n), "stage": stage,
            "open": item["state"] == "open", "ask": ASK in item["labels"] or any(ASK in self.items[p]["labels"] for p in prs
                                                                              if self.items[p]["state"] == "open"),
            "filed": filed, "design_approved": first(events, "labeled", label="design:approved"),
            "planned": first(events, "labeled", label="plan:posted"), "build_started": min(started, default=None),
            "pr_opened": min((ts(self.items[p]["created"]) for p in prs), default=None), "merged": merged_at,
            "testflight": upload[0] if upload else None, "build": upload[1] if upload else None,
            "rounds": len(rounds), "red": sum(r[2] == "red" for r in rounds),
            "mac": sum(self.mac_minutes(p) for p in {n, *prs}), "lead_h": hours(filed, merged_at), "prs": prs,
            "closed": ts(item["closed"]),
            "now": self.step(n) if item["state"] == "open" and (item["idea"] or self.kind(n) in OWN) else None,
        }

    def blocked(self, n):
        """[(start, end)] the idea had a `blocked by` link to an open issue. A reopened blocker blocks again."""
        events, out = self.events.get(n, []), []
        for other in {e["blocker"] for e in events if e["e"] == "blocked_by_added"} - {None}:
            closed = spans(self.events.get(other, []), "closed", {"reopened"}, self.now)
            if self.items.get(other, {}).get("closed"):
                closed.append((ts(self.items[other]["closed"]), self.now))
            for a, b in spans(events, "blocked_by_added", {"blocked_by_removed"}, self.now, blocker=other):
                out += without(a, b, closed)
        return out

    def blockers(self, n):
        """What an open idea waits for before it starts: open `blocked by` issues and its own open design task. None = an issue
        in another repository, whose state can't be seen here."""
        on = {}
        for e in sorted(self.events.get(n, []), key=lambda e: e["t"] or ""):
            if e["e"] in ("blocked_by_added", "blocked_by_removed"):
                on[e["blocker"]] = e["e"] == "blocked_by_added"
        opened = lambda m: self.items.get(m, {}).get("state") == "open"
        return ({m for m, still in on.items() if still and (m is None or opened(m))}
                | {m for m, i in self.items.items() if i.get("design_for") == n and opened(m)})

    def on_mac(self, n, pr, run):
        """`step` while a Mac build isn't over. A run counts as `in_progress` during its Linux jobs too: only the Mac's own job says
        that there is one."""
        jobs, begun = self.jobs.get(run["id"]), ts(run["started"])
        if jobs is None:
            return "Mac build started, being checked", begun
        fixes = sorted((ts(e["t"]), e["fix"]) for e in self.events.get(pr, []) if e.get("fix"))
        # Started again without a Mac it is still that round. After a build that ended well it is one started by hand.
        asked = fixes and fixes[-1][0] - CREATION
        ours = fixes and asked <= ts(run["created"]) and not any(
            r["conclusion"] == "success" and asked <= ts(r["created"]) < ts(run["created"]) for r in self.builds[n])
        fix = f"Fix round {fixes[-1][1]} of 2, " if ours else "Fix started by hand, " if pr else ""
        mac = next((j for j in jobs if is_mac(j) and j["attempt"] == run["attempt"]), None)
        if mac and mac["conclusion"]:
            # Only `push` says that there is a change: a refused, stuck or lost build ends here too, and one that was ready needs no Mac.
            sent = any(j["name"] == "push" and j["attempt"] == run["attempt"] and j["conclusion"] in (None, "success") for j in jobs)
            return "Built, on its way to review" if sent else "Mac build ended, being checked", ts(mac["completed"])
        if mac and mac["runner"]:
            return fix + "on a Mac now" if fix else "Being built on a Mac", ts(mac["started"])
        return fix + "waits for a free Mac" if fix else "Waits for a free Mac", begun

    def turn(self, n):
        """Who gets the next Mac before this idea's build may ask for one (`assignment.finishing`), else None."""
        first, free = self.snap.get("first") or ("", ())
        return f"Waits: the next Mac goes to {first}" if first and n not in free else None

    def same_files(self, n):
        """Current work this planned idea waits for because of its app files (`assignment.start_on`), else None."""
        others, sure = self.snap.get("same", {}).get(n, ((), True))
        if not others:
            return None
        who, does = ("it", "changes") if len(others) == 1 else ("they", "change")
        return f"Waits for {refs(others)}, {who} {does if sure else 'may change'} the same files"

    def after_build(self, n, since=None):
        """`step` once every Mac build, started after `since`, is over and none left a pull request; None if there is none or the next
        one may still start by itself (`assignment.had_build`, controller job `builder-restart`)."""
        refused = ""
        for run in reversed([r for r in self.builds.get(n, []) if not since or ts(r["created"]) > since]):
            when, own = ts(run["updated"]), self.events.get(n, [])
            if any(e.get("dropped") == run["id"] for e in own):
                return None
            if run["conclusion"] == "failure" and run["attempt"] == 1:
                if run["id"] not in self.jobs:
                    return "Mac build failed, being checked", when
                macs = [j for j in self.jobs[run["id"]] if is_mac(j) and j["conclusion"] != "skipped"]
                if not macs:
                    refused = refused or run["created"]
                    continue  # Refused on Linux: it built nothing.
                if not any(j["runner"] for j in macs):
                    if any(e.get("no_mac") == run["id"] for e in own):
                        return NO_MAC, when
                    # As `builder-restart`: it doesn't look past a start refused since. One refused while this one still waited says nothing.
                    if "newest version" in run["title"] and refused < run["updated"]:
                        return self.turn(n) or "Waits for a free Mac", when
                    continue  # It built nothing either.
                if not any(name.startswith("Agent") for j in macs for name, *_ in j.get("steps", [])):
                    return "Mac build failed early, being checked", when
            return "Stopped, needs a restart by hand", when
        return None

    def step(self, n):
        """(what an open idea, or a pull request without one, waits for and who moves it on, since when): the one line the Project
        and the dashboard show. Never a guess: facts that don't settle it read "being checked" or "the factory checks". Display
        only, nothing may start or stop on it. `since` is None when no event says when. The newest open PR stands for the idea,
        as in `stage`."""
        item, stage = self.items[n], self.stage(n)
        pr = n if item["pr"] else max((p for p in self.prs_of[n] if self.items[p]["state"] == "open"), default=None)
        rows = [n] if pr in (None, n) else [n, pr]
        labels = {label for m in rows for label in self.items[m]["labels"]}
        live = [r for r in self.builds.get(n, []) if r["status"] != "completed"]

        def latest(kind, where=rows, **match):
            return max((ts(e["t"]) for m in where for e in self.events.get(m, []) if e["e"] == kind and all(
                e.get(k) == v for k, v in match.items())), default=None)

        def labeled(names, where=rows):
            """Start of the oldest of these labels still on: a label taken off again says nothing about now."""
            return min((a for m in where for a, b, _ in label_spans(self.events.get(m, []), names, self.now) if b == self.now),
                       default=None)

        def said(fact, where=rows):
            """(when, value) of the factory's newest comment with this fact (`flow_fetch.FACTS`)."""
            return max(((ts(e["t"]), e[fact]) for m in where for e in self.events.get(m, []) if e.get(fact)),
                       key=lambda row: row[0], default=(None, None))
        if ASK in item["labels"] or ASK in labels and not live:
            return "Waits for your answer", labeled([ASK])
        if live:
            return self.on_mac(n, pr, live[-1])
        if on := self.holds(n, pr):
            held, (told, needs) = set().union(*on.values()), said("parked", on)
            since = min((when for m in on if (when := labeled(on[m], [m]))), default=None)
            if "factory:halt" in held:
                return "Stopped until you lift it", since
            if held == {"factory:parked"} and not said("final")[0]:
                if told and since and told >= since:
                    return (f"On hold until #{needs} is done" if needs != "answer" else "Waits for your answer"), since
                newest = max((e for m in on for e in self.events.get(m, []) if e["e"] == "labeled" and e["label"] in held),
                             key=lambda e: e["t"], default={"human": False})
                return "On hold until someone lifts it" if newest["human"] else "On hold, being checked", since
            return f"Stopped, needs a {'look' if pr == n else 'restart'} by hand", since
        if labels & set(STUCK):
            return ("Stopped, needs a fix by hand" if pr else "Stopped, needs a restart by hand"), labeled(STUCK)
        if pr:
            return self.in_review(pr, stage, latest, said)
        (part, state), planned = said("part"), latest("labeled", label="plan:posted")
        merged = max((ts(self.items[p]["merged"]) for p in self.prs_of[n] if self.items[p].get("merged") and n not in self.items[p].get("fixes", [])),
                     default=part)
        if stage == "Building":
            # Assigned again after an earlier part: being built. Not since: nobody has said yet who does the rest.
            assigned = latest("assigned", to=COPILOT)
            earlier = [ts(self.items[p]["closed"]) for p in self.prs_of[n]]
            if not earlier or assigned and max(earlier) < assigned:
                return "Being built by Copilot", assigned
        if stage == "Built, waiting":
            under = self.snap["pushed"][self.waits(n)]
            below = [i for i in self.items.values() if i["pr"] and i.get("head") == under and not i.get("fork")]
            says = "opens for review next" if any(i.get("merged") for i in below) else \
                f"waits for #{built_idea(under)} to merge" if any(i["state"] == "open" for i in below) else "being checked"
            return "Built, " + says, ts(self.builds[n][-1]["updated"]) if self.builds.get(n) else None
        if stage == "Design":
            # One label hands over to the other: the design began with the first one, as in `segments`.
            return "Being designed", labeled(DESIGNING) and min(
                ts(e["t"]) for e in self.events[n] if e["e"] == "labeled" and e["label"] in DESIGNING)
        if merged and stage != "Idea" and merged > (planned or ts(item["created"])):  # As `assignment.begun`.
            whole = part and part >= merged and state == "complete"
            return self.after_build(n, merged) or (
                "Merged, close it by hand if nothing is missing" if whole else "A part is missing, needs a start by hand", merged)
        over = self.after_build(n)
        if over and over[0] != NO_MAC:
            return over
        if over:  # A start by hand is refused as well while something is in its way: that comes first, as before a first build.
            planned = over[1]
        told, why = said("repair")
        if told and (under := re.fullmatch(r"under(\d+)_(\w+)", why)):  # `assignment.start_on`: about this version of that pull request.
            below = self.items.get(int(under[1]), {})
            if (below.get("state") == "open" and (below.get("sha") or under[2]).startswith(under[2])
                    and not self.blockers(n) & set(below.get("part", ()))):  # Its merge would leave that blocker open.
                return f"Waits for #{under[1]} to merge, which conflicts with main", told
        elif told and why != "moved" and not self.builds.get(n):  # Moved: the next run of that job settles it.
            return "Stopped, needs a look by hand", told
        waits, begun = self.blockers(n), latest("reopened") or ts(item["created"])
        if stage == "Idea" and not over and not any(self.items.get(m, {}).get("design_for") == n for m in waits):
            return "Being planned", begun
        if None in waits:
            return "Waits for other work, being checked", planned
        if waits:
            drawn = len(waits) == 1 and self.items[min(waits)].get("design_for") == n
            return ("Waits for its design, " if drawn else "Waits for ") + refs(waits), max(
                (t for t in (planned, *(latest("blocked_by_added", blocker=m) for m in waits)) if t), default=None)
        if same := self.same_files(n):
            return same, planned
        return over or (self.turn(n) or "Planned, the factory checks when it can start", planned)

    def in_review(self, pr, stage, latest, said):
        """`step` for an open PR, an idea's or its own, with nothing stopping it."""
        item, rounds, own = self.items[pr], self.rounds(pr), self.kind(pr) in OWN
        opened, mac = ts(item["created"]), built_idea(item.get("head"))
        started = latest("copilot_work_started")
        stopped = max((t for t in (latest("copilot_work_finished"), latest("copilot_work_finished_failure")) if t), default=None)
        (asked, state), (fixed, fix) = said("review"), said("fix")
        read = max((ts(e["t"]) for e in self.events.get(pr, []) if (e.get("agent") or [None])[0] == REVIEW), default=None)
        if stage == "Merge queue":
            return "Being merged", latest("added_to_merge_queue")
        if started and not (stopped and started <= stopped):
            return ("Copilot is working on it" if own else "Copilot is fixing it" if rounds else "Being built by Copilot"), started
        moved = [ts(r["created"]) for r in self.builds.get(mac, [])] + [t for t in (started, latest("committed")) if t]
        if fixed and max(moved, default=opened) < fixed - CREATION:
            return f"Fix round {fix} of 2, being checked", fixed
        live = [r for r in self.ci_runs[pr] if r["event"] == "pull_request" and r["status"] != "completed"]
        # As `on_mac`: the run goes on without a Mac, only its job says that there is one. Before the review, which ends sooner.
        macs = [j for r in live for j in self.jobs.get(r["id"], ()) if is_mac(j) and j["attempt"] == r["attempt"] and not j["conclusion"]]
        if macs:
            on = [ts(j["started"]) for j in macs if j["runner"]]
            return ("Being tested on a Mac", min(on)) if on else ("Tests wait for a free Mac", min(ts(j["created"]) for j in macs))
        if state == "requested" and not (read and read > asked):
            return "In review", asked
        held, _ = said("held")
        stuck = held and held > (latest("committed") or opened)
        if stage == "Fixing":
            red = max((r[1] for r in rounds if r[2] == "red"), default=None)
            return ("Stopped, needs a fix by hand" if mac and fix == 2 or stuck else "Tests failed, needs a look by hand" if own
                    else "Tests failed, the factory checks what's next"), red
        if live:
            return "Being tested", min(ts(r.get("started") or r["created"]) for r in live)
        if own:  # Its author moves it on. A note about an older version says nothing.
            (clashed, at), (judged, verdict) = said("conflict"), said("verdict")
            if item.get("draft"):
                return "Being built", opened
            if clashed and at == item.get("sha"):
                return "Conflicts with main, needs a fix by hand", clashed
            if judged and verdict.startswith(item.get("sha") or "-") and verdict.endswith("must-fix"):
                return "Reviewed, needs a fix by hand", judged
        if stage == "Building":
            return ("Copilot stopped, the factory checks what's next", stopped) if stopped else ("Being built", opened)
        since = max(t for t in (opened, stopped, latest("reopened", [pr]), rounds and rounds[-1][1]) if t)
        if stuck:
            return "Stopped, needs a look by hand", held
        if not rounds:
            return "Waits for its tests to start", since
        return "Tests passed, the factory checks if it can merge", since

    def planning(self, n):
        """[(start, end)] the planner worked on an idea: runs that ended in a plan, and the one that starts with every new
        idea when it asked for a design first (that answer names no run)."""
        filed = ts(self.items[n]["created"])
        asked = min((ts(e["t"]) for e in self.events.get(n, []) if e["e"] == "labeled" and e["label"] == "design:needed"
                     and not e["human"]), default=None)
        opened = any(r["path"].endswith("/" + PLANNER + ".lock.yml") and abs(ts(r["created"]) - filed) <= CREATION
                     and ts(r["updated"]) >= asked for r in self.runs.values()) if asked else False
        return self.agent(n, PLANNER) + ([(filed, asked)] if opened else [])

    def windows(self, n, rec):
        """{part: spans} of everything that went on, overlaps included."""
        events, prs, out = self.events.get(n, []), rec["prs"], defaultdict(list)
        planning, build = self.planning(n), rec["build_started"] or rec["pr_opened"]
        for p in [n] + prs:
            out["Owner wait"] += spans(self.events.get(p, []), "labeled", {"unlabeled"}, self.now, label=ASK)
        # The builder's ideas stayed parked until 2026-12-28: once planned they waited for their turn, not on hold.
        planned = rec["planned"] if self.builds.get(n) else None
        holds = [(a, min(b, planned if planned and name == "factory:parked" else b, build or b))
                 for a, b, name in label_spans(events, IDEA_HOLDS, self.now)]
        blocked = [(a, min(b, build or b)) for a, b in self.blocked(n)]
        out["Blocked"] += blocked
        out["On hold"] += [span for a, b in holds for span in without(a, b, planning)]
        # Nobody draws while the idea is parked, and a design label can come off and on again.
        drawn = rec["design_approved"] or rec["planned"] or self.now
        out["Design"] += [span for a, b, _ in label_spans(events, sorted(DESIGNING), self.now)
                          for span in without(a, min(b, drawn), holds)]
        if rec["planned"]:
            out["Seat wait"].append((rec["planned"], build or self.now))
        asked = (rec["filed"], rec["planned"] or build or self.now)
        out["Plan wait"].append(asked)
        out["Planning"] += [(a, min(b, asked[1])) for a, b in planning]  # Planning again later is no time before the plan.
        if not planning:  # An older plan names no run. After a failed one nobody writes.
            out["Planning"].append((asked[0], min(asked[1], first(events, "labeled", label="factory:plan-failed") or self.now)))
        for run in self.builds.get(n, []):
            for job in physical(self.jobs.get(run["id"], [])):
                self.job_windows(out, job, "Mac build")
        for p in prs:
            pe = self.events.get(p, [])
            out["Merge queue"] += spans(pe, "added_to_merge_queue", {"removed_from_merge_queue", "merged"}, self.now)
            out["Copilot coding"] += spans(pe, "copilot_work_started",
                                           {"copilot_work_finished", "copilot_work_finished_failure"}, self.now)
            out["Review"] += self.agent(p, REVIEW)
            rounds = self.rounds(p)
            for i, (_, red_end, verdict) in enumerate(rounds):
                if verdict == "red":
                    nxt = rounds[i + 1][0] if i + 1 < len(rounds) else ts(self.items[p].get("merged") or
                                                                           self.items[p]["closed"]) or self.now
                    out["Fix rounds"].append((red_end, nxt))
            for run in self.ci_runs[p]:
                for job in self.jobs.get(run["id"], []):
                    self.job_windows(out, job, "Gate wait" if job["name"] == "paths" else
                                     "iPhone tests" if is_mac(job) else "Quick checks")
        if build:
            out["Other"].append((build, rec["merged"] or self.now))
        return out

    def job_windows(self, out, job, part):
        """One job's time at work, and its wait for a Mac: also when none came."""
        if job["conclusion"] == "skipped" or not job["started"]:
            return
        if job["runner"]:
            out[part].append((ts(job["started"]), ts(job["completed"]) or self.now))
        if is_mac(job) and job["created"]:
            out["Mac wait"].append((ts(job["created"]), ts(job["started"] if job["runner"] else job["completed"]) or self.now))

    def segments(self, n, parts=False):
        """[(start, end, segment)] for an idea from filing to merge (or close, or now), merged where adjacent. `parts` keeps
        the finer names (PARTS)."""
        rec = self.record(n)
        end = rec["merged"] or (rec["closed"] if not rec["open"] else None) or self.now
        rows = sweep(self.windows(n, rec), rec["filed"], end)
        return rows if parts else joined((a, b, SEGMENT_OF[part]) for a, b, part in rows)


def merged_spans(spans_):
    out = []
    for a, b in sorted(s for s in spans_ if s[0] and s[1] and s[0] < s[1]):
        if out and a <= out[-1][1]:
            out[-1] = (out[-1][0], max(out[-1][1], b))
        else:
            out.append((a, b))
    return out


def joined(rows):
    """Neighbours of one name as one row."""
    out = []
    for a, b, name in rows:
        if out and out[-1][2] == name and out[-1][1] == a:
            out[-1] = (out[-1][0], b, name)
        else:
            out.append((a, b, name))
    return out


def sweep(windows, start, end, order=tuple(SEGMENT_OF)):
    """Label each moment in [start, end) with the first active name in `order`, else the last one."""
    merged = {name: merged_spans(windows.get(name, [])) for name in order}
    starts = {name: [a for a, _ in spans_] for name, spans_ in merged.items()}
    cuts = sorted({start, end} | {t for spans_ in merged.values() for s in spans_ for t in s if start < t < end})
    out = []
    for a, b in zip(cuts, cuts[1:]):
        mid = a + (b - a) / 2
        name = order[-1]
        for part in order:
            i = bisect_right(starts[part], mid) - 1
            if i >= 0 and mid < merged[part][i][1]:
                name = part
                break
        out.append((a, b, name))
    return joined(out)


def is_mac(job):
    return any(MAC.match(label) for label in job["labels"])


def physical(rows):
    """One run's jobs, oldest attempt first, without the passed jobs a re-run copied (same name, start and end): their
    interval counts once (#580: 298, not 392 min) and a copy's wait read negative (run 51084429014: -95.5 min). Other
    runs' jobs and every attempt that never got a runner stay."""
    seen, out = set(), []
    for job in sorted(rows, key=lambda j: j["attempt"]):
        key = (job["name"], job["started"], job["completed"])
        if not (job["runner"] and all(key) and key in seen):
            seen.add(key)
            out.append(job)
    return out


def job_minutes(job):
    """Occupied minutes: a runner was assigned. Waiting for a runner that never came costs no Mac time."""
    if job["conclusion"] == "skipped" or not job["runner"] or not job["started"] or not job["completed"]:
        return 0
    return max(0.0, (ts(job["completed"]) - ts(job["started"])).total_seconds() / 60)


def mac_category(run, job):
    if run["path"] == AGENT_QA:
        return "Agent QA"
    if run["path"] == BUILDER:
        return "Mac builder"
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
        for job in physical(rows):
            if not is_mac(job) or job["conclusion"] == "skipped":
                continue
            waited = (ts(job["started"]) - ts(job["created"])).total_seconds() / 60 if job["runner"] and job["started"] \
                and job["created"] else None
            out.append({"at": ts(job["started"] or job["created"]), "category": mac_category(run, job),
                        "minutes": job_minutes(job), "wait": waited,
                        # Not acquired (guardrail_report.unacquired): cancelled with no runner in a red or re-run
                        # attempt. A newer push cancels the whole run instead.
                        "starved": not job["runner"] and job["conclusion"] == "cancelled" and (
                            run["conclusion"] == "failure" or job["attempt"] < run["attempt"])})
    return out


# First match wins. A shard stopped by its sibling says "Fast fail: ci-ios-… failed first"; the sibling's own
# annotation names the cause. The ci-ios gate names each shard's result ("cancelled", older runs "abandoned").
CAUSES = (("Test failed", re.compile(r"Tests failed: |Fast fail: (?!ci-ios-(?:test|screens) failed first)")),
          ("Build or test failed", re.compile(r"exit code 65")),
          ("ci-core", re.compile(r"ci-core failed on this head")),
          ("Timed out", re.compile(r"maximum execution time|timed out", re.I)),
          ("No runner or shard cancelled", re.compile(
              r"not acquired|lost communication|shutdown signal|capacity constraints|ci-ios-\w+ (?:abandoned|cancelled)",
              re.I)),
          ("Other shard failed", re.compile(r"failed first")),
          ("Shard failed, no detail", re.compile(r"Process completed with exit code")))


def cause(messages):
    """Cause code for one failed job's annotations, first match in CAUSES."""
    text = " | ".join(messages)
    return next((c for c, rx in CAUSES if rx.search(text)), "Other")


def red_causes(snap):
    """(when, cause) per red PR CI attempt (run conclusion per attempt): ci-core first, then the failed Mac jobs' cause
    codes in CAUSES order. No jobs read for that attempt → "Unknown"."""
    order = [c for c, _ in CAUSES] + ["Other"]
    out = []
    for run in snap["runs"].values():
        if run["path"] != CI or run["event"] != "pull_request":
            continue
        rows = snap["jobs"].get(run["id"])
        for attempt, start, conclusion in attempts_of(snap, run):
            if conclusion != "failure" or rows == []:
                continue
            failed = [j for j in rows or [] if j["attempt"] == attempt and j["conclusion"] == "failure"]
            if rows is None or not failed:
                out.append((start, "Unknown"))
            elif {j["name"] for j in failed} & {"ci-core", "paths"}:
                out.append((start, "ci-core"))
            else:
                codes = [c if isinstance(c, str) else cause(c) for c in
                         (snap["annotations"].get(j["id"], "Other") for j in failed)]
                out.append((start, min(codes, key=order.index)))
    return out


def controller_busy(snap):
    spans_ = sorted((ts(r["created"]), ts(r["updated"]) + timedelta(seconds=60)) for r in snap["runs"].values()
                    if r["path"] == CONTROLLER and r["branch"] == "main")
    starts = [a for a, _ in spans_]
    def busy(when):
        i = bisect_right(starts, when)
        return any(a <= when <= b for a, b in spans_[max(0, i - 50):i])
    return busy


def interventions(snap):
    """Human-identity actions on the factory, by kind (everyone acts as one login). See INTERVENTIONS. Rows keep the
    evidence the incident classifier needs (event, label, run, previous attempt's conclusion, relay flag)."""
    busy = controller_busy(snap)
    items = snap["items"]
    merges = defaultdict(list)
    for n, item in items.items():
        if item["pr"] and item.get("merged"):
            for target in [n] + list(item.get("fixes", [])):
                merges[target].append(ts(item["merged"]))
    out = []
    def add(code, when, n, what, url, **extra):
        out.append({"at": ts(when) if isinstance(when, str) else when, "code": code, "n": n, "what": what, "url": url}
                   | extra)
    for n, item in items.items():
        made = ts(item["created"])
        events = snap["events"].get(n, [])
        copilot_branch = item["pr"] and item.get("head", "").startswith("copilot/")
        asked = min((ts(e["t"]) for e in events if e["e"] == "commented" and e.get("ask") and not e["human"]),
                    default=None)
        for e in events:
            event = e["e"]
            if event == "committed":
                if copilot_branch and not e.get("web"):
                    add("f", e["t"], n, "Commit on a Copilot branch", e.get("url") or item["url"])
                continue
            if event == "commented" and e.get("answer") == "reaction" and e.get("answered"):
                add("g", e["answered"], n, "Decision (emoji)", e.get("url") or item["url"])
                continue
            if not e["human"] or e["app"] or not e["t"]:
                continue
            when = ts(e["t"])
            if event == "commented" and not e["marker"]:
                if e["copilot"]:
                    add("b", when, n, "@copilot comment", e.get("url") or item["url"], relay=e.get("relay", False))
                elif asked and asked <= when:
                    add("g", when, n, "Decision", e.get("url") or item["url"], relay=e.get("relay", False))
                else:
                    add("a", when, n, "Comment", e.get("url") or item["url"], relay=e.get("relay", False))
            elif event == "reviewed":
                add("b", when, n, "PR review", e.get("url") or item["url"])
            elif event in ("assigned", "unassigned"):
                # Assigning Copilot also assigns the requester: one act, judged by the Copilot assignment.
                if abs(when - made) <= CREATION or e.get("to") == COPILOT and busy(when) or e.get("to") != COPILOT and any(
                        c["e"] == "assigned" and c.get("to") == COPILOT and abs(ts(c["t"]) - when) <= CREATION
                        for c in events):
                    add("x", when, n, f"{event.capitalize()} {e.get('to') or ''} (automation)".strip(), item["url"])
                    continue
                add("u", when, n, f"{event.capitalize()} {e.get('to') or ''}".strip(), item["url"])
            elif event == "closed" and any(timedelta(0) <= when - m <= AUTO_CLOSE for m in merges.get(n, [])):
                add("x", when, n, "Closed by a merge", item["url"])
            elif event in OPS:
                what = event.replace("_", " ").capitalize() + (f" {e['label']}" if e.get("label") else "")
                add("d", when, n, what, item["url"], event=event, label=e.get("label"))
        if item["pr"] and item["human"] and kind(item) == "Off-factory PR":
            add("e", item["created"], n, "PR built off-factory", item["url"])
    for run in snap["runs"].values():
        name = run["path"].rsplit("/", 1)[-1]
        tries = attempts_of(snap, run)
        for i, (attempt, start, _) in enumerate(tries):
            row = next((r for r in snap.get("attempts", {}).get(run["id"], []) if r[0] == attempt), None)
            is_human = row[2] if row else run["human"]
            if not is_human:
                continue
            if attempt > 1:
                add("c", start, None, f"Re-ran {name} (attempt {attempt})", run["url"], run=run["id"],
                    prev=tries[i - 1][2] if i else None, workflow=name)
            elif run["event"] == "workflow_dispatch":
                add("c", start, None, f"Dispatched {name}", run["url"], run=run["id"], workflow=name)
    return sorted(out, key=lambda r: r["at"])


def label_spans(events, names, now, human=None):
    """[(start, end, label)] while any of `names` was on the item (set by a bot, a person, or anyone)."""
    out = []
    for name in names:
        rows = [e for e in events if e.get("label") == name and (human is None or e["e"] != "labeled" or e["human"] == human)]
        out += [(a, b, name) for a, b in spans(rows, "labeled", {"unlabeled"}, now, label=name)]
    return out


class Incidents:
    """Recovery incidents: a person (or a laptop agent as the owner) restored progress the factory should have made.

    Each action gets a class (CLASSES) from evidence, never from the shared login alone. Confirmed recovery actions are
    grouped by item and lineage (an off-factory fix joins the held item it fixes; a re-run joins its PR) and an
    incident closes on verified recovery: a green PR round, a merge or a close after the action. A new failure after
    that starts a new incident."""

    def __init__(self, snap, f, rows, now):
        self.snap, self.f, self.now = snap, f, now
        self.run_pr = {r["id"]: n for n, runs in f.ci_runs.items() for r in runs}
        self.rows = [r | {"cls": self.classify(r)} for r in rows]
        self.list = self.group([r for r in self.rows if r["cls"] == "recovery"])

    def held(self, n, when):
        """A bot hold was on the item (or its open PRs) at `when`, or its last concluded PR round was red."""
        f = self.f
        # Closing links only: incidents don't follow `Part of` PRs.
        prs = [n] if f.items[n]["pr"] else sorted(p for p in f.prs_of[n] if n in f.items[p].get("fixes", []))
        for m in [n] + prs:
            if any(a <= when < b for a, b, _ in label_spans(self.snap["events"].get(m, []), BOT_HOLDS, self.now)):
                return True
        for p in prs:
            done = [r for r in f.rounds(p) if r[1] <= when]
            if done and done[-1][2] == "red":
                return True
        return False

    def outage_fix(self, n):
        """Held items an off-factory PR fixes: the PR closes an item that carried a bot hold when the PR opened."""
        item = self.f.items[n]
        opened = ts(item["created"])
        return sorted(t for t in item.get("fixes", []) if t in self.f.items and (
            "factory:unblocker" in self.f.items[t]["labels"] or self.held(t, opened)))

    def classify(self, r):
        code, n = r["code"], r["n"]
        if code == "x":
            return "automation"
        if code == "g":
            return "relay" if r.get("relay") else "owner"
        if r.get("relay"):
            return "relay"
        if code in ("b", "f"):
            return "recovery" if self.held(n, r["at"]) else "unknown"
        if code == "c":
            if "prev" in r:
                return "recovery" if r["prev"] in RECOVERED else "unknown"
            return "delivery" if r.get("workflow") in BY_HAND and not self.failed_before(r) else "recovery"
        if code == "e":
            return "recovery" if self.outage_fix(n) else "delivery"
        if code == "d":
            event, label = r.get("event"), r.get("label")
            if event == "unlabeled" and label in BOT_HOLDS:
                # Lifting a hold a person set is owner input; lifting the factory's own hold is a manual unstick.
                set_by = [e for e in self.snap["events"].get(n, []) if e["e"] == "labeled" and e.get("label") == label
                          and ts(e["t"]) <= r["at"]]
                return "owner" if set_by and max(set_by, key=lambda e: e["t"])["human"] else "recovery"
            if event == "labeled" and label in OWNER_LABELS:
                return "owner"
            if event in ("added_to_merge_queue", "merged", "ready_for_review", "removed_from_merge_queue"):
                if self.f.items[n].get("human"):
                    return "recovery" if self.outage_fix(n) else "delivery"
                return "recovery" if self.held(n, r["at"]) else "unknown"
        return "unknown"

    def failed_before(self, r):
        """The newest attempt of the same workflow, for a Mac build of the same idea, that had ended when this manual start
        happened failed."""
        ended, own = [], self.snap["runs"][r["run"]]
        for run in self.snap["runs"].values():
            if run["path"].endswith("/" + r["workflow"]) and run["id"] != r["run"] and build_for(run) == build_for(own):
                tries = attempts_of(self.snap, run)
                # An attempt that was run again has no end time of its own.
                ends = [min(a + BY_HAND[r["workflow"]], b) for (_, a, _), (_, b, _) in zip(tries, tries[1:])] + [ts(run["updated"])]
                ended += [(start, conclusion) for (_, start, conclusion), end in zip(tries, ends)
                          if conclusion and end <= r["at"]]
        return bool(ended) and max(ended)[1] in RECOVERED

    def key(self, r):
        n = r["n"] if r["n"] is not None else self.run_pr.get(r.get("run"))
        if n is None:
            return f"{r.get('workflow', 'run')} {r['at']:%Y-%m-%d}"
        if self.f.items[n]["pr"] and self.f.items[n].get("human"):
            fixed = self.outage_fix(n)
            if fixed:
                return fixed[0]
        return n

    def verified(self, key):
        """Times progress came back for this lineage. A PR: its green rounds, merge or close. An issue: a merge of a
        PR that closes it, or its close (a green round on the fixing PR alone doesn't free the held item)."""
        if not isinstance(key, int):
            return []
        f, item = self.f, self.f.items[key]
        if item["pr"]:
            out = [r[1] for r in f.rounds(key) if r[2] == "green"]
            out += [ts(item["merged"])] if item.get("merged") else []
        else:
            out = [ts(i["merged"]) for i in f.items.values() if i["pr"] and i.get("merged") and key in i.get("fixes", [])]
        out += [ts(item["closed"])] if item["state"] == "closed" else []
        return sorted(out)

    def group(self, rows):
        by = defaultdict(list)
        for r in rows:
            by[self.key(r)].append(r)
        out = []
        for key, acts in by.items():
            acts.sort(key=lambda r: r["at"])
            marks = self.verified(key)
            current = None
            for r in acts:
                if current and not any(current["actions"][-1]["at"] < m < r["at"] for m in marks):
                    current["actions"].append(r)
                    continue
                current = {"key": key, "actions": [r]}
                out.append(current)
            for inc in out:
                if inc["key"] == key:
                    last = inc["actions"][-1]["at"]
                    inc["start"] = inc["actions"][0]["at"]
                    inc["recovered"] = next((m for m in marks if m >= last), None)
                    inc["cause"] = cause_of(inc["actions"])
        return sorted(out, key=lambda i: i["start"])


def cause_of(actions):
    codes = {a["code"] for a in actions}
    labels = {a.get("label") for a in actions}
    if "e" in codes or any(a["code"] == "d" and a.get("event") in ("added_to_merge_queue", "merged") for a in actions):
        return "Off-factory fix"
    if labels & BOT_HOLDS:
        return "Stall or hold"
    if "f" in codes:
        return "Hands-on commits"
    if "b" in codes:
        return "Red CI or stuck Copilot"
    if any(a.get("prev") for a in actions):
        return "CI re-run"
    return "Manual wake"
