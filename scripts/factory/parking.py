"""Verify a bot's parking notice against live state in the same repository; revive reopened shelved ideas."""

from datetime import datetime, timedelta
import json
import re

from scripts.factory import diagnose
from scripts.factory.owner_identity import is_owner
from scripts.factory.review import HELD
from scripts.factory.watchdog import BOT_ID, COPILOT_ID, api, run, write_json


PARKED = "factory:parked"
STALLED = "factory:stalled"
ROUND = re.compile(r"<!-- factory-ci-round:v1:([1-9]\d*):([a-f0-9]{40}):([1-9]\d*) -->")
BOTS = {BOT_ID, COPILOT_ID}
HOLDS = {PARKED, STALLED, "factory:blocked", "blocked", "factory:rejected"}
REPAIR_PARK = re.compile(r"Parked: two repair requests did not fix this PR\.(?: Owner review needed\.)?\n\n"
                         r"<!-- factory-repair:parked:v1:([a-f0-9]{40}) -->")
CONFLICT_NUDGE = re.compile(r"<!-- factory-watchdog:conflict:v1:([a-f0-9]{40}):([a-f0-9]{40}) -->\Z")
# Shelved (owner 2026-12-22): closed as not planned + `shelved`, by the owner or coordinator only; reopening revives.
SHELVED = "shelved"
STALE = {SHELVED, PARKED, "plan:posted", "decision:made", "needs:decision", "factory:plan-failed", "design:needed",
         "design:iterating", "design:approved"}
RETIRED = "<!-- factory-retired:v1 -->"


def _record(repo, number, comments):
    events = api(f"repos/{repo}/issues/{number}/events?per_page=100", paginate=True)
    changes = [event for event in events if event["event"] in {"labeled", "unlabeled"}
               and event["label"]["name"] == PARKED]
    if not changes:
        return None
    latest = max(changes, key=lambda event: (event["created_at"], event["id"]))
    if latest["event"] != "labeled" or (latest.get("actor") or {}).get("id") not in BOTS:
        return None
    marker = f"<!-- factory-parked:v1:{latest['id']} -->"
    notices = [c for c in comments if (c.get("user") or {}).get("id") in BOTS and marker in c["body"]]
    if (len(notices) != 1 or notices[0]["created_at"] != notices[0]["updated_at"] or
            notices[0]["created_at"] < latest["created_at"]):
        return None
    match = re.fullmatch(
        r"Parked: [^\n]+\nResume when: (issue #([1-9][0-9]*) is completed|"
        r"the owner answers plan comment ([1-9][0-9]*))\.\n" + re.escape(marker),
        notices[0]["body"].strip(),
    )
    if match:
        kind, target = ("issue", int(match[2])) if match[2] else ("decision", int(match[3]))
        return kind, target, latest["id"]
    return None


def condition(repo, number, comments):
    record = _record(repo, number, comments)
    return record[:2] if record else None


def decision_event(repo, number, comments, plan_id):
    record = _record(repo, number, comments)
    return record[2] if record and record[:2] == ("decision", plan_id) else None


def decision_matches(repo, number, comments, plan_id, *, event_id=None):
    current = decision_event(repo, number, comments, plan_id)
    return current is not None and (event_id is None or current == event_id)


def resume(repo, issue, allowed):
    labels = {label["name"] for label in issue["labels"]}
    if ("pull_request" in issue or issue["user"]["login"].casefold() not in allowed or
            PARKED not in labels or "factory:halt" in labels):
        return
    number = issue["number"]
    path = f"repos/{repo}/issues/{number}"
    comments = api(f"{path}/comments?per_page=100", paginate=True)
    recorded = condition(repo, number, comments)
    if not recorded:
        return
    kind, target = recorded
    if kind == "decision":
        # Only the serialized decisions controller sees both inbox and source evidence.
        return "decision"
    dependency = api(f"repos/{repo}/issues/{target}")
    if (dependency["repository_url"] != f"https://api.github.com/repos/{repo}" or
            dependency["number"] != target or "pull_request" in dependency or dependency["state"] != "closed" or
            dependency.get("state_reason") != "completed"):
        return
    live = api(path)
    live_labels = {label["name"] for label in live["labels"]}
    if (live["state"] == "open" and live["updated_at"] == issue["updated_at"] and
            PARKED in live_labels and "factory:halt" not in live_labels):
        run("api", "--method", "DELETE", f"{path}/labels/factory%3Aparked")
        return "unparked"


