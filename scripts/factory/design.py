"""Designer rounds (owner 2026-12-21, ADR 0020). Conversation lives on the idea; only the owner approves.

`design:needed` idea → one bot task issue `factory:design` (native blocker of the idea) → relay assigns Copilot with
the `designer` model. Each round the designer pushes `docs/design/mockups/<topic>/r<K>/` (HTML, PNGs, round.json) to
its docs PR. Session over → this job posts the round on the idea, one #79 ping. Owner comments on the idea → relay
`@copilot` feedback on the PR. Exact owner approval (`approved 2`) or owner-added `design:approved` ends rounds →
receipt, finalize request. Admission holds the PR until then; merge closes the task, the idea unblocks, planner runs.

No secret here. Owner-identity writes (assign Copilot, `@copilot`) leave as `actions` for the checkout-free
design-relay job, which re-reads its inputs before writing.
"""

import base64
import json
import os
import re
import secrets
import sys

from scripts.ci_paths import working
from scripts.factory.owner_identity import is_owner, owner_login
from scripts.factory.planner import admitted_issue
from scripts.factory.watchdog import BOT_ID, COPILOT_ID, api, run, write_json


NEEDED, ITERATING, APPROVED, TASK = "design:needed", "design:iterating", "design:approved", "factory:design"
HOLD = {NEEDED, ITERATING}
STOPS = {"factory:halt", "factory:parked", "factory:rejected", "factory:blocked", "blocked"}
INBOX = 79
# Open design tasks at once; more `design:needed` ideas wait, oldest first.
OPEN_MAX = 2
VARIANTS_MAX, IMAGES_MAX, TEXT_MAX, MANIFEST_MAX, FEEDBACK_MAX = 6, 4, 400, 16384, 10
FIXES = re.compile(r"(?im)^\s*(?:- )?(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed)) +#([1-9]\d*)[. \t]*$")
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
APPROVED_MARK = re.compile(r"<!-- factory-design-approved:v1:([1-9]\d*):([1-9]\d*):([1-9]):([cl][1-9]\d*) -->\Z")
CODES = ("bad_json", "bad_keys", "bad_round", "bad_text", "bad_variants", "bad_images", "missing_image", "two_topics",
         "bad_baseline")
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


def task_body(n):
    return (f"Designer task for #{n}. The conversation happens on #{n}; this issue only carries the Copilot session.\n\n"
            "Follow `docs/design/designer.md`. Docs only: HTML sources, rendered PNGs and `round.json` per round "
            f"under `docs/design/mockups/<topic>/r<N>/`, plus a draft addendum. The PR body closes this issue only.\n\n"
            f"<!-- factory-design:v1:{n} -->")


def text(value):
    if not isinstance(value, str) or not value.strip() or len(value) > TEXT_MAX or UNSAFE.search(value):
        raise Invalid("bad_text")
    return " ".join(value.split())


