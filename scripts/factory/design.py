"""Designer rounds (owner 2026-12-21, ADR 0020). Conversation lives on the idea; the factory judge picks.

`design:needed` idea → one bot task issue `factory:design` (native blocker of the idea) → relay assigns Copilot with
the `designer` model. Each round the designer pushes `docs/design/mockups/<topic>/r<K>/` (HTML, PNGs, round.json) to
its docs PR; round 1 has 3 variants. Session over → this job posts the round on the idea (no mention) and dispatches
the factory judge (build-critic workflow, design mode; owner 2026-12-22). Verified pick → receipt, finalize request.
Owner-only call (new visual direction, reversal) → one ask on the idea with `needs:decision`. No usable pick → the
designer's `recommend` (coordinator 2026-12-24). `design:owner` on the idea: no judge, no recommendation taken, every
round is the owner's question (owner 2026-12-29).
Owner comments on the idea always win: `approved 2` or owner-added `design:approved` → receipt, finalize; anything
else → relay `@copilot` feedback on the PR, even over a factory pick while the PR is open. Admission holds the PR
until the finalize request; merge closes the task, the idea unblocks, planner runs.

No secret here. Owner-identity writes (assign Copilot, `@copilot`) leave as `actions` for the checkout-free
design-relay job, which re-reads its inputs before writing.
"""

import base64
import html
import json
import os
import re
import secrets
import shutil
import subprocess
import sys
from datetime import datetime, timedelta, timezone
from pathlib import Path

from scripts.ci_flow import working
from scripts.factory.owner_identity import answer_text, is_owner, owner_login
from scripts.factory.planner import admitted_issue
from scripts.factory.watchdog import BOT_ID, COPILOT_ID, FIXES, api, run, write_json


NEEDED, ITERATING, APPROVED, TASK = "design:needed", "design:iterating", "design:approved", "factory:design"
HOLD = {NEEDED, ITERATING}
OWNER = "design:owner"  # The owner picks every round of this idea (owner 2026-12-29, from chat).
STOPS = {"factory:halt", "factory:parked", "factory:rejected", "factory:blocked", "blocked", "shelved"}
# Open design tasks at once; more `design:needed` ideas wait, oldest first.
OPEN_MAX = 2
# Owner 2026-12-22: round 1 draws 3 clearly different variants; later rounds refine the pick (1 to 3).
FIRST, VARIANTS_MAX, IMAGES_MAX, TEXT_MAX, MANIFEST_MAX, FEEDBACK_MAX = 3, 3, 4, 400, 16384, 10
ASK = "needs:decision"
MANIFEST = re.compile(r"docs/design/mockups/([a-z0-9]+(?:-[a-z0-9]+)*)/r([1-9]\d?)/round\.json")
IMAGE = re.compile(r"[a-z0-9][a-z0-9-]{0,63}\.png")
# Plain single-line text only: no mentions, links, HTML or code (posted by the bot where the owner reads).
UNSAFE = re.compile(r"[@<>\[\]`\r\n]|://")
# Never inferred: the whole comment is one of these, optionally with the variant number.
APPROVE = re.compile(r"(?:approved?|this is good|looks good|lgtm|go|ship it)"
                     r"(?:[\s,:]+(?:variant|option|number|no\.?|v|#)?\s*([1-9]))?[\s.!]*", re.I)
TASK_MARK = re.compile(r"<!-- factory-design:v1:([1-9]\d*) -->\Z")
ROUND_MARK = re.compile(r"<!-- factory-design-round:v1:([1-9]\d*):([1-9]\d*):([1-9]\d*):([a-f0-9]{40}):([1-9]) -->\Z")
# Controller's own PR ↔ task binding: survives any later PR body edit (the body is Copilot's to rewrite).
BIND = re.compile(r"<!-- factory-design-pr:v1:([1-9]\d*):([1-9]\d*) -->\Z")
# Source: c<owner comment>, l<owner label event>, j<verified factory judge pick on the PR>, d<round comment whose
# designer recommendation the factory took after the judge gave no usable pick (coordinator 2026-12-24)>.
APPROVED_MARK = re.compile(r"<!-- factory-design-approved:v1:([1-9]\d*):([1-9]\d*):([1-9]):([cljd][1-9]\d*) -->\Z")
# Factory judge (owner 2026-12-22): the build-critic workflow in design mode, a different model family from the
# designer. Request marker on the PR first; the route job verifies the pick or deletes it and marks the head failed.
REVIEW = "actions/workflows/factory-review.lock.yml"
JUDGE = "<!-- factory-design-judge:v1:{} -->"
JUDGE_FAILED = "<!-- factory-design-judge-failed:v1:{} -->"
JUDGE_WAIT = timedelta(minutes=30)
PICK = re.compile(r"Factory design pick \(v1\) ([a-f0-9]{40})\n+Pick: ([1-9])\n+Owner: (no|new direction|reversal)\n+"
                  r"Why: ([^\n]+)")
OWNER_ASK = "<!-- factory-design-ask:v1:{}:{} -->"
PROMISE = "The factory picks one against the approved design direction and posts its pick here. To choose yourself"
# Approved direction the judge reads from main: Bands supersede Pebble and older addenda (flat addendum, #566).
DIRECTION = "docs/design/flat-addendum.md"
PNG_MAX = 8 << 20
CODES = ("bad_json", "bad_keys", "bad_round", "bad_text", "bad_variants", "bad_images", "missing_image", "two_topics",
         "bad_baseline", "bad_recommend")
# Real app chrome (owner 2026-12-21, #528): rounds name the main CI screenshots they were drawn on (scripts/design).
BASELINE_KEYS = {"run", "sha", "created_at", "images"}


