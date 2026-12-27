"""Owner device checks (owner-approved 2026-12-23, zero-interventions plan: "A separate inbox for device checks").

Only planned criteria CI cannot observe (two phones, real push, Lock Screen or Dynamic Island), listed on trusted main
in CONFIG; a PR nominates one by adding an entry. After a verified TestFlight upload that contains the check's commit:
one card on the source issue (no mention) and `needs:test`. The owner replies `PASS N` or `FAIL N: notes` on its first
line (N = the card's build; fresh, unedited, owner only; no emoji). Pass: receipt, label off, and the source closes as
completed when the check is its last criterion (ideas parked on it resume). Fail: receipt, label off, one App-filed fix
idea (safe notes and the reply link), source stays open; a fresh card once a later upload contains that fix. One
reminder with a mention after 24 h unanswered. Never beside a decision card, never during a halt.
"""

from datetime import datetime, timedelta, timezone
import json
from pathlib import Path
import re
from urllib.parse import quote

from .canary import APP_LOGIN, DEVICE_LABEL, NOTE, device_body, device_fail, device_title
from .owner_identity import answer_text, is_owner, owner_login
from .watchdog import BOT_ID, api, timestamp, write_json

CONFIG = Path(".github/factory/device-checks.json")
LABEL = "needs:test"
CI, UPLOAD, UPLOADED = ".github/workflows/ci.yml", "Archive, cloud-sign and upload to TestFlight", "TestFlight uploaded "
SHA = re.compile(r"[a-f0-9]{40}")
CARD = re.compile(r"<!-- factory-device-test:v1:([1-9]\d{0,9}):([1-9]\d{0,9}):([a-f0-9]{40}) -->\Z")
RESULT = re.compile(r"<!-- factory-device-test-result:v1:([1-9]\d{0,9}):([1-9]\d{0,9}):(pass|fail):([1-9]\d{0,15}) -->\Z")
# First line only: `PASS N` alone, or `FAIL N` with optional notes. Anything else is conversation.
REPLY = re.compile(r"(?:(PASS) ([1-9]\d{0,9})|(FAIL) ([1-9]\d{0,9})(?::[ \t]*([^\n]*))?)[ \t]*(?:\n|\Z)", re.I)
IMAGE = re.compile(r"https://github\.com/user-attachments/assets/[0-9a-f-]{36}")
REMIND = timedelta(hours=24)
TEXT = re.compile(r"[^<>@`\n]{1,400}")


def reply(body):
    """(PASS|FAIL, build, notes) for a result reply, else None. Decisions and design relays skip these."""
    match = REPLY.match(answer_text(body))
    if not match:
        return None
    return ("PASS", int(match[2]), "") if match[1] else ("FAIL", int(match[4]), (match[5] or "").strip())


def checks(path=CONFIG):
    """Validated device checks from trusted main: one per issue, plain text, a full commit the build must contain."""
    rows = json.loads(path.read_text(encoding="utf-8"))["checks"]
    seen = set()
    for row in rows:
        texts = [row["title"], row["setup"], row["expected"], *row["steps"], row["evidence"]["note"]]
        covers = row.get("covers", [])
        if (type(row["issue"]) is not int or row["issue"] < 1 or row["issue"] in seen or not SHA.fullmatch(row["after"])
                or type(covers) is not list or not all(type(c) is int and c > 0 and c != row["issue"] for c in covers)
                or not 1 <= len(row["steps"]) <= 10 or not all(type(t) is str and TEXT.fullmatch(t) for t in texts)
                or type(row["evidence"]["images"]) is not int or not 0 <= row["evidence"]["images"] <= 8
                or type(row["complete"]) is not bool):
            raise ValueError("Invalid device check")
        seen.add(row["issue"])
    return rows