def resume_pr(repo, item):
    """Coordinator 2026-12-16: a repair-parked PR resumes itself when its head is green and CLEAN, or DIRTY with
    conflict budget left (pre-#305 parks: #291 parked 03:16Z while only DIRTY). Owner parks stay.
    Red and due a diagnosis (parked before #311: #296, #300, #301; or before `stop` saw the red head: #684): request it,
    stay parked; once it is ready and unanswered, unpark so repair posts its fix round."""
    labels = {label["name"] for label in item["labels"]}
    if "pull_request" not in item or PARKED not in labels or "factory:halt" in labels:
        return None
    number = item["number"]
    path = f"repos/{repo}/issues/{number}"
    changes = [e for e in api(f"{path}/events?per_page=100", paginate=True)
               if e["event"] in {"labeled", "unlabeled"} and e["label"]["name"] == PARKED]
    latest = max(changes, key=lambda e: (e["created_at"], e["id"])) if changes else None
    if not latest or latest["event"] != "labeled" or (latest.get("actor") or {}).get("id") != BOT_ID:
        return None
    comments = api(f"{path}/comments?per_page=100", paginate=True)
    parks = [m[1] for c in comments if c["user"]["id"] == BOT_ID and c["created_at"] == c["updated_at"]
             and (m := REPAIR_PARK.fullmatch(c["body"]))]
    if not parks or any(diagnose.bot(c) and HELD.search(c["body"]) for c in comments):  # A critic hold is final.
        return None
    comments = diagnose.since_restart(comments)[-1]
    pr = api(f"repos/{repo}/pulls/{number}")
    live, state = {label["name"] for label in pr["labels"]}, pr["mergeable_state"]
    # Drafts too: Copilot PRs stay drafts until admission readies them (#296 parked as a draft).
    if (pr["state"] != "open" or pr["base"]["ref"] != "main"
            or (pr["head"]["repo"] or {}).get("full_name") != repo or PARKED not in live or "factory:halt" in live):
        return None
    head = pr["head"]["sha"]
    # Any conflict marker on this head counts toward the 3 (a forged one only makes this stricter).
    spent = {m[2] for c in comments if (m := CONFLICT_NUDGE.search(c["body"] or "")) and m[1] == head}
    phase = diagnose.state(comments)
    answered = any(f"<!-- factory-diagnose-fix:v1:{head} -->" in c["body"] for c in comments)
    # #296 stayed parked 11:35-11:44Z on a green draft: REST mergeable_state was not "clean" yet. Not dirty,
    # mergeable and required CI green is enough; admission re-verifies everything before the queue.
    clean = state == "clean" or state != "dirty" and pr.get("mergeable") is True and diagnose.green(repo, head)
    # Same head as the newest park: its merge group failed (#301 looped park → unpark → queue). Wait for a push,
    # unless this head's CI went green after the park (#366 19:53Z: infra-red ci-core re-run green at 20:22Z).
    if clean and (head != parks[-1] or diagnose.green(repo, head, since=latest["created_at"])):
        why = "is green and clean"
    elif state == "dirty" and len(spent) < 3:
        why = "only conflicts with `main`; conflict repair applies"
    elif (phase == "none" or diagnose.again(comments, repo, head)) and diagnose.failures(repo, head):
        diagnose.request(repo, number, head, lambda method, rest, body: write_json(f"repos/{repo}/{rest}", method, body))
        return "diagnosing"
    elif phase == "ready" and not answered and diagnose.diagnosis(comments, head):
        why = "has a factory diagnosis; one fix round"
    else:
        print(f"#{number} stays parked: mergeable_state {state}, diagnosis {phase}.")
        return None
    run("api", "--method", "DELETE", f"{path}/labels/factory%3Aparked")
    write_json(f"{path}/comments", "POST", {"body": f"Unparked: head {head} {why}.\n\n"
                                                    f"<!-- factory-repair:unparked:v1:{head} -->"})
    return "unparked"


