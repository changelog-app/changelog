"""Classify CI iOS failures from live Actions data. Caller serializes reconciliation."""

from collections import defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta
import re
import resource
import subprocess
import tempfile

from scripts.factory import watchdog as wd
from scripts.factory.sweep_transport import transport
from scripts.factory.tick import iso, number, parse_time


WORKFLOW = ".github/workflows/ci-ios.yml"
KEY = "runner:health"
RESERVATION = "<!-- factory-runner-retry:v1:"
SHA = re.compile(r"[0-9a-f]{40}")
HOUR = timedelta(hours=1)
SIGNATURES = {"missing-device", "runner-lost", "timeout"}
LOST = re.compile(r"(?:The (?:hosted )?runner(?:: [^\r\n]{1,128})? lost (?:communication|contact) with the server"
                  r"|The runner has received a shutdown signal)\b", re.I)
DEVICE = re.compile(r"(?:No available iPhone simulator found after \d+ attempts\. Installed simulator runtimes:"
                    r"|xcodebuild: error: Unable to find a destination matching the provided destination specifier:)")
TEST_FAILURE = re.compile(r"Test Case .* failed|Test Suite .* failed|with [1-9]\d* failures?|XCTAssert\w* failed"
                          r"|✘ Test .* failed|\*\* TEST (?:EXECUTE )?FAILED \*\*|Testing failed:", re.I)


def signature(conclusion, log, annotations):
    # Never emit diagnostic text. Match output, not the shell script printed by Actions.
    reasons = {"runner-lost"} if any(LOST.match(note) for note in annotations) else set()
    for line in annotations + log.splitlines():
        if TEST_FAILURE.search(line):
            return None
        line = re.sub(r"^(?:\d{4}-\d\d-\d\dT[\d:.]+Z )?(?:##\[error\])?", "", line)
        if DEVICE.match(line):
            reasons.add("missing-device")
    if conclusion == "timed_out" and not reasons and log.strip():
        return "timeout"
    return reasons.pop() if len(reasons) == 1 else None


def job_log(repo, job_id):
    # Spool to an anonymous file, never stdout. Reject oversized or incomplete evidence.
    limit = 16 * 1024 * 1024

    def limit_file():
        soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
        resource.setrlimit(resource.RLIMIT_FSIZE, (limit + 1 if soft < 0 else min(limit + 1, soft), hard))

    with tempfile.TemporaryFile(dir=".") as data:
        result = transport.command(["gh", "api", f"repos/{repo}/actions/jobs/{number(job_id)}/logs"],
                                   stdout=data, stderr=subprocess.PIPE, preexec_fn=limit_file)
        if result.returncode:
            raise RuntimeError("ci-ios log unavailable")
        if data.tell() > limit:
            raise ValueError("ci-ios log exceeds inspection limit")
        data.seek(0)
        return data.read().decode("utf-8-sig")


def checked_sha(value):
    if not SHA.fullmatch(value):
        raise ValueError("invalid run revision")
    return value


@dataclass(frozen=True)
class Health:
    status: str
    at: datetime

    def report(self):
        when = iso(self.at)
        text = (f"CI iOS passed at {when}; nudges and parking resumed." if self.status == "clear" else
                f"CI iOS runner outage (`{self.status}`) at {when}. Nudges and parking paused "
                "until a later CI iOS run passes.")
        return {KEY: {"fingerprint": self.status + " " + when, "text": "- " + text, "inbox_alert": True}}