def device_issues(path=CONFIG):
    """Ideas whose last proof is a test after the merge: a merge never closes them and no follow-up is filed. `checks`
    ask the owner; `simulators` get no card, label or reminder, because the steps delete data (#652)."""
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        return set()
    return {int(c["issue"]) for c in data["checks"]} | {int(n) for n in data.get("simulators", [])}


def uploads(repo, limit=20):
    """(build, sha, run created) of verified TestFlight uploads from main pushes, newest first. A testflight job that
    skipped as superseded (#606) is green without an upload: only its `TestFlight uploaded <sha>` step counts."""
    runs = api(f"repos/{repo}/actions/workflows/ci.yml/runs?branch=main&event=push&status=completed&per_page={limit}")
    found = []
    for run in runs["workflow_runs"]:
        if (run.get("path"), run.get("head_branch"), run.get("event")) != (CI, "main", "push"):
            continue
        jobs = api(f"repos/{repo}/actions/runs/{int(run['id'])}/attempts/{int(run['run_attempt'])}/jobs?per_page=100")
        for job in jobs["jobs"]:
            if job.get("name") != "testflight" or job.get("conclusion") != "success":
                continue
            steps = {s["name"]: s.get("conclusion") for s in job.get("steps") or []}
            named = [name[len(UPLOADED):] for name in steps if name.startswith(UPLOADED)]
            if named and SHA.fullmatch(named[0]) and steps[UPLOADED + named[0]] == "success":
                found.append((int(run["run_number"]), named[0], run["created_at"]))
            elif not named and steps.get(UPLOAD) == "success" and SHA.fullmatch(run["head_sha"]):
                found.append((int(run["run_number"]), run["head_sha"], run["created_at"]))
    return sorted(found, reverse=True)


def contains(repo, commit, sha):
    return api(f"repos/{repo}/compare/{commit}...{sha}?per_page=1").get("status") in ("ahead", "identical")


def card_body(check, build, sha):
    steps = "\n".join(f"{i}. {step.replace('{build}', str(build))}" for i, step in enumerate(check["steps"], 1))
    images = check["evidence"]["images"]
    evidence = f" Attach {images} screenshots with it: {check['evidence']['note']}." if images else ""
    return (f"**TestFlight build {build}: {check['title']}**\n\n{check['setup']}\n\n{steps}\n\n"
            f"Expected: {check['expected']}\n\n"
            f"Reply `PASS {build}` or `FAIL {build}: <step and what you saw>` on the first line.{evidence} "
            "Hide notifications and identifiers in screenshots. Never post real journal data, invite codes or "
            f"account details.\n\n<!-- factory-device-test:v1:{check['issue']}:{build}:{sha} -->")


def safe(notes):
    """Owner notes for the fix idea: NOTE characters only, at most 200, else `none` (the reply link has the rest)."""
    text = re.sub(r"[^A-Za-z0-9 .,:;'()/_-]", " ", notes)
    text = " ".join(text.split())[:200].rstrip(" .")
    return text if NOTE.fullmatch(text) else "none"


def bot(c):
    return (c.get("user") or {}).get("id") == BOT_ID and c["created_at"] == c["updated_at"]


def note_once(path, entries, cid, kind, text):
    mark = f"<!-- factory-device-test-note:v1:{cid}:{kind} -->"
    if not any(bot(c) and c["body"].endswith(mark) for c in entries):
        write_json(f"{path}/comments", "POST", {"body": f"{text}\n\n{mark}"})


def set_label(path, labels, on):
    if on and LABEL not in labels:
        write_json(f"{path}/labels", "POST", {"labels": [LABEL]})
    elif not on and LABEL in labels:
        write_json(f"{path}/labels/{quote(LABEL, safe='')}", "DELETE", {})