class Invalid(ValueError):
    pass


def labels(item):
    return {label["name"] for label in item["labels"]}


def bot(c):
    return (c.get("user") or {}).get("id") == BOT_ID


def immutable(c):
    return isinstance(c.get("created_at"), str) and c["created_at"] == c.get("updated_at")


def comments(repo, number):
    rows = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    if any(c.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{number}" for c in rows):
        raise ValueError("misbound comment")
    return rows


def task_idea(task):
    """Idea number a verified bot task issue works for, else None."""
    match = TASK_MARK.search(task.get("body") or "")
    if (task.get("user") or {}).get("id") != BOT_ID or TASK not in labels(task) or "pull_request" in task or not match:
        return None
    return int(match[1])


def task_body(n, first=()):
    ahead = (f"Lands before #{n}, in this order: {', '.join(f'#{i}' for i in first)}. Draw the app as it will be then: read "
             "their factory plans and merged designs.\n\n") if first else ""
    return (f"Designer task for #{n}. The conversation happens on #{n}; this issue only carries the Copilot session.\n\n{ahead}"
            "Follow `docs/design/designer.md`. Docs only: HTML sources, rendered PNGs and `round.json` per round "
            f"under `docs/design/mockups/<topic>/r<N>/`, plus a draft addendum. The PR body closes this issue only.\n\n"
            f"<!-- factory-design:v1:{n} -->")


def text(value):
    if not isinstance(value, str) or not value.strip() or len(value) > TEXT_MAX or UNSAFE.search(value):
        raise Invalid("bad_text")
    return " ".join(value.split())


def manifest(raw, k, folder, present):
    """Validated round: {"changes", "variants": [(title, [paths])], "recommend": (variant, why)}. `present` = PR
    files at head."""
    if len(raw) > MANIFEST_MAX:
        raise Invalid("bad_json")
    try:
        data = json.loads(raw)
    except ValueError:
        raise Invalid("bad_json") from None
    if not isinstance(data, dict) or set(data) != {"round", "changes", "variants", "baseline", "recommend"}:
        raise Invalid("bad_keys")
    source = data["baseline"]
    if source != "unavailable" and not (
            isinstance(source, dict) and {"run", "sha"} <= set(source) <= BASELINE_KEYS
            and type(source["run"]) is int and source["run"] > 0
            and isinstance(source["sha"], str) and re.fullmatch(r"[a-f0-9]{40}", source["sha"])):
        raise Invalid("bad_baseline")
    if data["round"] != k or type(data["round"]) is not int:
        raise Invalid("bad_round")
    variants = data["variants"]
    if not isinstance(variants, list) or not 1 <= len(variants) <= VARIANTS_MAX or k == 1 and len(variants) != FIRST:
        raise Invalid("bad_variants")
    out = []
    for v in variants:
        if not isinstance(v, dict) or set(v) != {"title", "images"}:
            raise Invalid("bad_keys")
        images = v["images"]
        if (not isinstance(images, list) or not 1 <= len(images) <= IMAGES_MAX
                or not all(isinstance(i, str) and IMAGE.fullmatch(i) for i in images) or len(set(images)) != len(images)):
            raise Invalid("bad_images")
        paths = [f"{folder}/{i}" for i in images]
        if not set(paths) <= present:
            raise Invalid("missing_image")
        out.append((text(v["title"]), paths))
    pick = data["recommend"]
    if (not isinstance(pick, dict) or set(pick) != {"variant", "why"} or type(pick["variant"]) is not int
            or not 1 <= pick["variant"] <= len(out)):
        raise Invalid("bad_recommend")
    return {"changes": text(data["changes"]), "variants": out, "recommend": (pick["variant"], text(pick["why"])),
            "baseline": None if source == "unavailable" else (source["run"], source["sha"])}


def baseline_line(repo, found):
    """Where the round's real app chrome came from; Invalid("bad_baseline") unless it is a green main CI run."""
    if found["baseline"] is None:
        return "Not drawn on real app screens: none were available this round."
    run_id, head = found["baseline"]
    run = api(f"repos/{repo}/actions/runs/{run_id}")
    if (run.get("head_branch") != "main" or run.get("path") != ".github/workflows/ci.yml"
            or run.get("conclusion") != "success" or run.get("head_sha") != head):
        raise Invalid("bad_baseline")
    line = f"Drawn on the real app from main {head[:7]} ({run['created_at'][:10]})."
    newer = [a["workflow_run"]["id"] for a in api(f"repos/{repo}/actions/artifacts?name=quick-log-screenshots&per_page=20")
             ["artifacts"] if not a["expired"] and (a.get("workflow_run") or {}).get("head_branch") == "main"]
    if newer and max(newer) > run_id:
        line += " The app's screens changed since; the next round redraws on the newest ones."
    return line


def round_body(repo, n, k, pr, sha, found):
    raw = f"https://raw.githubusercontent.com/{repo}/{sha}/"
    parts = [f"Design round {k} is ready. What changed: {found['changes']}", "", baseline_line(repo, found), ""]
    for i, (title, paths) in enumerate(found["variants"], 1):
        parts += [f"**{i}. {title}**", " ".join(f'<img src="{raw}{p}" width="180" alt="Variant {i}, image {j}">'
                                               for j, p in enumerate(paths, 1)), ""]
    count = len(found["variants"])
    parts += [f"Designer recommends variant {found['recommend'][0]}: {found['recommend'][1]}", ""]
    mine = "reply `approved`" if count == 1 else "reply `approved 2` with its number"
    parts += [f"{PROMISE}, {mine}; to ask for changes, reply in your own words. Sources: #{pr}.", "",
              f"<!-- factory-design-round:v1:{n}:{k}:{pr}:{sha}:{count} -->"]
    return "\n".join(parts)


def question(body, n, k):
    """A round's text as the owner's question (`design:owner`): variants in columns, light above dark."""
    shown = re.findall(r"\*\*([1-9]\. .+)\*\*\n(<img .+)\n", body)
    rows = [title.replace("|", "/") for title, _ in shown], ["---"] * len(shown), [i.replace("> <", "><br><") for _, i in shown]
    table = "\n".join(f"| {' | '.join(row)} |" for row in rows)
    start, end = body.index("**1. "), body.index("\nDesigner recommends ")
    body = (body[:start] + table + "\n" + body[end:]).replace(PROMISE, "The factory picks nothing here. To choose")
    return OWNER_ASK.format(n, k) + "\n" + body.replace(" is ready.", " needs your pick.", 1)


def rounds(entries, n):
    """[(k, pr, sha, variants, comment)] the controller posted on idea n, oldest first."""
    found = []
    for c in entries:
        match = bot(c) and immutable(c) and ROUND_MARK.search(c["body"])
        if match and int(match[1]) == n:
            found.append((int(match[2]), int(match[3]), match[4], int(match[5]), c))
    return sorted(found, key=lambda r: (r[0], r[4]["id"]))


def receipts(entries, n):
    """Controller approval receipts on idea n as [(comment id, k, variant, source)], oldest first."""
    found = [(c["id"], APPROVED_MARK.search(c["body"])) for c in entries if bot(c) and immutable(c)]
    return sorted((cid, int(m[2]), int(m[3]), m[4]) for cid, m in found if m and int(m[1]) == n)


def approval(entries, n):
    """Latest approval receipt on idea n as (k, variant, source), else None."""
    found = receipts(entries, n)
    return found[-1][1:] if found else None


def void(idea, done):
    """A factory pick on an idea whose designs the owner picks doesn't count."""
    return bool(done) and done[2][0] in "jd" and OWNER in labels(idea)


def approved_mockups(repo, n):
    """Final main paths of every image in the variant the owner approved on idea n (receipt → round → manifest at the
    round's head), else []. The planner must map each to a PR screenshot (coordinator 2026-12-21: #541 drifted)."""
    entries = comments(repo, n)
    done = approval(entries, n)
    if not done:
        return []
    k, variant, _ = done
    heads = [(pr, sha) for k_, pr, sha, _, _ in rounds(entries, n) if k_ == k]
    if not heads:
        raise ValueError("approved round not found")
    _, sha = heads[-1]
    tree = api(f"repos/{repo}/git/trees/{sha}?recursive=1")
    found = [e["path"] for e in tree["tree"] if (m := MANIFEST.fullmatch(e["path"])) and int(m[2]) == k]
    if len(found) != 1 or tree.get("truncated"):
        raise ValueError("approved round manifest not found")
    blob = api(f"repos/{repo}/contents/{found[0]}?ref={sha}")
    data = json.loads(base64.b64decode(blob["content"]))
    images = data["variants"][variant - 1]["images"]
    if not images or not all(isinstance(i, str) and IMAGE.fullmatch(i) for i in images):
        raise ValueError("approved images unreadable")
    topic = MANIFEST.fullmatch(found[0])[1]
    return sorted(f"docs/design/mockups/{topic}/{i}" for i in images)


def mockups_text(repo, n, labelled):
    """Planner input: what `design_shots` must cover for this idea."""
    if not labelled:
        return "No approved design: omit `design_shots`."
    try:
        required = approved_mockups(repo, n)
    except (KeyError, IndexError, TypeError, ValueError, OSError, RuntimeError):
        return "This idea has an approved design, but the factory could not read its mockups this run."
    listed = "\n".join(f"- `{p}`" for p in required) or "- none recorded: use the merged addendum's mockups"
    return f"This idea has an approved design. `design_shots` must map at least these mockups:\n{listed}"


def approve_text(body):
    """(True, variant or None) for an exact approval, else (False, None)."""
    match = APPROVE.fullmatch(answer_text(body))
    return (True, int(match[1]) if match[1] else None) if match else (False, None)


def marked(entries, mark):
    return any(mark in c["body"] for c in entries if bot(c) or is_owner(c.get("user") or {}))


def binding(entries):
    """(task, idea) the controller bound this PR to, None if unbound, "ambiguous" if bound twice differently."""
    found = {(int(m[1]), int(m[2])) for c in entries if bot(c) and immutable(c) and (m := BIND.search(c["body"]))}
    return found.pop() if len(found) == 1 else "ambiguous" if found else None


def copilot(item):
    """Copilot coding agent's work: Copilot authored, or the owner PAT started it (owner author, Copilot assigned; #534)."""
    return ((item.get("user") or {}).get("id") == COPILOT_ID
            or any((a or {}).get("id") == COPILOT_ID for a in item.get("assignees") or []))


def copilot_pr(p, repo):
    head = p.get("head") or {}
    return copilot(p) and head.get("ref", "").startswith("copilot/") and \
        (head.get("repo") or {}).get("full_name", "").lower() == repo.lower()


def task_refs(timeline, repo):
    """Copilot PRs that referenced the task when opened. Timeline events are GitHub's and immutable; PR bodies aren't."""
    found = set()
    for e in timeline:
        src = (e.get("source") or {}).get("issue") or {}
        if (e.get("event") in ("cross-referenced", "connected") and "pull_request" in src
                and copilot(src)
                and (src.get("repository") or {}).get("full_name", "").lower() == repo.lower()):
            found.add(src["number"])
    return found


def task_pull(repo, task, n, pulls):
    """(PR, bound) for the one open Copilot PR of this task: bound to it, referenced by it, or closing exactly it."""
    refs = task_refs(api(f"repos/{repo}/issues/{task['number']}/timeline?per_page=100", paginate=True), repo)
    found = []
    for p in pulls:
        if not copilot_pr(p, repo) or p["base"]["ref"] != "main":
            continue
        targets = {int(m) for m in FIXES.findall(p.get("body") or "")}
        mine = p["number"] in refs or targets == {task["number"]}
        if not mine and TASK not in labels(p):
            continue
        bound = binding(comments(repo, p["number"]))
        if bound == (task["number"], n) or bound is None and mine:
            found.append((p, bound is not None))
    return found[0] if len(found) == 1 else (None, None)


def files(repo, pr):
    return api(f"repos/{repo}/pulls/{pr}/files?per_page=100", paginate=True)


def round_paths(repo, pr):
    """(present paths, {k: round.json path}) at the PR's head."""
    present = {f["filename"] for f in files(repo, pr) if f["status"] != "removed"}
    found = [(m[1], int(m[2]), f) for f in present if (m := MANIFEST.fullmatch(f))]
    if len({topic for topic, *_ in found}) > 1:
        raise Invalid("two_topics")
    return present, {k: path for _, k, path in found}


def latest_round(repo, pr, sha, k=None):
    """(k, folder, manifest text, present paths) of round k (default: the newest in the PR) at `sha`, else None."""
    present, paths = round_paths(repo, pr)
    k = max(paths, default=None) if k is None else k
    if k not in paths:
        return None
    path = paths[k]
    blob = api(f"repos/{repo}/contents/{path}?ref={sha}")
    if blob.get("encoding") != "base64" or blob.get("path") != path:
        raise Invalid("bad_json")
    return k, path.rsplit("/", 1)[0], base64.b64decode(blob["content"]).decode("utf-8", "replace"), present


def set_labels(repo, n, have, add=(), drop=()):
    for name in drop:
        if name in have:
            api_delete(f"repos/{repo}/issues/{n}/labels/{name.replace(':', '%3A')}")
    if set(add) - have:
        write_json(f"repos/{repo}/issues/{n}/labels", "POST", {"labels": sorted(set(add) - have)})


def api_delete(path):
    run("api", "--method", "DELETE", path, allowed=(0, 1))  # Already gone is fine.


def post(repo, n, body):
    write_json(f"repos/{repo}/issues/{n}/comments", "POST", {"body": body})


def owner_approved_label(repo, n, since):
    """Id of the newest `design:approved` labelled event the owner made after `since`, else None."""
    events = api(f"repos/{repo}/issues/{n}/timeline?per_page=100", paginate=True)
    rows = [e for e in events if e.get("event") == "labeled" and (e.get("label") or {}).get("name") == APPROVED]
    if not rows:
        return None
    last = max(rows, key=lambda e: (e["created_at"], e["id"]))
    return last["id"] if is_owner(last.get("actor") or {}) and last["created_at"] > since else None


def converse(repo, idea, task, pr, entries, actions):
    """Owner comments after the latest round: approval receipt + finalize, or relay feedback. The owner always wins:
    feedback after a factory pick (j or d receipt) on the open PR reopens rounds."""
    n = idea["number"]
    posted = rounds(entries, n)
    if not posted:
        return
    k, _, _, count, round_comment = posted[-1]
    done = approval(entries, n)
    floor, sent = max(((int(m[1]), c["created_at"]) for c in comments(repo, pr["number"]) if is_owner(c.get("user") or {})
                       for m in re.finditer(rf"<!-- factory-design-feedback:v1:{n}:([1-9]\d*) -->", c["body"])), default=(0, ""))
    current = (done and done[0] == k and APPROVED in labels(idea) and receipts(entries, n)[-1][0] > floor
               and not void(idea, done))
    if current and done[2][0] not in "jd":
        return final(repo, n, pr, done, actions)
    redraw = floor > round_comment["id"] and not marked((c for c in entries if bot(c) and c["id"] > floor), OWNER_ASK.format(n, k))
    first = f"You asked for a change after round {k}, so round {k + 1} comes first.\n\n<!-- factory-design-note:v1:"
    sources = {source for *_, source in receipts(entries, n)}
    feedback = []
    for c in sorted(entries, key=lambda c: c["id"]):
        if (not is_owner(c.get("user") or {}) or c["id"] <= floor or c["created_at"] < task["created_at"]):
            continue
        ok, variant = approve_text(c["body"])
        if not ok:
            feedback.append(c["id"])
            continue
        if (c["id"] <= round_comment["id"] or f"c{c['id']}" in sources
                or marked(entries, f"<!-- factory-design-note:v1:{c['id']} -->")):
            continue
        if redraw or feedback and feedback[-1] > round_comment["id"]:
            post(repo, n, f"{first}{c['id']} -->")
            continue
        if variant is None and count == 1:
            variant = 1
        if current and variant == done[1]:
            continue  # Agrees with the factory pick already finalizing.
        if variant is None or variant > count:
            which = "reply `approved` again" if count == 1 else f"reply `approved 2` with a number from 1 to {count}"
            post(repo, n, f"Which one did you mean? Round {k} is the latest; {which}.\n\n"
                          f"<!-- factory-design-note:v1:{c['id']} -->")
            continue
        return finish(repo, idea, pr, k, variant, f"c{c['id']}", actions)
    label = APPROVED in labels(idea) and owner_approved_label(repo, n, round_comment["created_at"])
    if label and f"l{label}" not in sources:
        if redraw or feedback and feedback[-1] > round_comment["id"]:
            set_labels(repo, n, labels(idea), add=[ITERATING], drop=[APPROVED])
            post(repo, n, f"{first}l{label} -->")
        elif count == 1:
            return finish(repo, idea, pr, k, 1, f"l{label}", actions)
        elif not marked(entries, f"<!-- factory-design-note:v1:l{label} -->"):
            post(repo, n, f"Which variant should I keep? Reply `approved 2` with a number from 1 to {count}.\n\n"
                          f"<!-- factory-design-note:v1:l{label} -->")
    if feedback:
        # The owner answered: an open ask ends; a factory pick gives way and the designer renders the next round.
        set_labels(repo, n, labels(idea), add=[ITERATING], drop=[ASK, APPROVED] if current else [ASK])
        actions.append({"kind": "feedback", "pr": pr["number"], "idea": n, "round": k,
                        "comments": feedback[-FEEDBACK_MAX:]})
    elif redraw and now() - stamp(sent) >= JUDGE_WAIT and not working(
            api(f"repos/{repo}/issues/{pr['number']}/timeline?per_page=100", paginate=True)):
        set_labels(repo, n, labels(idea), add=[ASK])
        post(repo, n, f"Round {k + 1} hasn't arrived. Repeat your request or approve round {k} again.\n\n{OWNER_ASK.format(n, k)}")
    elif current:
        final(repo, n, pr, done, actions)


def final(repo, n, pr, done, actions):
    """Finalize request for this exact receipt, once (a later owner pick gets its own)."""
    k, variant, source = done
    if not marked(comments(repo, pr["number"]), f"<!-- factory-design-final:v1:{n}:{k}:{variant}:{source} -->"):
        actions.append({"kind": "final", "pr": pr["number"], "idea": n, "round": k, "variant": variant,
                        "source": source})


def finish(repo, idea, pr, k, variant, source, actions, why=None):
    n = idea["number"]
    # Labels first: a lost receipt write retries next wake; a receipt without the label would never finalize.
    set_labels(repo, n, labels(idea), add=[APPROVED], drop=[NEEDED, ITERATING, ASK])
    head = (f"Factory pick: round {k}, variant {variant}. {why}" if source[0] in "jd"
            else f"Approved: round {k}, variant {variant}.")
    tail = " Reply here before it merges to change it." if source[0] in "jd" else ""
    post(repo, n, f"{head} The designer is finalizing #{pr['number']}; planning starts after it merges.{tail}\n\n"
                  f"<!-- factory-design-approved:v1:{n}:{k}:{variant}:{source} -->")
    actions.append({"kind": "final", "pr": pr["number"], "idea": n, "round": k, "variant": variant, "source": source})


def pick(c, sha):
    """(comment id, variant, owner call, why) for a well-formed factory judge pick on round head `sha`, else None."""
    # The judge may copy the fence around the format it was shown (#656: a good pick was thrown away).
    m = bot(c) and immutable(c) and PICK.match(re.sub(r"\A```(?:text)?\n(.*?)\n```", r"\1", c.get("body") or "", flags=re.S))
    if not m or m[1] != sha:
        return None
    why = " ".join(re.sub(r"[`*_]", "", m[4]).split())
    if not why or len(why) > TEXT_MAX or UNSAFE.search(why):
        return None
    return c["id"], int(m[2]), m[3], why if why[-1] in ".!?" else why + "."


def request(repo, number, sha):
    """Marker first: a lost dispatch still starts the JUDGE_WAIT clock."""
    post(repo, number, JUDGE.format(sha))
    write_json(f"repos/{repo}/{REVIEW}/dispatches", "POST", {"ref": "main", "inputs": {
        "pr_number": str(number), "head_sha": sha, "mode": "design", "aw_context": json.dumps({
            "item_type": "pull_request", "event_type": "pull_request", "item_number": str(number), "repo": repo,
            "actor": owner_login(), "trigger_label": "factory-design-judge"})}})


def now():
    return datetime.now(timezone.utc)


def stamp(text):
    return datetime.fromisoformat(text.replace("Z", "+00:00"))


CALLS = {"new direction": "it sets a new visual direction", "reversal": "it reverses an approved design"}


def judge(repo, idea, pr, entries, actions):
    """Factory pick for the newest round unless the owner spoke on it (owner 2026-12-22). Clean pick → receipt and
    finalize, no mention. Judge says new direction or reversal → one ask on the idea, `needs:decision`. A failed or
    late run, or a pick outside the round → the designer's recommendation (coordinator 2026-12-24: a failed pick is
    not the owner's question); a missing or broken one → one ask. `design:owner` → his question, whatever was picked."""
    n, his = idea["number"], OWNER in labels(idea)
    posted = rounds(entries, n)
    if not posted or APPROVED in labels(idea):
        return
    k, number, sha, count, round_comment = posted[-1]
    asked_him = marked(entries, OWNER_ASK.format(n, k))
    if (number != pr["number"] or any(r[1] == k and not void(idea, r[1:]) for r in receipts(entries, n))
            or asked_him and not his
            or any(is_owner(c.get("user") or {}) and c["id"] > round_comment["id"] for c in entries)):
        return
    if max(round_paths(repo, number)[1], default=0) > k:
        return  # A newer round waits to be posted; it gets its own judge.
    if his:
        set_labels(repo, n, labels(idea), add=[ASK])
        if not asked_him:
            post(repo, n, ROUND_MARK.sub("", question(round_comment["body"], n, k)).rstrip())
        return
    pr_entries = comments(repo, number)
    asked = [c for c in pr_entries if bot(c) and immutable(c) and c["body"] == JUDGE.format(sha)]
    if not asked:
        return request(repo, number, sha)

    def ask(reason):
        which = "reply `approved`" if count == 1 else "reply `approved 2` with its number"
        set_labels(repo, n, labels(idea), add=[ASK])
        post(repo, n, f"Design round {k} needs your pick: {reason} To choose, {which}; to ask for "
                      f"changes, reply in your own words.\n\n{OWNER_ASK.format(n, k)}")

    found = [p for c in pr_entries if (p := pick(c, sha))]
    if found:
        cid, variant, call, why = found[-1]
        if call == "no" and variant <= count:
            return finish(repo, idea, pr, k, variant, f"j{cid}", actions, why)
        if call in CALLS:
            return ask(f"{CALLS[call]}. {why}")
    elif not (any(bot(c) and immutable(c) and c["body"] == JUDGE_FAILED.format(sha) for c in pr_entries)
              or now() - stamp(asked[0]["created_at"]) > JUDGE_WAIT):
        return
    try:
        _, folder, raw, present = latest_round(repo, number, sha, k)
        variant, why = manifest(raw, k, folder, present)["recommend"]
    except (Invalid, TypeError):  # Round gone, or from before round.json carried a recommendation.
        return ask("the factory judge gave no usable pick.")
    finish(repo, idea, pr, k, variant, f"d{round_comment['id']}", actions,
           f"The judge gave no usable pick, so this is the designer's recommendation: {why}")


def png(repo, path, sha):
    out = subprocess.run(["gh", "api", "-H", "Accept: application/vnd.github.raw", f"repos/{repo}/contents/{path}?ref={sha}"],
                         capture_output=True, check=True, timeout=120).stdout
    if len(out) > PNG_MAX or not out.startswith(b"\x89PNG\r\n\x1a\n"):
        raise Invalid("bad_images")
    return out


SHEET_PIXELS = 1_250_000


def sheet(variants, images, out, root):
    """One `round.png` of every variant, ≤ SHEET_PIXELS: run 51500100190 sent six 920x2000 PNGs and the judge's
    requests dropped five as oversized; one ~300 KB image always got through."""
    sys.path.insert(0, str(root / "scripts/design"))
    import render

    work = out / ".round"
    work.mkdir(exist_ok=True)
    for name, data in images.items():
        (work / name.replace("/", "_")).write_bytes(data)
    width, height = render.png_size(work / variants[0][1][0].replace("/", "_"))
    cols, rows, gap, caption = len(variants), max(len(paths) for _, paths in variants), 10, 30
    h = 1000
    while h > 100 and (cols * h * width // height + gap * (cols + 1)) * (rows * (h + gap) + caption + gap) > SHEET_PIXELS:
        h -= 20
    w = h * width // height
    cells = [f'<div style="height:{caption}px;overflow:hidden;white-space:nowrap;text-overflow:ellipsis">'
             f'{i}. {html.escape(title)}</div>' for i, (title, _) in enumerate(variants, 1)]
    for j in range(rows):
        cells += [f'<img src="{paths[j].replace("/", "_")}" style="width:{w}px;height:{h}px;object-fit:contain">'
                  if j < len(paths) else "<div></div>" for _, paths in variants]
    page = work / "round.html"
    page.write_text(f'<!doctype html><html><body style="margin:0;background:#777;color:#fff;font:600 20px sans-serif">'
                    f'<div style="display:grid;grid-template-columns:repeat({cols},{w}px);gap:{gap}px;padding:{gap}px">'
                    + "".join(cells) + "</div></body></html>", encoding="utf-8")
    size = (cols * w + gap * (cols + 1), caption + gap * 2 + rows * (h + gap))
    shutil.move(str(render.render(page, size, render.browser(), True, scale=1)), out / "round.png")
    shutil.rmtree(work, ignore_errors=True)


def judge_context(repo, number, head, out, shown, root):
    """Judge input for a bound design PR whose round at `head` is posted: prompt text; variant PNGs written to `out`
    (`shown` = the folder the agent opens). Idea, owner comments and round text are data for the judge."""
    bound = binding(comments(repo, number))
    if not isinstance(bound, tuple):
        raise ValueError("unbound design PR")
    n = bound[1]
    idea, entries = api(f"repos/{repo}/issues/{n}"), comments(repo, n)
    posted = [r for r in rounds(entries, n) if r[1] == number and r[2] == head]
    _, paths = round_paths(repo, number)
    if not posted or max(paths, default=0) != posted[-1][0]:
        raise ValueError("round not posted at this head")
    found = latest_round(repo, number, head, posted[-1][0])
    if not found:
        raise ValueError("round not posted at this head")
    k, folder, raw, present = found
    data = manifest(raw, k, folder, present)
    sheet(data["variants"], {p: png(repo, p, head) for _, paths in data["variants"] for p in paths}, out, root)
    variants = [f"{i}. {title}" for i, (title, _) in enumerate(data["variants"], 1)]
    variants.append(f"All on one sheet, a column per variant, its images top to bottom: open `{shown}/round.png`")
    owner = [c["body"][:1500] for c in entries if is_owner(c.get("user") or {})][-10:]
    others = []
    for path in sorted((root / "docs/design").glob("*-addendum.md")):
        if path.name != Path(DIRECTION).name:
            lines = [line for line in path.read_text(encoding="utf-8").splitlines() if line.strip()][:2]
            others.append(f"- {path.name}: " + " ".join(lines)[:300])
    return (f"Head SHA: {head}\n\nIdea #{n}: {idea['title']}\n\n{(idea.get('body') or '')[:6000]}\n\n"
            "The owner's comments on the idea, oldest first:\n\n" + ("\n\n---\n\n".join(owner) or "none") + "\n\n"
            f"Approved design direction (`{DIRECTION}`; it supersedes Pebble and older addenda):\n\n"
            f"{(root / DIRECTION).read_text(encoding='utf-8')[:12000]}\n\n"
            "Other approved addenda (title and approval line):\n" + "\n".join(others) + "\n\n"
            f"Design round {k}. What changed: {data['changes']}\n\nVariants:\n" + "\n".join(variants))


def verify_pick(repo, number, head, comment_id):
    """Route job: keep a well-formed pick; else delete it and mark the head failed (the design job then takes the
    designer's recommendation)."""
    if re.fullmatch(r"[1-9]\d*", comment_id or ""):
        path = f"repos/{repo}/issues/comments/{comment_id}"
        c = api(path)
        if c.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{number}" or not bot(c):
            raise ValueError("Unverified pick comment")
        if pick(c, head):
            return 0
        run("api", "--method", "DELETE", path)
    post(repo, number, JUDGE_FAILED.format(head))
    print("Factory judge gave no usable pick; the design job takes the designer's recommendation.", file=sys.stderr)
    return 1


def publish(repo, idea, pr, entries, actions):
    """Post the PR's newest round on the idea once its session ended; or ask for a manifest fix once per head."""
    n, sha = idea["number"], pr["head"]["sha"]
    if not re.fullmatch(r"[a-f0-9]{40}", sha) or working(api(f"repos/{repo}/issues/{pr['number']}/timeline?per_page=100",
                                                              paginate=True)):
        return
    try:
        found = latest_round(repo, pr["number"], sha)
        if not found:
            return
        k, folder, raw, present = found
        if k <= max((r[0] for r in rounds(entries, n)), default=0):
            return
        body = round_body(repo, n, k, pr["number"], sha, manifest(raw, k, folder, present))
        if OWNER in labels(idea):
            body = question(body, n, k)
    except Invalid as error:
        if not marked(comments(repo, pr["number"]), f"<!-- factory-design-fix:v1:{pr['number']}:{sha} -->"):
            actions.append({"kind": "fix", "pr": pr["number"], "sha": sha, "code": str(error)})
        return
    post(repo, n, body)
    set_labels(repo, n, labels(idea), add=[ITERATING], drop=[NEEDED, APPROVED])


COLORS = {NEEDED: "d4c5f9", ITERATING: "c5def5", APPROVED: "0e8a16", OWNER: "e11d21", TASK: "5319e7"}


def ensure_labels(repo):
    for name, color in COLORS.items():
        run("api", "--method", "POST", f"repos/{repo}/labels", "-f", f"name={name}", "-f", f"color={color}",
            allowed=(0, 1))  # 422 = exists.


def start(repo, idea, model, issues, pulls):
    """Open the bot task for a `design:needed` idea, block the idea on it, hand the assignment to the relay."""
    from scripts.factory.upcoming import before

    n = idea["number"]
    first = [i["number"] for i, *_ in before(repo, issues, pulls, n)]
    ensure_labels(repo)
    task = json.loads(write_json(f"repos/{repo}/issues", "POST", {
        "title": f"Design: {idea['title']}"[:200], "body": task_body(n, first), "labels": [TASK]}))
    if task_idea(task) != n:
        raise ValueError("unverified design task")
    block(repo, n, task)
    set_labels(repo, n, labels(idea), add=[ITERATING], drop=[NEEDED])
    return {"kind": "assign", "issue": task["number"], "idea": n, "model": model}


def block(repo, n, task):
    blockers = api(f"repos/{repo}/issues/{n}/dependencies/blocked_by?per_page=100", paginate=True)
    if not any(b.get("number") == task["number"] for b in blockers):
        write_json(f"repos/{repo}/issues/{n}/dependencies/blocked_by", "POST", {"issue_id": task["id"]})


def assigned_before(repo, number):
    events = api(f"repos/{repo}/issues/{number}/timeline?per_page=100", paginate=True)
    return any(e.get("event") in ("assigned", "unassigned") and (e.get("assignee") or {}).get("id") == COPILOT_ID
               for e in events)


def bound_task(read, p):
    """Design task the bot bound this PR to, if it is that idea's task: its closer is proven by the pick and the
    finalize request (`gate`), not the delivery check (#661, coordinator 2026-12-24). Else None."""
    bound = binding(read(f"issues/{p['number']}/comments?per_page=100", pages=True))
    return bound[0] if isinstance(bound, tuple) and task_idea(read(f"issues/{bound[0]}")) == bound[1] else None


def gate(read, p):
    """Admission reason for a designer docs PR, None for every other PR (`read` = admission's repo-relative api).
    A PR closing a design task, or an idea whose design is open, holds until the owner-PAT finalize request on an
    approved idea; docs/design/ only. The build critic then reviews the finalized head like any managed PR."""
    entries = read(f"issues/{p['number']}/comments?per_page=100", pages=True)
    bound = binding(entries)
    targets = {int(m) for m in FIXES.findall(p.get("body") or "")}
    issues = {t: read(f"issues/{t}") for t in targets}
    tasks = {t for t, i in issues.items() if task_idea(i)}
    files = None
    if not bound and not tasks and not any(labels(i) & HOLD for i in issues.values()):
        repo = ((p.get("head") or {}).get("repo") or {}).get("full_name", "")
        if not copilot_pr(p, repo):
            return None
        # Deny by default, whatever the body says now: a Copilot PR that referenced an open design task when it opened
        # (task timeline), or that carries a round manifest, is a design PR.
        files = read(f"pulls/{p['number']}/files?per_page=100", pages=True)
        if not any(MANIFEST.fullmatch(f["filename"]) for f in files) and not any(
                p["number"] in task_refs(read(f"issues/{i['number']}/timeline?per_page=100", pages=True), repo)
                for i in read(f"issues?state=open&labels={TASK.replace(':', '%3A')}&per_page=100", pages=True)
                if task_idea(i)):
            return None
    if bound is None:
        return "design_open"  # The design job binds it on its next wake, or it stays held.
    if bound == "ambiguous" or targets != {bound[0]} or bound[0] not in tasks:
        return "design_scope"
    task, n = bound
    if task_idea(issues[task]) != n:
        return "design_scope"
    files = files if files is not None else read(f"pulls/{p['number']}/files?per_page=100", pages=True)
    if any(not f["filename"].startswith("docs/design/")
           or not (f.get("previous_filename") or "docs/design/").startswith("docs/design/") for f in files):
        return "design_scope"
    idea = read(f"issues/{n}")
    if APPROVED not in labels(idea) or labels(idea) & HOLD:
        return "design_open"
    # The finalize request for the newest receipt: an owner override of a factory pick needs its own.
    done = approval(read(f"issues/{n}/comments?per_page=100", pages=True), n)
    if void(idea, done):
        return "design_open"  # He picks this one himself: `reconcile` asks him.
    final = done and "<!-- factory-design-final:v1:{}:{}:{}:{} -->".format(n, *done)
    if not final or not any(is_owner(c["user"]) and immutable(c) and final in c["body"] for c in entries):
        return "design_open"
    return None


def reconcile(repo, allowed, model):
    actions = []
    issues = api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True)
    pulls = api(f"repos/{repo}/pulls?state=open&per_page=100", paginate=True)
    ideas = {i["number"]: i for i in issues if "pull_request" not in i}
    tasks = {}
    for t in issues:
        n = task_idea(t)
        if n:
            tasks.setdefault(n, []).append(t)
    for n, found in sorted(tasks.items()):
        idea = ideas.get(n)
        if len(found) != 1 or not idea or labels(idea) & STOPS:
            continue
        task = found[0]
        try:
            block(repo, n, task)
            if not task["assignees"] and not assigned_before(repo, task["number"]):
                actions.append({"kind": "assign", "issue": task["number"], "idea": n, "model": model})
            pr, bound = task_pull(repo, task, n, pulls)
            if not pr:
                continue
            if not bound:
                post(repo, pr["number"], f"Designer PR for #{n} (task #{task['number']}). It merges only after a "
                                         f"round is picked on #{n}.\n\n"
                                         f"<!-- factory-design-pr:v1:{task['number']}:{n} -->")
            if TASK not in labels(pr):
                write_json(f"repos/{repo}/issues/{pr['number']}/labels", "POST", {"labels": [TASK]})
            entries = comments(repo, n)
            done = approval(entries, n)
            picked = next((c["created_at"] for c in entries if done and c["id"] == receipts(entries, n)[-1][0]), "")
            if void(idea, done) and APPROVED in labels(idea) and not owner_approved_label(repo, n, picked):  # Labeled late.
                set_labels(repo, n, labels(idea), add=[ITERATING, ASK], drop=[APPROVED])
                idea = api(f"repos/{repo}/issues/{n}")
            if not done or APPROVED not in labels(idea):
                publish(repo, idea, pr, entries, actions)
                entries = comments(repo, n)
                idea = api(f"repos/{repo}/issues/{n}")
            before = len(actions)
            converse(repo, idea, task, pr, entries, actions)
            if len(actions) == before:
                judge(repo, api(f"repos/{repo}/issues/{n}"), pr, comments(repo, n), actions)
        except (KeyError, TypeError, ValueError, OSError, RuntimeError):
            print(f"::warning::Design round skipped for #{n}.")
    room = OPEN_MAX - len(tasks)
    for idea in sorted(ideas.values(), key=lambda i: (i["created_at"], i["number"])):
        if room <= 0:
            break
        if NEEDED not in labels(idea) or labels(idea) & STOPS or idea["number"] in tasks:
            continue
        try:
            if not admitted_issue(idea["user"]["login"], idea, allowed):
                continue
            actions.append(start(repo, idea, model, issues, pulls))
            room -= 1
        except (KeyError, TypeError, ValueError, OSError, RuntimeError):
            print(f"::warning::Design task skipped for #{idea['number']}.")
    return actions


def main():
    repo = os.environ["GH_REPO"]
    if sys.argv[1:] == ["mockups"]:
        n = int(os.environ["ISSUE_NUMBER"])
        labelled = APPROVED in labels(api(f"repos/{repo}/issues/{n}"))
        fence = "EOF_" + secrets.token_hex(16)
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
            out.write(f"text<<{fence}\n{mockups_text(repo, n, labelled)}\n{fence}\n")
        return
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not allowed or not all(isinstance(a, str) and a for a in allowed):
        raise ValueError("invalid allowlist")
    model = os.environ["DESIGNER_MODEL"]
    if not re.fullmatch(r"[a-z0-9.-]{1,64}", model):
        raise ValueError("invalid designer model")
    actions = reconcile(repo, frozenset(allowed), model)
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        print("actions=" + json.dumps(actions, separators=(",", ":")), file=out)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, RuntimeError, TypeError, ValueError):
        print("Design processing failed; inspect the run status.", file=sys.stderr)
        sys.exit(1)