def previous(repo):
    issues = wd.api(f"repos/{repo}/issues?state=all&creator=github-actions%5Bbot%5D&per_page=100", paginate=True)
    reports = sorted((issue for issue in issues if "pull_request" not in issue and issue["user"]["id"] == wd.BOT_ID
                      and wd.REPORT_MARKER in (issue["body"] or "")), key=lambda issue: number(issue["number"]))
    if sum(issue["state"] == "open" for issue in reports) > 1:
        raise ValueError("ambiguous watchdog report")
    for issue in reversed(reports):
        if issue["state"] == "open" and "factory:halt" in {label["name"] for label in issue["labels"]}:
            raise ValueError("watchdog report halted")
        entry = wd.report_state(issue["body"]).get(KEY)
        if entry:
            status, stamp = entry["fingerprint"].split()
            if status not in SIGNATURES | {"clear"}:
                raise ValueError("invalid runner health")
            return Health(status, parse_time(stamp))
    return None


@dataclass(frozen=True)
class Observation:
    stamp: datetime
    pr: int
    outcome: str


def transition(health, events, now):
    # Keep the outage even if all three heads move or the hour expires. A pass at
    # the same timestamp is not proof it followed the threshold-crossing failure.
    latest = defaultdict(dict)
    for event in sorted(events, key=lambda e: (e.stamp, e.outcome == "success")):
        if event.stamp > now:
            raise ValueError("ci-ios completion in the future")
        if health and event.stamp <= health.at:
            continue
        if event.outcome == "success":
            if health and health.status != "clear":
                health = Health("clear", event.stamp)
                latest.clear()
        elif not health or health.status == "clear":
            seen = latest[event.outcome]
            seen[event.pr] = event.stamp
            if now - event.stamp <= HOUR and sum(event.stamp - at <= HOUR for at in seen.values()) >= 3:
                health = Health(event.outcome, event.stamp)
    return health


def trusted_run(run, repo):
    return (run["path"] == WORKFLOW and (run["head_repository"] or {}).get("full_name") == repo
            and (run["event"] == "pull_request" or (run["event"] == "push" and run["head_branch"] == "main")))


def runs(repo, now):
    page = 1
    while True:
        batch = wd.api(f"repos/{repo}/actions/workflows/ci-ios.yml/runs?per_page=100&page={page}")["workflow_runs"]
        if not isinstance(batch, list):
            raise ValueError("invalid ci-ios runs")
        for run in batch:
            # Actions permits reruns for 30 days. Older runs cannot be retry targets.
            if now - parse_time(run["created_at"]) > timedelta(days=31):
                return
            if trusted_run(run, repo):
                yield run
        if len(batch) < 100:
            return
        page += 1


def outcome(repo, run, attempt):
    run_id = number(run["id"])
    path = f"repos/{repo}/actions/runs/{run_id}/attempts/{number(attempt)}/jobs?per_page=100"
    page = wd.api(path)
    if page["total_count"] != len(page["jobs"]):
        raise ValueError("incomplete ci-ios job inventory")
    jobs = [job for job in page["jobs"] if job["name"] == "ci-ios"]
    if len(jobs) != 1:
        raise ValueError("missing or ambiguous ci-ios job")
    job = jobs[0]
    if job["run_id"] != run_id or job["head_sha"] != run["head_sha"] or job.get("run_attempt", attempt) != attempt:
        raise ValueError("ci-ios job revision changed")
    if job["status"] != "completed" or job["conclusion"] not in {"failure", "timed_out", "success"}:
        return None
    at = parse_time(job["completed_at"])
    if job["conclusion"] == "success":
        return (at, "success") if any(step["name"] == "Build and test simulator" and step["conclusion"] == "success"
                                      for step in job["steps"]) else None
    job_id = number(job["id"])
    notes = [a["message"] for a in wd.api(f"repos/{repo}/check-runs/{job_id}/annotations?per_page=100",
                                           paginate=True) if a["annotation_level"] == "failure"]
    # A disconnected runner may never upload its log; the platform diagnostic suffices.
    reason = signature(job["conclusion"], "", notes)
    if reason != "runner-lost":
        if job["conclusion"] != "timed_out" and not any(
                step["name"] == "Build and test simulator" and step["conclusion"] == "failure"
                for step in job["steps"]):
            return None
        reason = signature(job["conclusion"], job_log(repo, job_id), notes)
    return (at, reason) if reason else None