def manifest(raw, k, folder, present):
    """Validated round: {"changes", "variants": [(title, [paths])]}. `present` = PR files at head."""
    if len(raw) > MANIFEST_MAX:
        raise Invalid("bad_json")
    try:
        data = json.loads(raw)
    except ValueError:
        raise Invalid("bad_json") from None
    if not isinstance(data, dict) or set(data) != {"round", "changes", "variants", "baseline"}:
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
    if not isinstance(variants, list) or not 1 <= len(variants) <= VARIANTS_MAX:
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
    return {"changes": text(data["changes"]), "variants": out,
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
    ask = "reply `approved`" if count == 1 else "reply `approved 2` with its number"
    parts += [f"Reply here in your own words to ask for changes. When it's right, {ask}. Sources: #{pr}.", "",
              f"<!-- factory-design-round:v1:{n}:{k}:{pr}:{sha}:{count} -->"]
    return "\n".join(parts)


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
    match = APPROVE.fullmatch((body or "").strip())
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


def latest_round(repo, pr, sha):
    """(k, folder, manifest text, present paths) of the newest round in the PR, else None."""
    rows = files(repo, pr)
    present = {f["filename"] for f in rows if f["status"] != "removed"}
    found = [(m[1], int(m[2]), f) for f in present if (m := MANIFEST.fullmatch(f))]
    if not found:
        return None
    if len({topic for topic, *_ in found}) != 1:
        raise Invalid("two_topics")
    _, k, path = max(found, key=lambda f: f[1])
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
    """Owner comments after the latest round: approval receipt + finalize, or relay feedback."""
    n = idea["number"]
    posted = rounds(entries, n)
    if not posted:
        return
    k, _, _, count, round_comment = posted[-1]
    done = approval(entries, n)
    if done and done[0] == k and APPROVED in labels(idea):
        if not marked(comments(repo, pr["number"]), f"<!-- factory-design-final:v1:{n}:"):
            actions.append({"kind": "final", "pr": pr["number"], "idea": n, "round": k, "variant": done[1],
                            "source": done[2]})
        return
    pr_entries = comments(repo, pr["number"])
    relayed = [int(m[1]) for c in pr_entries if is_owner(c.get("user") or {})
               for m in re.finditer(rf"<!-- factory-design-feedback:v1:{n}:([1-9]\d*) -->", c["body"])]
    floor = max(relayed, default=0)
    since = task["created_at"]
    sources = {source for *_, source in receipts(entries, n)}
    feedback = []
    for c in sorted(entries, key=lambda c: c["id"]):
        if not is_owner(c.get("user") or {}) or c["id"] <= floor or c["created_at"] < since:
            continue
        ok, variant = approve_text(c["body"])
        if not ok:
            feedback.append(c["id"])
            continue
        if (c["created_at"] < round_comment["created_at"] or f"c{c['id']}" in sources
                or marked(entries, f"<!-- factory-design-note:v1:{c['id']} -->")):
            continue
        if variant is None and count == 1:
            variant = 1
        if variant is None or variant > count:
            which = "reply `approved` again" if count == 1 else f"reply `approved 2` with a number from 1 to {count}"
            post(repo, n, f"Which one did you mean? Round {k} is the latest; {which}.\n\n"
                          f"<!-- factory-design-note:v1:{c['id']} -->")
            continue
        return finish(repo, idea, pr, k, variant, f"c{c['id']}", actions)
    label = APPROVED in labels(idea) and owner_approved_label(repo, n, round_comment["created_at"])
    if label and f"l{label}" not in sources:
        if count == 1:
            return finish(repo, idea, pr, k, 1, f"l{label}", actions)
        if not marked(entries, f"<!-- factory-design-note:v1:l{label} -->"):
            post(repo, n, f"Which variant should I keep? Reply `approved 2` with a number from 1 to {count}.\n\n"
                          f"<!-- factory-design-note:v1:l{label} -->")
    if feedback:
        actions.append({"kind": "feedback", "pr": pr["number"], "idea": n, "round": k,
                        "comments": feedback[-FEEDBACK_MAX:]})


def finish(repo, idea, pr, k, variant, source, actions):
    n = idea["number"]
    # Labels first: a lost receipt write retries next wake; a receipt without the label would never finalize.
    set_labels(repo, n, labels(idea), add=[APPROVED], drop=[NEEDED, ITERATING])
    post(repo, n, f"Approved: round {k}, variant {variant}. The designer is finalizing #{pr['number']}; planning starts "
                  f"after it merges.\n\n<!-- factory-design-approved:v1:{n}:{k}:{variant}:{source} -->")
    actions.append({"kind": "final", "pr": pr["number"], "idea": n, "round": k, "variant": variant, "source": source})


def publish(repo, idea, pr, entries, inbox, actions):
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
    except Invalid as error:
        if not marked(comments(repo, pr["number"]), f"<!-- factory-design-fix:v1:{pr['number']}:{sha} -->"):
            actions.append({"kind": "fix", "pr": pr["number"], "sha": sha, "code": str(error)})
        return
    post(repo, n, body)
    set_labels(repo, n, labels(idea), add=[ITERATING], drop=[NEEDED])
    if inbox is not None and not any(bot(c) and c["body"].endswith(f"<!-- factory-design-ping:v1:{n}:{k} -->")
                                     for c in inbox):
        post(repo, INBOX, f"@{owner_login()} Design round {k} is ready on #{n}. Reply there, not here.\n\n"
                          f"<!-- factory-design-ping:v1:{n}:{k} -->")


COLORS = {NEEDED: "d4c5f9", ITERATING: "c5def5", APPROVED: "0e8a16", TASK: "5319e7"}


def ensure_labels(repo):
    for name, color in COLORS.items():
        run("api", "--method", "POST", f"repos/{repo}/labels", "-f", f"name={name}", "-f", f"color={color}",
            allowed=(0, 1))  # 422 = exists.


def start(repo, idea, model):
    """Open the bot task for a `design:needed` idea, block the idea on it, hand the assignment to the relay."""
    n = idea["number"]
    ensure_labels(repo)
    task = json.loads(write_json(f"repos/{repo}/issues", "POST", {
        "title": f"Design: {idea['title']}"[:200], "body": task_body(n), "labels": [TASK]}))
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
    final = f"<!-- factory-design-final:v1:{n}:"
    if not any(is_owner(c["user"]) and immutable(c) and final in c["body"] for c in entries):
        return "design_open"
    return None


def reconcile(repo, allowed, model):
    actions = []
    inbox = api(f"repos/{repo}/issues/{INBOX}")
    cards = (comments(repo, INBOX) if bot(inbox) and inbox["state"] == "open"
             and "factory:halt" not in labels(inbox) else None)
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
                post(repo, pr["number"], f"Designer PR for #{n} (task #{task['number']}). It merges only after the "
                                         f"owner approves a round on #{n}.\n\n"
                                         f"<!-- factory-design-pr:v1:{task['number']}:{n} -->")
            if TASK not in labels(pr):
                write_json(f"repos/{repo}/issues/{pr['number']}/labels", "POST", {"labels": [TASK]})
            entries = comments(repo, n)
            if not approval(entries, n) or APPROVED not in labels(idea):
                publish(repo, idea, pr, entries, cards, actions)
                entries = comments(repo, n)
                idea = api(f"repos/{repo}/issues/{n}")
            converse(repo, idea, task, pr, entries, actions)
        except (KeyError, TypeError, ValueError, OSError, RuntimeError):
            print(f"::warning::Design round skipped for #{n}.")
    room = OPEN_MAX - len(tasks)

    def runs(run_id):
        return api(f"repos/{repo}/actions/runs/{int(run_id)}")

    for idea in sorted(ideas.values(), key=lambda i: (i["created_at"], i["number"])):
        if room <= 0:
            break
        if NEEDED not in labels(idea) or labels(idea) & STOPS or idea["number"] in tasks:
            continue
        try:
            if not admitted_issue(idea["user"]["login"], idea, allowed, runs):
                continue
            actions.append(start(repo, idea, model))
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
