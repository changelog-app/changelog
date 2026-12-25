"""Collect guardrail changes and enforce the two-red-round stop."""

from datetime import datetime, timedelta, timezone
import fnmatch
import re
from urllib.parse import urlencode

from . import diagnose, flakes
from .canary import main_red
from .owner_identity import LOGIN_PATTERN
from .parking import REPAIR_PARK
from .watchdog import LOG


BOT = 41898282
CI = ".github/workflows/ci.yml"
ROUND = re.compile(r"<!-- factory-ci-round:v1:([1-9]\d*):([a-f0-9]{40}):([1-9]\d*) -->")
STALL = "<!-- factory-ci-stall:v1 -->"
STALLED = "factory:stalled"
CONFLICT = re.compile(r"<!-- factory-watchdog:conflict:v1:([a-f0-9]{40}):[a-f0-9]{40} -->\Z")
# Runner starvation (#241, #249, #253): "not acquired" costs no runner minutes, so re-run every GAP for up to WINDOW
# per run, then one visible notice (coordinator 2026-12-16; was 3 retries, 30 min apart). A note every NOTE_EVERY
# attempts keeps the 4 h stall clock fresh without a comment per retry.
WINDOW = timedelta(hours=6)
NOTE_EVERY = 3
# GitHub ends a job past `timeout-minutes` as `cancelled` with this annotation (#301, #296, #300 sat 1-3 h silent).
TIMEOUT = "has exceeded the maximum execution time"
GAP = timedelta(minutes=5)
# Retro 2026-12-19 (coordinator): #428 spent 3 Copilot rounds on capture plumbing. Copilot cannot fix a runner, a
# simulator host or a setup step, and a known flake needs another machine, not a change. Either is held from Copilot,
# re-run once, and never a red round; infra still red after that goes to one factory issue.
# Coordinator 2026-12-22: a slow runner that hits the job cap after its tests passed is infra too (#549 parked on run
# 50961821102, #553 run 50924527463). A shard that stopped only because its sibling failed first follows the sibling
# (#552 run 50920640483: lost runner, then a fast-failed sibling, counted a red round and stalled).
# #598: a real ci-ios-timer red is a red round; its setup or host failures are infra like the shards'.
SHARDS = ("ci-core", "ci-ios-test", "ci-ios-screens", "ci-ios-timer")
TESTS = "Build and test simulator"
FAST_FAIL = re.compile(r"Fast fail: ci-ios-(?:test|screens) failed first; this shard stopped\.")
UNCOMPILED = re.compile(r"^(?:\S+Z )?\*\* TEST BUILD FAILED \*\*\s*$", re.M)
SETUP = re.compile(r"Set up job|Run actions/(?:checkout|upload-artifact)@\w+|Require Xcode [\d.]+|Install pinned \w+|"
                   r"Trust the Swift installer signing key|Run swift-actions/setup-swift@\w+|Post .+|Complete job")
HOST = re.compile(r"runner has received a shutdown signal|lost communication with the server|signal kill before "
                  r"establishing connection|never finished bootstrapping|Unable to boot|Failed to boot|"
                  r"Incompatible device|No space left on device|"
                  # The simulator never started the app, twice in a row (#679 2026-12-25).
                  r"Failed to get background assertion for target app|does not have a process ID", re.I)
HELD = re.compile(r"<!-- factory-ci-held:v1:([1-9]\d*):([a-f0-9]{40}):([1-9]\d*) -->\Z")
INFRA = "factory:ci-infra"
FLAKES = re.compile(r"<!-- factory-flakes:v1:\d{4}-\d\d-\d\d -->\Z")
SITE = re.compile(r"`([\w+]+\.swift:\d+)`")
ALLOWLIST = {"tests/test_assignment_isolation.py", ".github/workflows/factory-controller.yml"}
# Paths whose change alters factory guardrails. Lowercased fnmatch patterns.
CONTROL = (".github/*", "config/factory/*", "factory.json", "*/factory.json", "factory.y*ml", "*/factory.y*ml",
           ".gitleaks*", ".swiftlint*", "codeowners", "scripts/*", "tests/*")
CATEGORIES = {"assignment-secret isolation or its reviewed job allowlist", "workflow configuration",
              "guardrail tests", "repository settings controls", "factory policy code",
              "repository guardrail configuration"}