def label_set(pull):
    return frozenset(label["name"] for label in pull["labels"])


def inventory(repo, allowed, now, *, retries):
    health = previous(repo)
    if not retries and health and health.status != "clear":
        # Only the serialized watchdog may publish recovery from a recorded outage.
        return health, []
    events, candidates = [], []
    # Include the hour preceding a recent threshold. Polls need not coincide with failures.
    recent_window = now - 2 * HOUR
    since = min(recent_window, health.at) if health and health.status != "clear" else recent_window
    history = list(runs(repo, now))
    possible = {number(link["number"]) for run in history if run["event"] == "pull_request"
                and parse_time(run["updated_at"]) >= recent_window
                and (run["conclusion"] in {"failure", "timed_out"} or number(run["run_attempt"]) > 1)
                for link in run["pull_requests"]}
    unlinked = any(run["event"] == "pull_request" and not run["pull_requests"]
                   and parse_time(run["updated_at"]) >= recent_window for run in history)
    inspect_health = len(possible) >= 3 or unlinked or health and health.status != "clear"
    if not retries and not inspect_health:
        # In the common healthy case the read-only gate needs only run summaries.
        return health, []
    pulls = {number(p["number"]): p for p in wd.api(f"repos/{repo}/pulls?state=open&base=main&per_page=100",
                                                    paginate=True) if wd.trusted_pull(p, repo, allowed)}
    targets = defaultdict(list)
    if retries:
        for pr, p in pulls.items():
            if not label_set(p) & wd.STALL_STOPS:
                targets[p["head"]["ref"], p["head"]["sha"]].append(pr)
    blobs = {}

    def workflow_blob(ref):
        if ref not in blobs:
            blobs[ref] = checked_sha(wd.api(f"repos/{repo}/contents/{WORKFLOW}?ref={ref}")["sha"])
        return blobs[ref]

    for run in history:
        head = checked_sha(run["head_sha"])
        pr = 0
        updated = parse_time(run["updated_at"])
        latest = number(run["run_attempt"])
        recent = inspect_health and updated >= recent_window
        recover = (health and health.status != "clear" and updated > health.at
                   and (run["conclusion"] == "success" or latest > 1))
        inspect = ((recent or recover) and
                   (latest > 1 or run["conclusion"] in {"success", "failure", "timed_out"}))
        # GitHub lists runs newest first. Even a pending run supersedes older failures.
        target = targets.pop((run["head_branch"], head), []) if run["event"] == "pull_request" else []
        retryable = (len(target) == 1 and latest == 1 and run["status"] == "completed"
                     and run["conclusion"] in {"failure", "timed_out"}
                     and now - parse_time(run["created_at"]) <= timedelta(days=30))
        if not (retryable or inspect):
            continue
        if run["event"] == "pull_request":
            links = run["pull_requests"]
            if not links:
                links = wd.api(f"repos/{repo}/commits/{head}/pulls?per_page=100", paginate=True)
            if len(links) != 1:
                if inspect:
                    raise ValueError("ambiguous ci-ios pull request")
                continue
            pr = number(links[0]["number"])
            if pr not in pulls:
                pulls[pr] = wd.api(f"repos/{repo}/pulls/{pr}")
            pull = pulls[pr]
            if ((pull["head"]["repo"] or {}).get("full_name") != repo or pull["base"]["ref"] != "main"
                    or not (pull["user"]["id"] in {wd.BOT_ID, wd.COPILOT_ID, wd.DEPENDABOT_ID}
                            or pull["user"]["login"] in allowed) or pull["head"]["ref"] != run["head_branch"]):
                continue
            retryable = retryable and target == [pr]
            if not inspect:
                if retryable:
                    candidates.append((pull, run, False))
                continue
            if workflow_blob(head) != workflow_blob("main"):
                continue
        for attempt in range(latest, 0, -1):
            if attempt == latest and (run["status"] != "completed"
                                      or run["conclusion"] not in {"failure", "timed_out", "success"}):
                continue
            result = outcome(repo, run, attempt)
            if result:
                at, kind = result
                if attempt == latest and kind == "success" and run["conclusion"] != "success":
                    continue
                if at >= since and (pr or kind == "success"):
                    events.append(Observation(at, pr, kind))
                if retryable and attempt == 1 and kind in SIGNATURES:
                    candidates.append((pull, run, True))
                if at < since:
                    break
    return transition(health, events, now), candidates