def resume_stalled(repo, item):
    """Coordinator 2026-12-18 (lead-time lever 2): a bot stall clears itself once the PR's head is green on CI that
    finished after the stall (a newer green head, or a green re-run). #313 and #366 waited 8.7 h and 3.0 h for a
    hand. A head the factory never judged red (no round marker, not the diagnosed head) was pushed after the stall
    and clears it at once, so its red CI gets repair again (#602 2026-12-23: c70b7ff sat stalled). Owner-applied
    holds and factory:halt stay; the next red round never re-stalls (one stall per diagnosis).
    A stall on a list fast fail cut short restarts once (coordinator 2026-12-25, #679: each round showed one failure):
    admission updates the branch, every test runs, limits count from here. Goes once no open PR stalled that way."""
    labels = {label["name"] for label in item["labels"]}
    if "pull_request" not in item or STALLED not in labels or "factory:halt" in labels:
        return None
    number = item["number"]
    path = f"repos/{repo}/issues/{number}"
    latest = {}
    for event in sorted((e for e in api(f"{path}/events?per_page=100", paginate=True)
                         if e["event"] in {"labeled", "unlabeled"} and e["label"]["name"] in HOLDS),
                        key=lambda e: (e["created_at"], e["id"])):
        latest[event["label"]["name"]] = event
    stall = latest.get(STALLED)
    if (not stall or stall["event"] != "labeled" or any(
            e["event"] == "labeled" and (e.get("actor") or {}).get("id") not in BOTS for e in latest.values())):
        return None
    pr = api(f"repos/{repo}/pulls/{number}")
    live = {label["name"] for label in pr["labels"]}
    if (pr["state"] != "open" or pr["base"]["ref"] != "main" or (pr["head"]["repo"] or {}).get("full_name") != repo
            or STALLED not in live or "factory:halt" in live):
        return None
    head = pr["head"]["sha"]
    comments = api(f"{path}/comments?per_page=100", paginate=True)
    left, at, _ = diagnose.since_restart(comments)
    judged = {m[2] for c in comments if c["user"]["id"] == BOT_ID and c["created_at"] == c["updated_at"]
              and (m := ROUND.fullmatch(c["body"])) and m[1] == str(number)}
    judged |= {ask[0]} if (ask := diagnose.requested(comments)) else set()
    if judged and head not in judged:
        why = "is new since the stall"
    elif diagnose.green(repo, head, since=stall["created_at"]):
        why = "went green after the stall"
    elif diagnose.cut(repo, head) if left is None else left == head and stall["created_at"] <= at:
        if left is None:  # Marker first: a lost label removal is made up for on the next pass; a later stall stays.
            write_json(f"{path}/comments", "POST", {"body": (
                "Restarted: CI stopped at the first failure in each round, so repair never saw the full list. The factory "
                "updates this branch, every test runs, and the repair limits start over.\n\n" + diagnose.RESTART.format(head))})
        run("api", "--method", "DELETE", f"{path}/labels/factory%3Astalled")
        return "restarted"
    else:
        return None
    run("api", "--method", "DELETE", f"{path}/labels/factory%3Astalled")
    write_json(f"{path}/comments", "POST", {"body": f"Unstalled: head {head[:7]} {why}."})
    return "unstalled"


def retired(body):
    """Earlier bot comment, collapsed; its plan header and markers no longer match any factory reader."""
    old = body.replace("<!--", "<!-- retired").replace("Factory plan (v1)", "Factory plan (retired)")[:60000]
    return ("Retired: this idea was shelved and reopened, so the factory plans it again from scratch.\n\n"
            f"<details><summary>Earlier factory comment</summary>\n\n{old}\n\n</details>\n\n{RETIRED}")


def unassign(repo, issue, events):
    """Drop the assignees of the shelved attempt: Copilot, and the owner when the factory added him with it. Planning
    skips assigned ideas (#596 waited from 21:04Z to 22:53Z on 2026-12-24). A person assigned separately stays."""
    def at(e):
        return datetime.fromisoformat(e["created_at"].replace("Z", "+00:00"))
    given = {}
    for e in sorted((e for e in events if e.get("event") == "assigned" and e.get("assignee")), key=at):
        given[e["assignee"]["id"]] = at(e)
    start = given.get(COPILOT_ID)
    ours = [u["login"] for u in issue.get("assignees") or [] if u["id"] == COPILOT_ID or is_owner(u) and start
            and u["id"] in given and abs(given[u["id"]] - start) <= timedelta(minutes=1)]
    if not ours:
        return
    n = issue["number"]
    left = json.loads(write_json(f"repos/{repo}/issues/{n}/assignees", "DELETE", {"assignees": ours}) or "{}")
    if stuck := sorted({u["login"] for u in left.get("assignees") or []} & set(ours)):
        write_json(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (
            f"Planning waits: the factory couldn't unassign {', '.join(stuck)} from this reopened idea, and it only plans "
            "unassigned ideas.")})


def revive(repo, issue, allowed):
    """Open `shelved` idea an allowlisted login reopened: retire every earlier bot comment (plan, cards, receipts,
    retry and park markers), drop stale labels, `shelved` last. Recovery then plans it fresh. Idempotent."""
    n = issue["number"]
    if "pull_request" in issue or issue["state"] != "open" or SHELVED not in {x["name"] for x in issue["labels"]}:
        return
    events = api(f"repos/{repo}/issues/{n}/events?per_page=100", paginate=True)
    reopened = [e for e in events if e.get("event") == "reopened"]
    actor = (max(reopened, key=lambda e: (e["created_at"], e["id"])).get("actor") or {}).get("login", "") if reopened else ""
    if actor.casefold() not in allowed:
        print(f"::warning::#{n} is open and shelved, not reopened by an allowlisted login; left shelved.")
        return
    for c in api(f"repos/{repo}/issues/{n}/comments?per_page=100", paginate=True):
        if (c.get("user") or {}).get("id") == BOT_ID and RETIRED not in c["body"]:
            write_json(f"repos/{repo}/issues/comments/{int(c['id'])}", "PATCH", {"body": retired(c["body"])})
    unassign(repo, issue, events)
    have = {x["name"] for x in issue["labels"]} & STALE
    for name in [*sorted(have - {SHELVED}), SHELVED]:
        run("api", "--method", "DELETE", f"repos/{repo}/issues/{n}/labels/{name.replace(':', '%3A')}", allowed=(0, 1))