def pages(request, path):
    sep = "&" if "?" in path else "?"
    for i in range(1, 32):
        page = request("GET", f"{path}{sep}page={i}&per_page=100")
        if not isinstance(page, list) or len(page) > 100:
            raise ValueError("Invalid reporting page")
        yield from page
        if len(page) < 100:
            return
    raise ValueError("Reporting inventory too large")


def categories(paths):
    labels = set()
    for p in paths:
        if not any(fnmatch.fnmatchcase(p.lower(), pattern) for pattern in CONTROL):
            continue
        if p in ALLOWLIST:
            labels.add("assignment-secret isolation or its reviewed job allowlist")
        elif p.startswith(".github/workflows/"):
            labels.add("workflow configuration")
        elif p.startswith("tests/"):
            labels.add("guardrail tests")
        elif p.startswith("scripts/repo-settings/"):
            labels.add("repository settings controls")
        elif p.startswith("scripts/factory/"):
            labels.add("factory policy code")
        else:
            labels.add("repository guardrail configuration")
    return ", ".join(sorted(labels))


def _time(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def _owned(item):
    return item["user"]["id"] == BOT and item["created_at"] == item["updated_at"]


def eligible(pr, repo, allowed):
    return (pr["state"] == "open" and pr["base"]["ref"] == "main" and
            (pr["head"]["repo"] or {}).get("full_name") == pr["base"]["repo"]["full_name"] == repo and
            not any(label["name"] in {"factory:halt", "factory:parked"} for label in pr["labels"]) and
            (pr["user"]["id"] in {198982749, 49699333} or pr["user"]["login"] in allowed))


def unacquired(request, run):
    """Each non-success job cancelled with no runner and no steps (#241): those jobs, else []."""
    page = request("GET", f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")
    jobs = page["jobs"]
    if page["total_count"] != len(jobs):
        raise ValueError("Incomplete CI jobs")
    # The ci-ios gate fails whenever a shard does, starved or not: judge the shards (coordinator 2026-12-16).
    bad = [j for j in jobs if j["conclusion"] not in {"success", "skipped", "neutral"}
           and not (j["name"] == "ci-ios" and j["conclusion"] == "failure")]
    return bad if bad and all(j["conclusion"] == "cancelled" and not j["runner_name"] and not j["steps"] for j in bad) else []


# Coordinator 2026-12-22 (xcode-27 runners: 57% unacquired since 09:29Z): the optional timer capture is never
# re-run for a runner; its re-runs only took Macs from required shards. A run red only for it is neither.
OPTIONAL = {"ci-ios-timer"}


def starved(request, run):
    """Red only because jobs never got a runner, and a required one is among them."""
    return any(j["name"] not in OPTIONAL for j in unacquired(request, run))


def optional_starved(request, run):
    """Red only because the optional timer capture never got a runner."""
    bad = unacquired(request, run)
    return bool(bad) and all(j["name"] in OPTIONAL for j in bad)


# Main-push-only macOS jobs: a starved one blocks TestFlight or the tour even when another job really failed.
RELEASE = {"testflight", "qa-tour", "qa-tour-shipped", "qa-tour-light", "qa-tour-ax5", "build"}


def release_starved(request, run):
    """A main release job never got a runner (cancelled, no runner, no steps; run 49810863355 testflight)."""
    page = request("GET", f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")
    return any(j.get("name") in RELEASE and j["conclusion"] == "cancelled" and not j["runner_name"] and not j["steps"]
               for j in page["jobs"])


def timed_out(request, run):
    """Cancelled run whose required job ran steps and hit its timeout: a red failure, never a supersede."""
    page = request("GET", f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")
    for job in page["jobs"]:
        if job["name"] in ("ci-core", "ci-ios-test", "ci-ios-screens") and job["conclusion"] == "cancelled" and job["steps"]:
            notes = request("GET", f"check-runs/{job['id']}/annotations?per_page=50")
            if any(n.get("annotation_level") == "failure" and TIMEOUT in str(n.get("message") or "") for n in notes):
                return True
    return False


def failed_shards(request, run):
    page = request("GET", f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")
    return [j for j in page["jobs"] if j["name"] in SHARDS and j["steps"]
            and j["conclusion"] in {"failure", "timed_out", "cancelled"}]


def stopped_at(job):
    return next((s["name"] for s in job["steps"] if s.get("conclusion") in {"failure", "cancelled", "timed_out"}), None)


def passed(log):
    """Some test ran and none ended on a failed attempt (a passed retry counts; a test cut off mid-run is neither)."""
    last = {}
    for line in log.splitlines():
        if (m := flakes.CASE.search(line)) and m[2] != "started":
            last[m[1]] = m[2]
    return bool(last) and "failed" not in last.values()


def infra(request, run, log=None):
    """Every failed shard stopped outside its tests: a setup or upload step (a timeout there too), a lost runner or
    simulator host in its failure annotations, or the job cap after its tests passed (needs `log`). A shard that
    fast-failed on its sibling follows the sibling. Names each `job step`, else None."""
    found = []
    for job in failed_shards(request, run):
        notes = request("GET", f"check-runs/{job['id']}/annotations?per_page=50")
        text = " ".join(str(n.get("message") or "") for n in notes if n.get("annotation_level") == "failure")
        step = stopped_at(job)
        if job["conclusion"] == "failure" and step == TESTS and FAST_FAIL.search(text):
            continue
        if job["conclusion"] == "cancelled" and TIMEOUT in text and step == TESTS and log and passed(log(job["id"])):
            found.append(f"{job['name']} `{step}` cap after passing tests")
            continue
        # A full list may hold both: one failure that isn't the host's, or has no assertion here, makes it a red round.
        named = diagnose.failed_tests(n for n in notes if n.get("annotation_level") == "failure")
        host = {n["title"] for n in notes if n.get("title") and HOST.search(str(n.get("message") or ""))}
        if job["conclusion"] == "cancelled" and TIMEOUT not in text or not (
                step and SETUP.fullmatch(step) or (named <= host if named else HOST.search(text))):
            return None
        found.append(f"{job['name']} `{step or 'lost runner'}`")
    return ", ".join(found) or None


def uncompiled(repo, head, log):
    """Every failed check on this head is an Xcode compile failure (a fast fail on its sibling aside). Copilot can't
    compile the app on Linux: #679 and #684 spent both repair rounds on compile errors before a first UI test ran."""
    broken = [r for r, notes in diagnose.failures(repo, head)
              if not any(FAST_FAIL.search(str(n.get("message") or "")) for n in notes)]
    return bool(broken) and all(r["name"] != "ci-core" and UNCOMPILED.search(log(r["id"])) for r in broken)


def shared(request, run, ideas):
    """Every named failing test of this PR run also failed in the red `main` run an open fix idea tracks: the PR
    didn't cause it (coordinator 2026-12-23: #552, #553 stalled on main's failure). `ideas()` → [(idea, names)].
    Names the idea, else None. A failed shard without a named failure (besides a sibling fast fail) → None."""
    titles = set()
    for job in failed_shards(request, run):
        notes = [n for n in request("GET", f"check-runs/{job['id']}/annotations?per_page=50")
                 if n.get("annotation_level") == "failure"]
        named = diagnose.failed_tests(notes)
        if not named and not any(FAST_FAIL.search(str(n.get("message") or "")) for n in notes):
            return None
        titles |= named
    for number, failed in ideas() if titles else ():
        if titles <= failed:
            return f"same failure as `main`, fix idea #{number}"
    return None


def red_main_ideas(request):
    """Open verified red-main fix ideas with the named failing tests of their red run."""
    found = []
    for issue in request("GET", "issues?labels=factory%3Aunblocker&state=open&per_page=20"):
        if not (red := main_red(issue)):
            continue
        jobs = request("GET", f"actions/runs/{red[1]}/jobs?per_page=100")["jobs"]
        found.append((issue["number"], diagnose.failed_tests(
            n for j in jobs if j.get("conclusion") == "failure"
            for n in request("GET", f"check-runs/{j['id']}/annotations?per_page=50") if n.get("annotation_level") == "failure")))
    return found


def flaky(request, log, run, now):
    """Every failed shard failed in its iOS tests only, at sites the bot log's daily flakes line named costliest
    first-attempt failures in the last 3 days (#414; on #147 until it retired 2026-12-22). Names the sites, else None."""
    jobs = failed_shards(request, run)
    if not jobs or any(j["name"] == "ci-core" or j["conclusion"] != "failure" or stopped_at(j) != TESTS for j in jobs):
        return None
    since = (now - timedelta(days=3)).strftime("%Y-%m-%dT%H:%M:%SZ")
    known = {site for c in pages(request, f"issues/{LOG}/comments?since={since}")
             if _owned(c) and FLAKES.search(c["body"]) for site in SITE.findall(c["body"])}
    if not known:
        return None
    sites = {site for j in jobs for _, _, site in flakes.attempts(log(j["id"]))}
    return ", ".join(f"`{s}`" for s in sorted(sites)) if sites and sites <= known else None


def report_infra(request, n, head, why, run):
    """Infra still red after its one re-run: one line per head on the open factory issue (opened once)."""
    marker = f"<!-- factory-ci-infra:v1:{n}:{head} -->"
    issues = [i for i in pages(request, f"issues?state=open&labels={INFRA.replace(':', '%3A')}")
              if i["user"]["id"] == BOT and "pull_request" not in i]
    line = (f"#{n} CI at {head[:7]} is red outside its tests after one re-run: {why} "
            f"(run {run['id']}, attempt {run['run_attempt']}). Held from Copilot.")
    if not issues:
        issue = request("POST", "issues", {"title": "CI infra failures", "labels": [INFRA], "body": (
            "Red CI that Copilot cannot fix: setup steps, lost runners, simulator hosts. Each comment is one PR head "
            "held from Copilot after one re-run. Fix the cause, then re-run that PR's failed jobs.")})
    else:
        issue = min(issues, key=lambda i: i["number"])
    if not any(_owned(c) and c["body"].endswith(marker) for c in pages(request, f"issues/{issue['number']}/comments")):
        request("POST", f"issues/{issue['number']}/comments", {"body": f"{line}\n\n{marker}"})


def expired(run, now):
    """Starved for WINDOW since the run's first attempt: stop re-running and say so once."""
    return now - _time(run["created_at"]) >= WINDOW


def due(run, now):
    """A starved attempt earns the next one GAP after it started, until the run is WINDOW old."""
    return not expired(run, now) and (run["run_attempt"] == 1 or now - _time(run["run_started_at"]) >= GAP)


def noted(run):
    return (run["run_attempt"] - 1) % NOTE_EVERY == 0


def rerun(request, run, where, marker):
    attempt = run["run_attempt"]
    request("POST", f"actions/runs/{run['id']}/rerun-failed-jobs", {})
    # A PR re-run notes the PR itself (reconcile_red); main has no item, so the bot log.
    if noted(run) and where.startswith("main"):
        request("POST", f"issues/{LOG}/comments", {"body": (
            f"Re-ran {where} CI at {run['head_sha'][:7]} (retry {attempt}): a required job never got a runner."
            f"\n\n<!-- factory-ci-rerun:v1:{marker}:{run['head_sha']}:{attempt} -->")})


def starved_out(where, run):
    """One notice per head once WINDOW of re-runs found no runner: never a silent wait."""
    return (f"{where} CI at {run['head_sha'][:7]} never got a runner in {WINDOW.seconds // 3600} h of re-runs; "
            "re-runs stopped. A push starts a new window."
            f"\n\n<!-- factory-ci-starved:v1:{run['head_sha']} -->")


# ci.yml run-name of autonomy.dispatch_full's suite=full dispatch.
FULL_TITLE = "CI full suite"


def quiet(request, run):
    """Green main push whose testflight skipped: it uploads nothing of its own."""
    if (run["status"], run["conclusion"]) != ("completed", "success"):
        return False
    page = request("GET", f"actions/runs/{run['id']}/attempts/{run['run_attempt']}/jobs?per_page=100")
    return any(j.get("name") == "testflight" and j["conclusion"] == "skipped" for j in page["jobs"])


def rerun_main(request, now=None):
    """Newest main push CI run starved, or a release job of it did (coordinator 2026-12-16: TestFlight sat
    behind a red qa-tour) → re-run failed jobs every GAP for up to WINDOW, then one bot-log notice. Behind quiet
    pushes, the newest push whose release job starved gets the same (coordinator 2026-12-24: #642's script-only
    push hid run 51469384639's starved testflight); its job's `latest` skips a build already uploaded. The newest
    full-suite dispatch gets the same (coordinator 2026-12-23: run 51289394163's ci-ios-test never got a runner,
    nothing re-ran it, and dispatch_full kept it as the baseline). Never a fresh suite. First re-run id, else None."""
    now = now or datetime.now(timezone.utc)
    pushes = request("GET", "actions/workflows/ci.yml/runs?branch=main&event=push&per_page=30")["workflow_runs"]
    push = pushes[:1]
    # Stop at the first push that uploaded, failed or still runs.
    for index, run in enumerate(pushes):
        if quiet(request, run):
            continue
        if index and release_starved(request, run):
            push = [run]
        break
    full = [r for r in request("GET", "actions/workflows/ci.yml/runs?branch=main&event=workflow_dispatch&per_page=10")[
        "workflow_runs"] if r.get("display_title") == FULL_TITLE][:1]
    done = None
    for run, event, where in [(r, "push", "main") for r in push] + [(r, "workflow_dispatch", "main full suite")
                                                                      for r in full]:
        if ((run["path"], run["head_branch"], run["event"]) != (CI, "main", event)
                or run["status"] != "completed" or run["conclusion"] not in ("failure", "cancelled")
                or not re.fullmatch("[a-f0-9]{40}", run["head_sha"])
                or not (expired(run, now) or due(run, now))
                or not (starved(request, run) or event == "push" and release_starved(request, run))):
            continue
        if expired(run, now):
            notice = starved_out(where, run)
            logged = pages(request, f"issues/{LOG}/comments?since={run['created_at']}")
            if not any(_owned(c) and c["body"] == notice for c in logged):
                request("POST", f"issues/{LOG}/comments", {"body": notice})
            continue
        rerun(request, run, where, "main" if event == "push" else "main-full")
        done = done or run["id"]
    return done


def red_history(request, pr, repo, now=None, log=None):
    """Return (red rounds, starved run to re-run, starved-out run, held, red starts, still running). Runner-starved and infra
    attempts never count as red; held = (kind, why, run) when the live head's newest attempt is infra or a first-attempt
    flake."""
    # One branch page, newest runs first. Look behind reruns only until two rounds are proven.
    head, branch = pr["head"]["sha"], pr["head"]["ref"]
    query = urlencode({"event": "pull_request", "branch": branch, "per_page": 100})
    runs = request("GET", "actions/runs?" + query)["workflow_runs"]
    red, reruns, hungry, held, starts = set(), [], set(), {}, {}
    unique = newest = None
    cache = []
    def ideas():
        if not cache:
            cache.append(red_main_ideas(request))
        return cache[0]

    def redden(run):  # Starts keyed by run and attempt: two runs on one head never overwrite (Astra on #668).
        red.add((run["head_sha"], str(run["run_attempt"])))
        starts[(run["id"], run["run_attempt"])] = (run["head_sha"], str(run["run_attempt"]), run.get("run_started_at"))

    def observe(run):
        if (run["status"] == "completed" and run["conclusion"] == "cancelled"
                and _time(run["updated_at"]) - _time(run["run_started_at"]) >= timedelta(minutes=29)
                and timed_out(request, run)):
            if why := infra(request, run, log):
                held[(run["id"], run["run_attempt"])] = ("infra", why)
            else:
                redden(run)
            return
        if run["status"] != "completed" or run["conclusion"] not in {"failure", "timed_out", "action_required"}:
            return
        if run["conclusion"] == "failure" and starved(request, run):
            hungry.add((run["id"], run["run_attempt"]))
        elif run["conclusion"] == "failure" and optional_starved(request, run):
            return
        elif why := infra(request, run, log):
            held[(run["id"], run["run_attempt"])] = ("infra", why)
        elif why := shared(request, run, ideas):
            held[(run["id"], run["run_attempt"])] = ("shared", why)
        else:
            redden(run)

    for run in runs:
        if (run["event"] != "pull_request" or run["path"] != CI or run["head_branch"] != branch or
                (run["head_repository"] or {}).get("full_name") != repo):
            continue
        if (not re.fullmatch("[a-f0-9]{40}", run["head_sha"]) or type(run["id"]) is not int or run["id"] < 1
                or type(run["run_attempt"]) is not int or run["run_attempt"] < 1):
            raise ValueError("Invalid CI history")
        if run["pull_requests"]:
            if not any(p["number"] == pr["number"] and p["base"]["repo"]["id"] == pr["base"]["repo"]["id"]
                       and p["base"]["ref"] == "main" for p in run["pull_requests"]):
                continue
        else:
            if run["head_sha"] != head or _time(run["created_at"]) < _time(pr["created_at"]):
                continue
            if unique is None:
                # Do not infer prior heads from branch names. Resolve only the live head.
                linked = request("GET", f"commits/{head}/pulls?per_page=100")
                unique = len(linked) < 100 and [p["number"] for p in linked if p["state"] == "open" and
                          p["head"]["sha"] == head and p["base"]["ref"] == "main" and
                          (p["head"]["repo"] or {}).get("full_name") == p["base"]["repo"]["full_name"] == repo
                          ] == [pr["number"]]
            if not unique:
                continue
        observe(run)
        if run["head_sha"] == head and (newest is None or run["id"] > newest["id"]):
            newest = run
        if run["run_attempt"] > 1:
            reruns.append(run)

    now = now or datetime.now(timezone.utc)
    key = newest and (newest["id"], newest["run_attempt"])
    if (log and newest and newest["run_attempt"] == 1 and (head, "1") in red
            and (why := flaky(request, log, newest, now))):
        red.discard((head, "1"))
        held[key] = ("flake", why)
    hold = newest and key in held and (*held[key], newest)
    running = newest is not None and newest["status"] != "completed"
    hungry_now = newest is not None and key in hungry
    retry = newest if hungry_now and due(newest, now) else None
    spent = newest if hungry_now and expired(newest, now) else None
    budget = 6
    for run in sorted(reruns, key=lambda r: r["head_sha"] != head):
        for attempt in range(run["run_attempt"] - 1, 0, -1):
            if not budget or (len(red) >= 2 and any(sha == head for sha, _ in red)):
                return red, retry, spent, hold, starts, running
            old = request("GET", f"actions/runs/{run['id']}/attempts/{attempt}")
            budget -= 1
            if (old["id"], old["head_sha"], old["run_attempt"]) != (run["id"], run["head_sha"], attempt):
                raise ValueError("Inconsistent CI attempt")
            observe(old)
    return red, retry, spent, hold, starts, running


def rerun_parked(request, pr, repo, allowed):
    """Coordinator 2026-12-23 (#605 at 6bcf8288): a parked PR's recovery push whose Mac shard never got a runner was
    never re-run (`eligible` skips parked PRs), so it never went green and never unparked. Starvation only, same gap,
    window and notes as `reconcile_red`, for a head whose CI run started after the newest park label; never a red
    round, Copilot ask or stall. A halt, an older head or any other failure: nothing. Nor a hand park: green can't
    unpark it (#598 took five re-runs). Returns the re-run id."""
    names = {label["name"] for label in pr["labels"]}
    unparked = pr | {"labels": [label for label in pr["labels"] if label["name"] != "factory:parked"]}
    if "factory:parked" not in names or "factory:halt" in names or not eligible(unparked, repo, allowed):
        return None
    n, head = pr["number"], pr["head"]["sha"]
    if type(n) is not int or n < 1:
        raise ValueError("Invalid PR number")
    parks = sorted((e["created_at"], (e.get("actor") or {}).get("id")) for e in pages(request, f"issues/{n}/events")
                   if e.get("event") == "labeled" and (e.get("label") or {}).get("name") == "factory:parked")
    if not parks or parks[-1][1] != BOT:
        return None
    _, retry, spent, *_ = red_history(request, pr, repo)
    for run in (retry, spent):
        if run is None or run["head_sha"] != head or run["created_at"] < parks[-1][0]:
            continue
        live = request("GET", f"pulls/{n}")
        if (live["head"]["sha"] != head or {label["name"] for label in live["labels"]} != names
                or live.get("mergeable_state") == "dirty"):
            return None
        if run is retry:
            rerun(request, run, f"#{n}", n)
            if noted(run):
                request("POST", f"issues/{n}/comments", {"body": (
                    f"CI never got a runner. Re-ran failed jobs (retry {run['run_attempt']}).")})
            return run["id"]
        notice = starved_out(f"#{n}", run)
        if not any(_owned(c) and c["body"] == notice for c in pages(request, f"issues/{n}/comments")):
            request("POST", f"issues/{n}/comments", {"body": notice})
    return None


def reconcile_red(request, pr, repo, allowed, log=None):
    """Recover coalesced completions. Never stop work from an old head alone. Returns the hold kind, `running` for a head
    whose CI run isn't judged yet, else None."""
    if not eligible(pr, repo, allowed):
        return
    n = pr["number"]
    if type(n) is not int or n < 1:
        raise ValueError("Invalid PR number")
    head = pr["head"]["sha"]
    red, retry, spent, hold, starts, running = red_history(request, pr, repo, log=log)
    if retry is not None:
        live = request("GET", f"pulls/{n}")
        # A conflicting head can't merge; its fix is a new head with its own CI (#651, 2026-12-24).
        if eligible(live, repo, allowed) and live["head"]["sha"] == head and live.get("mergeable_state") != "dirty":
            rerun(request, retry, f"#{n}", n)
            # PR note too: a retry is progress, so the 4 h stall card restarts its clock.
            if noted(retry):
                request("POST", f"issues/{n}/comments", {"body": (
                    f"CI never got a runner. Re-ran failed jobs (retry {retry['run_attempt']}).")})
    if spent is not None:
        notice = starved_out(f"#{n}", spent)
        live = request("GET", f"pulls/{n}")
        if (eligible(live, repo, allowed) and live["head"]["sha"] == head
                and not any(_owned(c) and c["body"] == notice for c in pages(request, f"issues/{n}/comments"))):
            request("POST", f"issues/{n}/comments", {"body": notice})
    if not hold and head not in {sha for sha, _ in red}:
        return "running" if running else None
    path = f"issues/{n}/comments"
    every = list(pages(request, path))
    if diagnose.updating(every, head):
        return "running"  # Admission updates the branch; the new head's round brings the full list.
    raw = diagnose.since_restart(every)[-1]
    # An attempt re-run as held never counts as a red round, even if its re-run is red.
    red -= {(m[2], m[3]) for c in every if _owned(c) and (m := HELD.search(c["body"])) and m[1] == str(n)}
    if hold:
        kind, why, run = hold
        live = request("GET", f"pulls/{n}")
        if not (eligible(live, repo, allowed) and live["head"]["sha"] == head):
            return None
        if kind == "shared":
            # A re-run would test the same merge commit; admission updates the branch once the fix merges.
            idea = re.search(r"#([1-9]\d*)\Z", why)[1]
            marker = f"<!-- factory-ci-shared:v1:{n}:{head}:{idea} -->"
            if not any(_owned(c) and c["body"].endswith(marker) for c in every):
                request("POST", path, {"body": (
                    f"CI red with the same failure as `main` (fix idea #{idea}), so Copilot isn't asked. Once that fix "
                    f"merges, the factory updates this branch and CI runs again.\n\n{marker}")})
            return kind
        marker = f"<!-- factory-ci-held:v1:{n}:{head}:1 -->"
        if run["run_attempt"] == 1:
            if any(_owned(c) and c["body"].endswith(marker) for c in every):
                return kind
            request("POST", f"actions/runs/{run['id']}/rerun-failed-jobs", {})
            request("POST", path, {"body": (
                f"CI {kind} ({why}): re-ran failed jobs once instead of asking Copilot."
                f"\n\n{marker}")})
        elif kind == "infra":
            report_infra(request, n, head, why, run)
        else:
            return None
        return kind
    keys = sorted(red, key=lambda key: (key[0] != head, key))
    if not keys or keys[0][0] != head:
        return None
    owned = [c for c in raw if _owned(c)]
    seen = {m.groups()[1:] for c in owned if (m := ROUND.fullmatch(c["body"])) and m[1] == str(n)}
    # No @mention: the owner is pinged only by an owner-class ask on its source item (owner 2026-12-22).
    stalled = f"{STALL}\n#{n} stopped after two red CI rounds. Please review the failed checks."
    notices = [_time(c["created_at"]) for c in owned if (m := stalled_notice(c["body"])) and m[1] == str(n)]
    # Diagnose before stall (coordinator 2026-12-16): round 2 requests one diagnosis per PR; a stall from before
    # #311 (notice, no request) gets that one diagnosis too. After it, the same failure on a later head stalls. A failed
    # diagnosis or another failing test gets one more, also when the PR already stalled.
    ask, phase = (None, "none") if diagnose.again(raw, repo, head) else (diagnose.requested(raw), diagnose.state(raw))
    if notices and ask and max(notices) >= ask[1]:
        return
    def current(*, finish=False):
        live = request("GET", f"pulls/{n}")
        return (eligible(live, repo, allowed) and live["head"]["sha"] == head and
                live["head"]["ref"] == pr["head"]["ref"] and
                (finish or not any(label["name"] == STALLED for label in live["labels"])))

    def conflicted():
        # #409 02ea1af 19:18Z: unparked for conflict repair, then stalled on its stale red; no nudge went out.
        # Conflict repair goes first (same 3-nudge budget as unpark); the merge is a new head with its own CI.
        nudges = sum(m[1] == head for c in raw if (m := CONFLICT.search(c["body"] or "")))
        return request("GET", f"pulls/{n}").get("mergeable_state") == "dirty" and nudges < 3

    def record(sha, attempt):
        if not current(finish=bool(notices)):
            return False
        request("POST", path, {"body": f"<!-- factory-ci-round:v1:{n}:{sha}:{attempt} -->"})
        seen.add((sha, attempt))
        return True

    if ask is None:
        if len(seen) < 2 and seen.issuperset(keys) and not notices:
            return
        for sha, attempt in keys:
            if len(seen) < 2 and (sha, attempt) not in seen and not record(sha, attempt):
                return
        if (len(seen) >= 2 or notices) and current(finish=True):
            # Before the conflict check: conflict repair skips a stalled PR, so a conflicting one never moved (#684).
            if any(label["name"] == STALLED for label in request("GET", f"pulls/{n}")["labels"]):
                request("DELETE", f"issues/{n}/labels/{STALLED.replace(':', '%3A')}", {})
            if not conflicted():
                diagnose.request(repo, n, head, request)
        return
    for sha, attempt in keys:
        if (sha, attempt) not in seen and not record(sha, attempt):
            return
    # The live head is red here. Stall only if it is a later head than the diagnosed one: rounds of older heads
    # recorded after the request are history, not the extra round (#300 stalled 08:41Z on 5777427, ea68654).
    if head != ask[0] or phase == "failed":
        # #602 (coordinator 2026-12-24): parked 03:10Z, diagnosis asked 03:12Z, then an attempt started before the
        # park finished red 03:14Z and stalled it 04:22Z: one failure, two stops. Its start, not its finish, counts.
        parks = [_time(c["created_at"]) for c in owned if (m := REPAIR_PARK.fullmatch(c["body"])) and m[1] == head]
        tried = [s for sha, attempt, s in starts.values() if sha == head and (sha, attempt) in red]
        if (parks and head == ask[0] and ask[1] > max(parks) and tried
                and all(s and _time(s) < max(parks) for s in tried)):  # Every red run on this head, provably.
            return
        if conflicted():
            return
        if not current(finish=True):
            return
        # Not needs:decision: that label means an owner card on the source issue.
        if not any(label["name"] == STALLED for label in pr["labels"]):
            request("POST", f"issues/{n}/labels", {"labels": [STALLED]})
        if not current(finish=True):
            return
        request("POST", path, {"body": stalled})


def stalled_notice(body):
    return re.fullmatch(re.escape(STALL) + rf"\n(?:@{LOGIN_PATTERN} )?#([1-9]\d*) stopped after two red CI rounds"
                        r"\. Please review the failed checks\.", body)


def stalled_changes(repo, comments, start, end):
    # Read unedited, typed notices. Never quote arbitrary comment bodies in the digest.
    stalled = set()
    for c in comments:
        if not _owned(c) or not start <= _time(c["created_at"]) < end:
            continue
        match = stalled_notice(c["body"])
        if match and c["issue_url"] == f"https://api.github.com/repos/{repo}/issues/{match[1]}":
            stalled.add(int(match[1]))
    return stalled


def merged_changes(request, start, end):
    digest = []
    for listed in pages(request, "pulls?state=closed&base=main&sort=updated&direction=desc"):
        if _time(listed["updated_at"]) < start:
            break
        if not listed["merged_at"] or not start <= _time(listed["merged_at"]) < end:
            continue
        n = listed["number"]
        if type(n) is not int or n < 1:
            raise ValueError("Invalid PR number")
        pr = request("GET", f"pulls/{n}")
        if not pr["merged"] or pr["base"]["ref"] != "main" or pr["merged_at"] != listed["merged_at"]:
            raise ValueError("Inconsistent merge evidence")
        files = list(pages(request, f"pulls/{n}/files"))
        if len(files) != pr["changed_files"]:
            raise ValueError("Incomplete merged file inventory")
        paths = {f["filename"] for f in files}
        paths.update(f["previous_filename"] for f in files if f["status"] == "renamed")
        summary = categories(paths)
        if summary:
            digest.append((n, summary))
    return sorted(digest)