def retry(repo, allowed, pull, run, classified):
    pr = number(pull["number"])
    head = checked_sha(run["head_sha"])
    run_id = number(run["id"])
    prefix = f"repos/{repo}"
    comments = wd.api(f"{prefix}/issues/{pr}/comments?per_page=100", paginate=True)
    heads = []
    for comment in comments:
        if comment["user"]["id"] != wd.BOT_ID or not comment["body"].startswith(RESERVATION):
            continue
        marker = re.fullmatch(re.escape(RESERVATION) + r"([0-9a-f]{40}):[1-9]\d* -->", comment["body"])
        if not marker or comment["created_at"] != comment["updated_at"]:
            raise ValueError("unverifiable ci-ios retry reservation")
        heads.append(marker[1])
    if head in heads or len(heads) >= 2:
        return
    if not classified:
        blobs = [checked_sha(wd.api(f"{prefix}/contents/{WORKFLOW}?ref={ref}")["sha"]) for ref in (head, "main")]
        if blobs[0] != blobs[1]:
            return
        result = outcome(repo, run, 1)
        if not result or result[1] not in SIGNATURES:
            return

    def still_eligible():
        latest = wd.api(f"{prefix}/actions/workflows/ci-ios.yml/runs?head_sha={head}&event=pull_request&per_page=1")
        if [r["id"] for r in latest["workflow_runs"]] != [run_id]:
            return False
        live = wd.api(f"{prefix}/actions/runs/{run_id}")
        if (not trusted_run(live, repo) or live["event"] != "pull_request" or live["head_sha"] != head
                or live["status"] != "completed" or live["conclusion"] != run["conclusion"]
                or live["run_attempt"] != 1):
            return False
        links = live["pull_requests"] or wd.api(f"{prefix}/commits/{head}/pulls?per_page=100", paginate=True)
        if [p["number"] for p in links] != [pr]:
            return False
        current = wd.api(f"{prefix}/pulls/{pr}")
        return (wd.trusted_pull(current, repo, allowed) and current["head"]["sha"] == head
                and current["head"]["ref"] == live["head_branch"]
                and label_set(current) == label_set(pull) and not label_set(current) & wd.STALL_STOPS)

    if still_eligible():
        wd.write_json(f"{prefix}/issues/{pr}/comments", "POST", {"body": f"{RESERVATION}{head}:{run_id} -->"})
        # A lost response spends the reservation. Never replay a possibly accepted mutation.
        if still_eligible():
            wd.write(f"{prefix}/actions/runs/{run_id}/rerun-failed-jobs")
            wd.metric("ci_ios_retry", pr)


def reconcile(repo, allowed, now, skipped):
    health, candidates = inventory(repo, allowed, now, retries=True)
    for pull, run, classified in candidates:
        skipped.scan([pull], lambda item: retry(repo, allowed, item, run, classified), "runner retry")
    return (health.report() if health else {}), bool(health and health.status != "clear")


def recovery_clear(repo, allowed, now):
    """Read-only gate. An incomplete outage inventory never authorizes other writes."""
    try:
        health, _ = inventory(repo, allowed, now, retries=False)
        return not health or health.status == "clear"
    except (*wd.ITEM_ERRORS, AttributeError, IndexError):
        return False