def fix_idea(repo, number, build, sha, comment, notes, app_write):
    """The one fix idea for this card's FAIL reply (found again by its marker, never filed twice)."""
    rows = api(f"repos/{repo}/issues?creator={quote(APP_LOGIN)}&labels={quote(DEVICE_LABEL)}&state=all&per_page=100",
               paginate=True)
    for row in rows:
        if device_fail(row) == (number, build):
            return row
    if not any(label["name"] == DEVICE_LABEL for label in api(f"repos/{repo}/labels?per_page=100", paginate=True)):
        app_write("POST", f"repos/{repo}/labels", {"name": DEVICE_LABEL, "color": "d93f0b",
                                                    "description": "Fix for a failed owner device check"})
    issue = app_write("POST", f"repos/{repo}/issues", {
        "title": device_title(number, build), "labels": [DEVICE_LABEL],
        "body": device_body(repo, number, build, sha, comment["id"], safe(notes))})
    if device_fail(issue) != (number, build):
        raise RuntimeError("Device check fix idea not verified")
    return issue


def fixed_since(repo, idea):
    """When a failed check may get a fresh card: its fix idea closed as completed, by this commit (or at this time)."""
    if idea.get("state") != "closed" or idea.get("state_reason") != "completed":
        return None
    closes = [e for e in api(f"repos/{repo}/issues/{int(idea['number'])}/events?per_page=100", paginate=True)
              if e.get("event") == "closed"]
    commit = closes[-1].get("commit_id") if closes else None
    return ("commit", commit) if commit and SHA.fullmatch(commit) else ("time", idea["closed_at"])


def settle(repo, check, issue, entries, card, now, app_write):
    """Active card: first valid owner result after it wins; stale, edited or evidence-short replies get one note."""
    number, build, sha = int(card[1][1]), int(card[1][2]), card[1][3]
    path = f"repos/{repo}/issues/{number}"
    since = card[0]
    for c in sorted(entries, key=lambda c: c["id"]):
        if c["id"] <= since["id"] or not is_owner(c.get("user") or {}) or c["created_at"] < since["created_at"]:
            continue
        found = reply(c["body"])
        if not found:
            continue
        kind, got, notes = found
        if c["created_at"] != c["updated_at"]:
            note_once(path, entries, c["id"], "edited", f"I can't use an edited result. Reply again with `PASS {build}` "
                                                        f"or `FAIL {build}: <notes>`.")
            continue
        if got != build:
            note_once(path, entries, c["id"], "stale", f"Build {got} isn't the build on the card. Reply with "
                                                       f"`PASS {build}` or `FAIL {build}: <notes>`.")
            continue
        url = f"https://github.com/{repo}/issues/{number}#issuecomment-{c['id']}"
        if kind == "PASS":
            want = check["evidence"]["images"]
            if len(set(IMAGE.findall(c["body"]))) < want:
                note_once(path, entries, c["id"], "evidence", f"`PASS {build}` needs {want} screenshots: "
                                                              f"{check['evidence']['note']}. Reply again with them.")
                continue
            write_json(f"{path}/comments", "POST", {"body": (
                f"Recorded: the device check passed on build {build} ({url})."
                f"\n\n<!-- factory-device-test-result:v1:{number}:{build}:pass:{c['id']} -->")})
            set_label(path, labels(issue), False)
            linked(repo, check, number, build, url, "passed", app_write)
            if check["complete"]:
                # App token: its close wakes the controller, so ideas parked on this issue resume (parking.resume).
                app_write("PATCH", path, {"state": "closed", "state_reason": "completed"})
            return "pass"
        idea = fix_idea(repo, number, build, sha, c, notes, app_write)
        write_json(f"{path}/comments", "POST", {"body": (
            f"Recorded: the device check failed on build {build} ({url}). Fix idea: #{int(idea['number'])}. A fresh "
            "card follows once a build with that fix uploads."
            f"\n\n<!-- factory-device-test-result:v1:{number}:{build}:fail:{c['id']} -->")})
        set_label(path, labels(issue), False)
        linked(repo, check, number, build, url, "failed", app_write)
        return "fail"
    set_label(path, labels(issue), True)
    owner_since = [c for c in entries if is_owner(c.get("user") or {}) and c["created_at"] > since["created_at"]]
    mark = f"<!-- factory-device-test-reminder:v1:{number}:{build} -->"
    if (not owner_since and now - timestamp(since["created_at"]) >= REMIND
            and not any(bot(c) and c["body"].endswith(mark) for c in entries)):
        write_json(f"{path}/comments", "POST", {"body": (
            f"@{owner_login()} Build {build} is still waiting for your device check above.\n\n{mark}")})
        return "reminded"
    return "waiting"


def linked(repo, check, number, build, url, result, app_write):
    """Ideas whose owner trial this check also runs (#285 reopened for #288's two-phone run): one linked result each,
    never a second card. Passed and `complete` → closed as completed."""
    for other in check.get("covers", []):
        path = f"repos/{repo}/issues/{other}"
        if api(path).get("state") != "open":
            continue
        mark = f"<!-- factory-device-test-linked:v1:{other}:{number}:{build}:{result} -->"
        if not any(bot(c) and c["body"].endswith(mark) for c in api(f"{path}/comments?per_page=100", paginate=True)):
            write_json(f"{path}/comments", "POST", {"body": (
                f"The device check on #{number} {result} on TestFlight build {build}: {url}\n\n{mark}")})
        if result == "passed" and check["complete"]:
            app_write("PATCH", path, {"state": "closed", "state_reason": "completed"})


def labels(issue):
    return {label["name"] for label in issue["labels"]}


def reconcile(repo, check, now, app_write, builds):
    """One check: settle its active card, else post the next card once a verified upload qualifies."""
    number = check["issue"]
    path = f"repos/{repo}/issues/{number}"
    issue = api(path)
    if issue.get("state") != "open" or "pull_request" in issue or "factory:halt" in labels(issue):
        return None
    entries = api(f"{path}/comments?per_page=100", paginate=True)
    cards = [(c, m) for c in entries if bot(c) and (m := CARD.search(c["body"])) and int(m[1]) == number]
    results = {(int(m[2]), m[3]) for c in entries if bot(c) and (m := RESULT.search(c["body"])) and int(m[1]) == number}
    if cards and not {(int(cards[-1][1][2]), kind) for kind in ("pass", "fail")} & results:
        return settle(repo, check, issue, entries, cards[-1], now, app_write)
    last = int(cards[-1][1][2]) if cards else 0
    if (last, "pass") in results or "needs:decision" in labels(issue):
        return None
    found = builds()
    if not found or found[0][0] <= last or not contains(repo, check["after"], found[0][1]):
        return None
    build, sha, created = found[0]
    if last:
        ideas = [row for row in api(f"repos/{repo}/issues?creator={quote(APP_LOGIN)}&labels={quote(DEVICE_LABEL)}"
                                    "&state=all&per_page=100", paginate=True) if device_fail(row) == (number, last)]
        fixed = fixed_since(repo, ideas[0]) if ideas else None
        if not fixed or (fixed[0] == "commit" and not contains(repo, fixed[1], sha)) or (
                fixed[0] == "time" and created < fixed[1]):
            return None
    write_json(f"{path}/comments", "POST", {"body": card_body(check, build, sha)})
    set_label(path, labels(issue), True)
    return "card"


def main(repo, now, app_write, path=CONFIG):
    """Every device check. Uploads are read once, only when some check may need a new card."""
    if api(f"repos/{repo}/issues?labels=factory%3Ahalt&state=open&per_page=1"):
        return {}
    cache = []
    def builds():
        if not cache:
            cache.append(uploads(repo))
        return cache[0]
    if not any(label["name"] == LABEL for label in api(f"repos/{repo}/labels?per_page=100", paginate=True)):
        write_json(f"repos/{repo}/labels", "POST", {"name": LABEL, "color": "fbca04",
                                                    "description": "Owner device check waiting for a result"})
    return {check["issue"]: reconcile(repo, check, now, app_write, builds) for check in checks(path)}
