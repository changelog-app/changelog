"""Build critic (owner decision 2026-12-14; owner 2026-12-24: every PR). Its workflow, prompt, this file and the path lists
below all run from main, never from the PR. Most PRs: one review, one fix round, fail open. Sensitive PRs: a clean verdict
on the final version, at most MAX_VERDICTS, then one last review by another model family, held otherwise
(admission.review_gate)."""

from datetime import datetime, timedelta, timezone
import fnmatch
import io
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import subprocess
import sys
import zipfile

from scripts import ci_paths
from . import design
from .owner_identity import author, is_owner, owner_login
from .watchdog import BOT_ID, COPILOT_ID, LINKS, GitHubOperationError, api, run, timestamp

WORKFLOW = "actions/workflows/factory-review.lock.yml"
WAIT = timedelta(minutes=30)
SKIPPED = "factory:critic-skipped"
REQUEST = "<!-- factory-review-requested:v1:{} -->"
REQUESTED = re.compile(r"<!-- factory-review-requested:v1:([a-f0-9]{40}) -->")
# The route job's receipt: request comment id, then the answer it checked (0 = none usable).
RESULT = re.compile(r"<!-- factory-review-result:v1:([1-9]\d*):(\d+) -->")
# On a PR without the sensitive note: requests after this need a receipt too. Older ones never got one.
BOUND = "<!-- factory-review-bound:v1 -->"
UNUSABLE = ("failed", "late")
MAX_VERDICTS = 3
# The last review (mode `last`, role final_critic): its own header and markers, so it never counts as one of the three.
LAST = "Factory last review (v1) "
LAST_REQUEST = ("The factory review could not clear this pull request. One last review by another model decides on this exact "
                "version. Any later push means a hold, unless it only merges `main` or edits plain docs.\n\n"
                "<!-- factory-last-review-requested:v1:{} -->")
LAST_REQUESTED = re.compile(r"[^<]*<!-- factory-last-review-requested:v1:([a-f0-9]{40}) -->")
STRICT = "<!-- factory-review-strict:v1 -->"
HELD = re.compile(r"<!-- factory-review-hold:v1:[a-f0-9]{40}(?::(?:verdicts|failed|size))? -->\Z")
# Sync, server, restore, consent, workflows and factory code (owner 2026-12-24). Lowercased fnmatch, `*` crosses folders.
APP_CODE = ("app/", "shared/", "widgets/", "packages/", "apptests/", "quickloguitests/")
SENSITIVE = (".github/*", "scripts/*", "tests/*", "supabase/*", "agents.md", "*/sync/*", "sync/*", "*.entitlements", "*.xcprivacy",
             *(f"{root}*{word}*.swift" for root in APP_CODE for word in (
                 "sync", "sharing", "membership", "invite", "account", "consent", "backup", "restore", "caregiverflow",
                 "credential", "push")))
PLAIN_PATH = re.compile(r"[\w./+-]{1,200}")
# ci-core recompiles these from their prompts and fails on any difference.
LOCKS = {f".github/workflows/factory-{name}.lock.yml" for name in ("planner", "review", "diagnose")}
EMPTY_BLOB = "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391"
BINDING_DOCS = ("docs/decisions/*", "docs/sync-design.md", "docs/threat-model.md")
# Route posts this when the run ends without a usable verdict: admission acts now, not after WAIT (#223).
FAILED = re.compile(r"<!-- factory-review-failed:v1:([a-f0-9]{40}) -->\Z")
FIX = "<!-- factory-review-fix:v1:"
# Why a Mac builder's fix round ended without a new version (`mac_builder.say`).
STUCK = re.compile(r"<!-- factory-builder-stuck:v1:[a-f0-9]{40} -->\Z")
# gh-aw strips HTML comments from agent output and appends a footer: the verdict is a visible, line-anchored line.
VERDICT = re.compile(r"(?m)^Verdict: (clean|must-fix)$")
HEADER = re.compile(r"Factory (?:last )?review \(v1\) ([a-f0-9]{40})\n")
SHA = re.compile(r"[a-f0-9]{40}")
# Prompt data arrives as env vars (128 KiB each on Linux): header plus full pieces of patches (#223). One limit for every
# review (#807): at 195 KB #835 and #843, 354 and 360 KB, lost 56 files or more, so neither could confirm its idea.
DIFF_CAP, PIECES, PIECE, MAX_LISTED = 480_000, 5, 99_000, 300
PARTIAL = "factory:critic-partial"
PARTIAL_MARK = "<!-- factory-review-partial:v1:{} -->"
# Generated or binary: listed with line counts, never inlined.
SUMMARIZED = re.compile(r"\.lock\.yml$|\.(?:png|jpe?g|gif|webp|pdf|zip|ipa)$|(?:^|/)pebble-tokens\.json$"
                        r"|\.pbxproj$|(?:^|/)Package\.resolved$")


# #613 (coordinator 2026-12-23): the critic's own must-fix bullet names `Part of #N` when only part of the plan shipped.
PART_OF = re.compile(r"`Part of #([1-9]\d*)`")
COORDINATOR = re.compile(r"(?i)\bcoordinator\b")  # The coordinator writes as the owner and signs it.


def bot(c):
    return (c.get("user") or {}).get("id") == BOT_ID and c["created_at"] == c["updated_at"]


def decides(text):
    """A comment of the owner's account on an idea is his word or a factory call: one rule for planner, builder and critic. Neither: notes
    the coordinator signs, commands, what the factory posts with his token. Whose account it is the caller checks first."""
    return text.startswith("Decided by factory: ") or not (
        COORDINATOR.search(text) or text.lstrip().startswith(("/", "@copilot")) or "<!-- factory-" in text)


# One entry per issue; its text runs on over directly following lines, up to a blank one.
DELIVERY = re.compile(r"\nDelivery:\n+((?:- #[1-9]\d*: (?:complete|partial|inconclusive)\b[^\n]*(?:\n(?!- #)[^\n]*\S[^\n]*)*(?:\n\s*|$))+"
                      r"|- none[ \t]*(?:\n|$))")


def entries(body):
    """[(issue, state, text)] from a verdict's Delivery section, [] for `- none`, None without one."""
    section = DELIVERY.search(body or "")
    return section and [(int(n), state, text.strip()) for n, state, text in
                        re.findall(r"(?m)^- #([1-9]\d*): (\w+)((?:.|\n(?!- #|[ \t]*(?:\n|$)))*)", section[1])]


def delivery(body):
    """{issue: complete|partial|inconclusive} from a verdict's Delivery section (coordinator 2026-12-23: closure
    needs evidence per criterion), {} for `- none` (no plan linked), else None: no section, or one issue given two
    different states. A state may carry text (#699: `partial — the two test gaps remain` was deleted as malformed), but
    only a bare `complete` counts: `complete, but X is untested` is `inconclusive`."""
    rows, found = entries(body), {}
    if rows is None:
        return None
    for number, status, text in rows:
        if status == "complete" and text:
            status = "inconclusive"
        if found.setdefault(number, status) != status:
            return None
    return found


def partial_mark(head, answer):
    """The marker saying this answer saw only part of the PR. The last review has its own: it may see all of a head the
    critic saw in part."""
    last = f":{answer['id']}" if answer and answer["body"].startswith(LAST) else ""
    return PARTIAL_MARK.format(head + last)


def partial(body):
    """(issues, vague) a verdict's Must-fix bullets say this PR only partly delivers, never Nits or other text.
    Issues: `Part of #596`. Vague: a backticked `Part of` without a real number (#605: literal `Part of #N`)."""
    bullets = must_fix(body or "")
    return ({int(n) for b in bullets for n in PART_OF.findall(b)},
            any(re.search(r"`Part of[^`\d]*`", b) for b in bullets))


def must_fix(body):
    section = re.search(r"\nMust-fix:\n+((?:- [^\n]+\n)+)", body)
    return [line for line in section[1].splitlines() if line.strip().lower() != "- none"] if section else []


def claims(found):
    """{M1: "review of <head>: <bullet>"} for each must-fix in these rounds. The last review rules on every one."""
    rows = [f"review of {r[0][:12]}: {line[2:]}" for r in verdicts(found) for line in must_fix(r[2]["body"])]
    return {f"M{i}": row for i, row in enumerate(rows, 1)}


def verdict(c):
    """(head, clean|must-fix) for a bot comment opening `Factory review (v1) <head>` with one Verdict line."""
    head = HEADER.match(c["body"]) if bot(c) else None
    found = VERDICT.findall(c["body"]) if head else []
    return (head[1], found[0]) if len(found) == 1 else None


def loose_rounds(comments):
    """[[head, outcome, answer]] per critic request, oldest first, paired by head and time: reviews from before receipts
    existed (2026-12-24). Goes once no open PR has one."""
    found, now = [], datetime.now(timezone.utc)
    for c in comments:
        if not bot(c):
            continue
        if asked := REQUESTED.fullmatch(c["body"]):
            start = timestamp(c["created_at"])
            found.append([asked[1], "pending" if now - start < WAIT else "late", None, start])
            continue
        gave_up = FAILED.search(c["body"])
        head, outcome = (gave_up[1], "failed") if gave_up else verdict(c) or (None, None)
        mine = [r for r in found if r[0] == head]
        if head and not mine:
            found.append([head, outcome, None if gave_up else c, None])  # Answered a request this PR no longer shows.
        elif head and (waiting := [r for r in mine if r[1] in ("pending", "late") and timestamp(c["created_at"]) - r[3] < WAIT]):
            waiting[-1][1:3] = outcome, None if gave_up else c
        elif head and mine[-1][1] in ("clean", "must-fix") and outcome != "failed":
            found.append([head, outcome, c, None])  # A second answer still spends a verdict.
    return [r[:3] for r in found]


def bound_rounds(comments, last=False):
    """The same where only the route job's receipt closes a request: it names the request and the answer it checked. So a
    raw, malformed or late answer never counts, for its own request or for the retry."""
    by_id, receipts, found, now = {c["id"]: c for c in comments}, {}, [], datetime.now(timezone.utc)
    for c in comments:
        if bot(c) and (m := RESULT.fullmatch(c["body"])):
            receipts.setdefault(int(m[1]), (timestamp(c["created_at"]), int(m[2])))
    for i, c in enumerate(comments):
        if not bot(c) or not (asked := (LAST_REQUESTED if last else REQUESTED).fullmatch(c["body"])):
            continue
        start, (closed, answer) = timestamp(c["created_at"]), receipts.get(c["id"], (None, 0))
        answer = by_id.get(answer)
        if (closed or now) - start >= WAIT:
            outcome = "late"
        elif closed is None:
            outcome = "pending"
        else:
            open_claims = claims(bound_rounds(comments[:i])) if last else None
            outcome = verdict(answer)[1] if answer and bot(answer) and valid(answer["body"], asked[1], open_claims) else "failed"
        found.append([asked[1], outcome, answer if outcome in ("clean", "must-fix") else None])
    return found


def rounds(comments):
    """[[head, outcome, answer]] per critic request, oldest first: clean, must-fix, failed (declined, malformed, none
    posted), pending, or late: no checked answer within WAIT."""
    marks = [i for i, c in enumerate(comments) if bot(c) and (c["body"].endswith(STRICT) or c["body"] == BOUND)]
    return loose_rounds(comments[:marks[0]]) + bound_rounds(comments[marks[0] + 1:]) if marks else loose_rounds(comments)


def strict_part(comments):
    """Comments since the note that this PR needs a clean verdict; None before it. Older reviews don't count."""
    marks = [i for i, c in enumerate(comments) if bot(c) and c["body"].endswith(STRICT)]
    return comments[marks[0] + 1:] if marks else None


def strict_rounds(comments, last=False):
    since = strict_part(comments)
    return bound_rounds(since, last) if since is not None else None


def verdicts(found):
    return [r for r in found if r[1] in ("clean", "must-fix")]


def spent(comments):
    """A sensitive PR has used all its verdicts, one still being written included."""
    since = strict_rounds(comments)
    return since is not None and sum(r[1] in ("clean", "must-fix", "pending") for r in since) >= MAX_VERDICTS


def second(comments, head):
    """The version a sensitive PR's only verdict said must-fix on, once `head` has replaced it: its second review may run
    before the iPhone tests. None: no second review is due, or like every later one it needs their result."""
    given = verdicts(strict_rounds(comments) or [])
    return given[0][0] if len(given) == 1 and given[0][1] == "must-fix" and given[0][0] != head else None


def listed(path, patterns):
    return any(fnmatch.fnmatchcase(path.lower(), pattern) for pattern in patterns)


def sensitive(path):
    return listed(path, SENSITIVE)


def plain_docs(path):
    """Docs that need no verdict: no rule, sync or security text."""
    return path.startswith("docs/") and not listed(path, BINDING_DOCS) and not sensitive(path)


def names(f):
    """Both paths of a rename: moving a file out of a sensitive place is a sensitive change."""
    return f.get("previous_filename") or f["filename"], f["filename"]


def protected(f):
    return any(map(sensitive, names(f)))


def summarized(f):
    """Listed with line counts, never inlined. A sensitive file only when CI rebuilds it."""
    return all(path in LOCKS for path in names(f)) or not protected(f) and bool(SUMMARIZED.search(f["filename"]))


def complete_files(files, count):
    """GitHub lists at most 3,000 files, and a push between two reads gives a list of another version."""
    return (type(count) is int and len({f["filename"] for f in files}) == len(files) == count
            and all(f.get("previous_filename") or f.get("status") not in ("renamed", "copied") for f in files))


def request(repo, n, head, write, last=False):
    """Marker first: a lost dispatch still starts the clock. The run gets the marker's id, so it knows when it is late."""
    marker = json.loads(write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": (LAST_REQUEST if last else REQUEST).format(head)}))
    write(f"repos/{repo}/{WORKFLOW}/dispatches", "POST", {"ref": "main", "inputs": {
        "pr_number": str(n), "head_sha": head, "request_id": str(int(marker["id"])), **({"mode": "last"} if last else {}),
        "aw_context": json.dumps({
            "item_type": "pull_request", "event_type": "pull_request", "item_number": str(n), "repo": repo,
            "actor": owner_login(), "trigger_label": "factory-review"})}})


def pull(repo, n, head):
    pr = api(f"repos/{repo}/pulls/{n}")
    if (pr["number"] != n or pr["state"] != "open" or pr["head"]["sha"] != head or pr["base"]["ref"] != "main"
            or (pr["head"]["repo"] or {}).get("full_name") != repo):
        raise ValueError("PR changed or not eligible")
    return pr


def screenshot_status(repo, n, head, success=True):
    """Artifact URLs from both ci-ios shards, and of what the pull request's last passed round took and this one didn't
    retake (space-joined: a GITHUB_OUTPUT line), "pending" or None. `success=False` (design fidelity) also reads a
    completed run whose optional job failed: its screenshots still exist. Not one that only has the earlier round's: most
    likely it stopped before it took its own."""
    names = ("quick-log-screenshots", "quick-log-screenshots-screens", "quick-log-screenshots-earlier")
    runs = api(f"repos/{repo}/actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}")
    pending = False
    for row in runs["workflow_runs"]:
        run_id = row["id"]
        if (type(run_id) is not int or run_id <= 0 or row["head_sha"] != head
                or not any(pr["number"] == n for pr in row["pull_requests"])):
            continue
        if row["status"] != "completed":
            pending = True
            continue
        if success and row["conclusion"] != "success":
            continue
        urls, fresh = [], False
        for name in names:
            artifacts = api(f"repos/{repo}/actions/runs/{run_id}/artifacts?name={name}")
            for artifact in artifacts["artifacts"]:
                artifact_id = artifact["id"]
                if (artifact["name"] == name and artifact["expired"] is False
                        and type(artifact_id) is int and artifact_id > 0):
                    urls.append(f"https://github.com/{repo}/actions/runs/{run_id}/artifacts/{artifact_id}")
                    fresh = fresh or name != names[-1]
                    break
        if urls and (fresh or row["conclusion"] == "success"):
            return " ".join(urls)
    return "pending" if pending else None


BATCHED = "Batched into #{}'s Copilot task (factory).\n\n<!-- factory-batch:v1:{} -->"


CRITERIA = re.compile(r"(?ms)^### Acceptance criteria[ \t]*\n(.*?)(?=^### |\Z)")
# Characters. One issue's criteria (longest so far 10,700, #938), the PR's description and a decision fit whole. All of it plus the
# file list is one env var beside the diff's pieces, so together it keeps to CONTEXT_CAP bytes.
SOURCE_CAP, BODY_CAP, DECISION_CAP, REPLY_CAP, RULES_CAP, CONTEXT_CAP = 20_000, 20_000, 8_000, 2_000, 16_000, 120_000


def clip(text, cap):
    """(text, whole). What is cut says so where it ends: a cut never looks complete."""
    if len(text) <= cap:
        return text, True
    return (f"{text[:cap]}\n\n[TRUNCATED here: {len(text) - cap} more characters not shown; judge what depends on them "
            "`inconclusive`]"), False


def source(repo, number, rows):
    """(text, complete) of #number's acceptance criteria as the plan was made from them: the issue's title and body
    still hash to its `factory-input:v2` marker (coordinator 2026-12-23: a plan can omit a promise). Edited after
    the plan, no criteria section, or cut at SOURCE_CAP → not complete; the critic then says `inconclusive`."""
    from .planner import revision

    issue = api(f"repos/{repo}/issues/{number}")
    marker = "<!-- factory-input:v2:%s:%s -->" % revision(issue)
    found = CRITERIA.search((issue.get("body") or "").replace("\r\n", "\n"))
    text = found[1].strip() if found else ""
    if not any(bot(c) and c["body"] == marker for c in rows) or not text:
        return f"#{number}: UNVERIFIED (changed after its plan, or no criteria section); judge it `inconclusive`.", False
    text, fits = clip(text, SOURCE_CAP)
    return f"#{number}:\n{text}", fits


def partners(repo, hosts):
    """Open planned ideas batched into these hosts (owner marker) the description doesn't name: the critic judges their
    delivery too (#602 named only its host #572)."""
    found = []
    for host in hosts:
        for event in api(f"repos/{repo}/issues/{host}/timeline?per_page=100", paginate=True):
            source = (event.get("source") or {}).get("issue") or {}
            number = source.get("number")
            if (event.get("event") != "cross-referenced" or "pull_request" in source or source.get("state") != "open"
                    or (source.get("repository") or {}).get("full_name", "").lower() != repo.lower()
                    or type(number) is not int or number in hosts or number in found
                    or "plan:posted" not in {label["name"] for label in source.get("labels", [])}):
                continue
            if any(is_owner(c.get("user") or {}) and c["created_at"] == c["updated_at"]
                   and c["body"] == BATCHED.format(host, host)
                   for c in api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)):
                found.append(number)
    return found


def design_shots(repo, body):
    """[(approved mockup path, screenshot stem)] from the published plans of the ideas this PR closes (≤3)."""
    from .planner import InvalidPlan, parse_comment

    links = list(dict.fromkeys(LINKS.findall(body or "")))
    pairs = []
    for link in links if len(links) <= 3 else ():
        rows = api(f"repos/{repo}/issues/{link}/comments?per_page=100", paginate=True)
        plans = [c["body"] for c in rows if bot(c) and c["body"].startswith("Factory plan (v1)")]
        try:
            pairs += list(parse_comment(plans[0]).design_shots) if len(plans) == 1 else []
        except InvalidPlan:
            continue
    return pairs


def ci_running(repo, n, head):
    """True while this head's PR CI run exists and has not completed. Completed with any conclusion (an optional job
    may fail beside green required checks), or no run at all: False, so the critic is never held forever."""
    runs = [r for r in api(f"repos/{repo}/actions/workflows/ci.yml/runs?event=pull_request&head_sha={head}")["workflow_runs"]
            if r["head_sha"] == head and any(pr["number"] == n for pr in r["pull_requests"])]
    return any(r["status"] != "completed" for r in runs)


# Design fidelity pairs for the critic: written by collect, uploaded as `design-fidelity`, opened by the agent here.
FIDELITY_DIR = "/tmp/gh-aw/fidelity"
PAIR = """<!doctype html><meta charset="utf-8"><style>
body{{margin:0;width:830px;height:930px;background:#fff;display:flex;gap:10px;padding:0 8px;box-sizing:border-box;
font:600 15px/20px sans-serif;color:#222}}figure{{margin:0;width:402px;flex:none}}
img{{width:402px;height:874px;display:block;outline:1px solid #ccc}}
figcaption{{height:48px;display:flex;align-items:center;justify-content:center;text-align:center}}
</style><figure><figcaption>Approved mockup</figcaption><img src="a.png"></figure>
<figure><figcaption>This PR: {stem}</figcaption><img src="b.png"></figure>"""


def compose(approved, shot, target):
    """Approved mockup left, PR screenshot right, 1660x1860 PNG (headless Chrome, Linux runner)."""
    sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "design"))
    import render

    work = target.parent / f".pair-{target.stem}"
    work.mkdir()
    try:
        shutil.copyfile(approved, work / "a.png")
        (work / "b.png").write_bytes(shot)
        (work / "pair.html").write_text(PAIR.format(stem=target.stem.split("-", 1)[1]), encoding="utf-8")
        shutil.move(str(render.render(work / "pair.html", (830, 930), render.browser(), True, scale=2)), target)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def builder_pictures(repo, ref):
    """{artifact URL: picture names} of the Mac builder's runs that pushed to its branch `mac-builder/<idea>-<first run>`,
    newest first. A run whose agent gave up is green too, with pictures of code nobody pushed. No limit: some pictures
    only the first build took (#843), and the largest artifact so far, 12 MB, downloads in 3 s (2026-12-28)."""
    idea, first = map(int, re.fullmatch(r"mac-builder/(\d+)-(\d+)", ref).groups())
    found = {}
    for row in api(f"repos/{repo}/actions/workflows/mac-builder.yml/runs?branch=main&per_page=100")["workflow_runs"]:
        run_id = int(row["id"])
        if (run_id >= first and re.search(rf"\bidea\W*0*{idea}\b", row["display_title"])
                and any(job["name"] == "push" and job["conclusion"] == "success"
                        for job in api(f"repos/{repo}/actions/runs/{run_id}/jobs")["jobs"])):
            for own in api(f"repos/{repo}/actions/runs/{run_id}/artifacts?name=mac-builder")["artifacts"]:
                if not own["expired"]:
                    url = f"https://github.com/{repo}/actions/runs/{run_id}/artifacts/{int(own['id'])}"
                    found[url] = set(filter(re.compile("[A-Za-z0-9-]+").fullmatch, artifact_pngs(url)))
    return found


def artifact_pngs(urls, wanted=None):
    """{stem: PNG bytes} for the wanted stems (None: all) in these artifacts. The first that has one wins: this head's own
    before the earlier round's, the builder's newest run before its older ones."""
    found = {}
    for url in urls.split():
        run_id, artifact_id = re.fullmatch(r"https://github\.com/[^/]+/[^/]+/actions/runs/([1-9]\d*)/artifacts/([1-9]\d*)",
                                           url).groups()
        repo = url.split("/")[3] + "/" + url.split("/")[4]
        blob = subprocess.run(["gh", "api", f"repos/{repo}/actions/artifacts/{artifact_id}/zip"], capture_output=True,
                              check=True, timeout=300).stdout
        with zipfile.ZipFile(io.BytesIO(blob)) as z:
            for info in z.infolist():
                stem = info.filename.rsplit("/", 1)[-1].removesuffix(".png")
                if (wanted is None or stem in wanted) and info.filename.endswith(".png") and stem not in found:
                    found[stem] = z.read(info)
    return found


def fidelity(pairs, evidence, out, root, shots=artifact_pngs, pair=compose):
    """Critic context for design-bound PRs: one line per approved mockup, pairs composed into `out`."""
    if not pairs:
        return ""
    lines = ["Design fidelity (approved mockup left, this head's screenshot right, or the last passed "
             "round's if this pull request changed no app code since, or a Mac builder's before its last fix; the plan maps each):"]
    if not evidence or evidence == "pending":
        why = "CI still running" if evidence == "pending" else "none found"
        return "\n".join(lines + [f"Screenshots unavailable ({why}). Check from the code that each mapped screenshot "
                                   "is captured: " + ", ".join(f"`{stem}`" for _, stem in pairs) + "."])
    found = shots(evidence, {stem for _, stem in pairs})
    for i, (mockup, stem) in enumerate(pairs, 1):
        approved = root / mockup
        if not approved.is_file():
            lines.append(f"{i}. `{mockup}` vs `{stem}.png`: mockup no longer on main; skip.")
        elif stem not in found:
            lines.append(f"{i}. `{mockup}` vs `{stem}.png`: MISSING from this head's screenshots.")
        else:
            pair(approved, found[stem], out / f"{i:02d}-{stem}.png")
            lines.append(f"{i}. `{mockup}` vs `{stem}.png`: open `{FIDELITY_DIR}/{i:02d}-{stem}.png`.")
    return "\n".join(lines)


def rank(path):
    """What ships in the app first, then tests, other code and config, docs last."""
    if re.search(r"(?:^|/)tests?/|Tests?/|^QATour/|(?:^|/)test_", path):
        return 1
    if ci_paths.hit(path, ci_paths.APP):
        return 0
    return 3 if path.endswith(".md") else 2


def fenced(blocks):
    body = "".join(blocks)
    fence = "`" * max(3, max((len(m) for m in re.findall(r"`+", body)), default=0) + 1)
    return f"{fence}diff\n{body}{fence}\n"


def diff_sections(files, cap=DIFF_CAP):
    """(pieces, unreviewed paths): whole-file patches, sensitive first, then by rank, within `cap`. The pieces only carry
    the text and may split a file: the prompt joins them again."""
    blocks, total, unreviewed = [], 0, []
    for f in sorted(files, key=lambda f: (not protected(f), rank(f["filename"]), f["filename"])):
        if summarized(f):
            continue
        old, path = names(f)
        patch = f.get("patch")
        if patch is None and f.get("status") == "renamed" and f.get("changes") == 0:
            patch = f"rename from {old}\nrename to {path}"
        elif patch is None and f.get("sha") == EMPTY_BLOB:
            patch = "empty file"
        block = f"diff --git a/{old} b/{path}\n{patch}\n" if patch else ""
        size = len(block.encode())
        if not block or total + size > cap:
            unreviewed.extend(dict.fromkeys((old, path)))
            continue
        blocks.append(block)
        total += size
    rest, pieces = fenced(blocks).encode() if blocks else b"", []
    for _ in range(PIECES):
        pieces.append(rest[:PIECE].decode(errors="ignore"))  # Never cuts a character in two.
        rest = rest[len(pieces[-1].encode()):]
    if rest:  # Only a file with thousands of backticks in a row makes the fence this long: show nothing, say so.
        return [""] * PIECES, list(dict.fromkeys(path for f in files if not summarized(f) for path in names(f)))
    return pieces, unreviewed


def file_list(files, unreviewed):
    lines = []
    for f in files[:MAX_LISTED]:
        old, path = names(f)
        note = (" (generated or binary, not inlined)" if summarized(f)
                else " (NOT SHOWN: too large or no patch)" if path in unreviewed else "")
        source = f" from {old}" if old != path else ""
        lines.append(f"- {path} [{f['status']}{source}] +{f['additions']} -{f['deletions']}{note}")
    if len(files) > MAX_LISTED:
        lines.append(f"- … {len(files) - MAX_LISTED} more files not listed")
    return "\n".join(lines)


def outputs(**values):
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        out.writelines(f"{key}={value}\n" for key, value in values.items())


def prompt_data(folder, context, diffs=()):
    """Plan and diff for the prompt, as step outputs of the job that writes it (factory-review.md, `data`)."""
    with open(folder / "data", "w", encoding="utf-8") as out:
        for key, value in {"context": context, **{f"diff_{i}": diff for i, diff in enumerate(diffs, 1)}}.items():
            fence = "EOF_" + secrets.token_hex(16)
            out.write(f"{key}<<{fence}\n{value}\n{fence}\n")


def history(thread, pr, last):
    """What the author answered: for the last review since the sensitive note, with every must-fix uncut; for the others
    since the newest verdict, so evidence Copilot can't put in the description still counts (#684)."""
    since = strict_part(thread) or []
    found = bound_rounds(since)
    if not last:
        if not verdicts(found):
            return ""
        since = since[since.index(verdicts(found)[-1][2]) + 1:]
    earlier = [f"> {key} {text}" for key, text in claims(found).items()]
    # Copilot's replies quote the request they answer, marker included.
    said = [c["body"] for c in since if (c.get("user") or {}).get("id") == COPILOT_ID or replied(c, pr)
            and not c["body"].lstrip().startswith("@copilot")]
    return (("Must-fix items from the earlier factory reviews, oldest first:\n\n" + ("\n".join(earlier) or "none") + "\n\n"
             if last else "") + "The author's replies (claims to check, not decisions):\n\n"
            + ("\n\n".join(quoted(clip(text, REPLY_CAP)[0]) for text in said[-10:]) or "none") + "\n\n")


def replied(c, pr):
    """The author's own words. His account posts the factory's requests too; the Mac builder speaks for him through the factory's bot."""
    return (c.get("user") or {}).get("id") == author(pr)["id"] and "<!-- factory-" not in c["body"] or bot(c) and bool(STUCK.search(c["body"]))


def answered(comments, answer, pr):
    """The author answered this verdict with its link (#699) instead of a push. A progress note links none and ends no round."""
    return any(replied(c, pr) and re.search(rf"#issuecomment-{answer['id']}\b", c["body"]) for c in comments)


def quoted(body):
    return "\n".join("> " + line for line in body.split("\n"))


def collect():
    repo, n, head = os.environ["GITHUB_REPOSITORY"], int(os.environ["PR_NUMBER"]), os.environ["HEAD_SHA"]
    if n <= 0 or not SHA.fullmatch(head):
        raise ValueError("Invalid review input")
    pr = pull(repo, n, head)
    out = Path(os.environ.get("RUNNER_TEMP", "/tmp")) / "design-fidelity"
    out.mkdir(parents=True, exist_ok=True)
    if os.environ.get("MODE") == "design":
        # Factory judge (owner 2026-12-22): pick one variant of the posted round; variant PNGs ride the fidelity folder.
        text = design.judge_context(repo, n, head, out, FIDELITY_DIR, Path(__file__).resolve().parents[2])
        (out / "index.txt").write_text("design judge\n", encoding="utf-8")
        prompt_data(out, text)
        return outputs(design="true", last="", builder="", partial="false", screenshots_url="")
    links = [int(m) for m in LINKS.findall(pr["body"] or "")]
    links += partners(repo, list(dict.fromkeys(links)))[:max(0, 3 - len(set(links)))]
    found, decisions, criteria, whole = [], [], [], len(set(links)) <= 3

    def fit(text, cap):
        nonlocal whole
        text, fits = clip(text, cap)
        whole &= fits
        return text

    # A batch (coordinator 2026-12-16) closes up to 3 ideas; the critic checks every plan, delivery per issue.
    for link in dict.fromkeys(links) if len(set(links)) <= 3 else ():
        rows = api(f"repos/{repo}/issues/{link}/comments?per_page=100", paginate=True)
        plans = [c for c in rows if bot(c) and c["body"].startswith("Factory plan (v1)")]
        if len(plans) == 1:
            head_line = f"Plan for #{link}:\n\n" if len(set(links)) > 1 else ""
            found.append(head_line + fit(plans[0]["body"], 20_000 // len(set(links))))
        text, verified = source(repo, link, rows)
        criteria.append(text)
        whole &= verified and len(plans) == 1
        # A written owner answer can go beyond the plan's options (#228); it is not scope drift.
        prefix = f"#{link}: " if len(set(links)) > 1 else ""
        receipts = [c["body"] for c in rows if bot(c) and c["body"].startswith(("Recorded your choice", "Recorded your answer"))]
        if receipts:
            decisions.append(prefix + fit(receipts[-1].split("\n\n<!--", 1)[0], DECISION_CAP))
        # #631 (coordinator 2026-12-24): the owner's own unedited comments on the idea decide too, and so do factory calls made
        # there, by the bot or signed by the coordinator. Those before the plan went into it (`upcoming.own`), also against the issue.
        for c in rows if len(plans) == 1 else ():
            called = c["body"].startswith("Decided by factory: ")
            if c["created_at"] == c["updated_at"] and (is_owner(c.get("user") or {}) and decides(c["body"]) or called and bot(c)):
                when = "after" if c["created_at"] > plans[0]["created_at"] else "before"
                decisions.append(f"{prefix}{'Factory decision' if called else 'Owner comment'} {when} the plan "
                                 f"({c['html_url']}):\n\n" + quoted(fit(c["body"], DECISION_CAP)))
    root = Path(__file__).resolve().parents[2]  # This checkout of main.
    plan = "\n\n".join(found) or ("No linked plan found. Judge the diff against the pull request description and these "
                                  "repository rules (AGENTS.md on main):\n\n"
                                  + fit((root / "AGENTS.md").read_text(encoding="utf-8"), RULES_CAP))
    # Owner 2026-12-24: his chat answers posted for him, and factory calls, count on a PR without an idea too. Other
    # comments from his account may come from the PR's own author session, so they decide nothing.
    thread = api(f"repos/{repo}/issues/{n}/comments?per_page=100", paginate=True)
    decisions += ["Decision on this pull request (" + c["html_url"] + "):\n\n" + quoted(fit(c["body"], DECISION_CAP)) for c in thread
                  if (is_owner(c.get("user") or {}) or bot(c)) and c["created_at"] == c["updated_at"]
                  and (c["body"].startswith("Decided by factory: ") or c["body"].rstrip().endswith(" (from chat)"))]
    decision = "\n\n".join(decisions) or "none"
    files = api(f"repos/{repo}/pulls/{n}/files?per_page=100", paginate=True)
    if not complete_files(files, pull(repo, n, head)["changed_files"]):
        raise ValueError("Incomplete changed-file list")
    last = os.environ.get("MODE") == "last"
    builder, pictures = ci_paths.built(pr), {}
    try:
        # One look, no 10-min poll (factory review 2026-12-18: 10 of 14 reviews spent >=10 min in collect). Design-
        # bound PRs are requested only after green CI, so their screenshots are here (fidelity below).
        if builder:
            pictures = builder_pictures(repo, pr["head"]["ref"])
        evidence = " ".join(filter(pictures.get, pictures)) if builder else screenshot_status(repo, n, head)
    except GitHubOperationError:
        if builder:  # The review fails and is asked again: "none" has to mean that there is none.
            raise
        print("::warning::Quick Log screenshot artifact lookup failed.")
        evidence = None
    body = fit(pr["body"] or "", BODY_CAP)  # Claimed evidence, checked against plan and diff (#206 screenshots).
    shots = ("CI still running" if evidence == "pending" else "none found" if not evidence else
             # Owner 2026-12-25: a round captures what the diff touches (scripts/ci_paths.py `areas`).
             "present; the factory links it under your verdict. A round captures light and dark only for the areas "
             "this diff touches and the pictures its plan maps; do not require others")
    if builder:  # Its round runs no screen test (ADR 0025).
        newest, *older = pictures.values() or [set()]
        shots = "taken by its Mac builder: " + (", ".join(sorted(newest)) or "none")
        if older := set().union(*older) - newest:
            shots += "; before a later fix: " + ", ".join(sorted(older))
    adds, dels = sum(f["additions"] for f in files), sum(f["deletions"] for f in files)
    # Coordinator 2026-12-21 (#541 built #528's sparse and long-gap states off the approved mockups).
    try:
        pairs = design_shots(repo, pr["body"])
        paired = fidelity(pairs, evidence if builder else screenshot_status(repo, n, head, success=False) if pairs else None, out, root)
    except (OSError, ValueError, KeyError, TypeError, RuntimeError, AttributeError, SystemExit,
            subprocess.SubprocessError, zipfile.BadZipFile) as error:  # Fail open like every critic input.
        print(f"::warning::Design fidelity pairs unavailable ({type(error).__name__}).")
        paired = "Design fidelity: the factory could not prepare the comparison images this run."
    (out / "index.txt").write_text(paired + "\n", encoding="utf-8")
    sources = "\n\n".join(criteria) or "none"
    intro = (f"Head SHA: {head}\n\nPublished plan:\n\n{plan}\n\n"
             f"Source acceptance criteria (the issue text each plan was made from):\n\n{sources}\n\n"
             f"Owner decision on the plan (overrides its options):\n\n{decision}\n\n"
             f"Pull request description:\n\n{body}\n\n" + history(thread, pr, last) +
             "Quick Log screenshots artifact (found by the factory" + ("" if builder else " in this PR's CI") + f"): {shots}\n\n"
             + (f"{paired}\n\n" if paired else "") +
             f"Changed files ({len(files)}, +{adds} -{dels}):\n")
    diffs, unreviewed = diff_sections(files)  # Admission reads the same selection.
    if last and any(map(sensitive, unreviewed)):
        raise ValueError("The review can't see every sensitive file")
    text = intro + file_list(files, unreviewed)
    text = (fit(text, len(text.encode()[:CONTEXT_CAP].decode(errors="ignore")))
            + "\n\nPull request diff (whole files, app code first):")
    # Partial = the verdict can't confirm delivery: files not shown, something above cut, or source criteria unverified.
    prompt_data(out, text, diffs)
    outputs(design="", last="true" if last else "",
            builder="true" if builder else "",
            partial="true" if unreviewed or not whole else "false",
            screenshots_url=evidence if evidence and evidence != "pending" else "")
    if evidence == "pending":
        print("Quick Log screenshot CI is still pending.")


def valid(body, head, open_claims=None):
    """`Factory review (v1) <head>`, `Verdict:`, Must-fix, Nits and Delivery (one state per issue); verdict agrees
    with must-fix bullets. Without Delivery the merge could not tell what it completes (coordinator 2026-12-23). With
    `open_claims`, a last review: it rules on each claim exactly once, `real` or `not real`; a real one can't be clean."""
    found = VERDICT.findall(body)
    if delivery(body) is None:
        return False
    # gh-aw re-renders markdown: blank line between each label and its bullets.
    last = open_claims is not None
    title, rulings = ("last review", r"Earlier must-fix:\n+((?:- (?:real|not real): M\d+ [^\n]+\n)+|- none\n)\n*") if last else (
        "review", "()")
    sections = re.match(rf"Factory {title} \(v1\) {head}\n+Verdict: (clean|must-fix)\n+{rulings}Must-fix:\n+((?:- [^\n]+\n)+)"
                        r"\n*Nits:\n+((?:- [^\n]+(?:\n|$))+)", body)
    if len(found) != 1 or not sections:
        return False
    # Rulings count wherever they stand. Review of #705: `- none` or a second section cleared open ones.
    if last and (sorted(re.findall(r"(?m)^- (?:not )?real: (M\d+) ", body)) != sorted(open_claims)
                 or found[0] == "clean" and re.search(r"(?m)^- real: ", body)):
        return False
    # No mentions. `@` only inside code spans: Swift attributes like `@ScaledMetric` (#266 verdict dropped).
    if "@" in re.sub(r"`[^`\n]*`", "", sections[2] + sections[3] + sections[4]):
        return False
    return bool(must_fix(body)) == (sections[1] == "must-fix")


def finish(repo, n, answer):
    if request_id := os.environ.get("REQUEST_ID"):
        run("api", "--method", "POST", f"repos/{repo}/issues/{n}/comments", "--input", "-", input_data=json.dumps({
            "body": f"<!-- factory-review-result:v1:{int(request_id)}:{int(answer)} -->"}))


def give_up(repo, n, head, why):
    kind = "last-review" if os.environ.get("MODE") == "last" else "review"
    run("api", "--method", "POST", f"repos/{repo}/issues/{n}/comments", "--input", "-", input_data=json.dumps({
        "body": f"Build critic gave no usable verdict ({why}).\n\n"
                f"<!-- factory-{kind}-failed:v1:{head} -->"}))
    finish(repo, n, 0)
    print(f"Build critic: {why}.", file=sys.stderr)
    return 1


def late(repo, n, head, request_id):
    """This run answers after WAIT. Its request already counts as failed and may have been asked again."""
    if not request_id:  # A run started before requests carried an id.
        return False
    asked = api(f"repos/{repo}/issues/comments/{int(request_id)}")
    marker = (LAST_REQUESTED if os.environ.get("MODE") == "last" else REQUESTED).fullmatch(asked["body"])
    if (not bot(asked) or asked.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{n}"
            or not marker or marker[1] != head):
        raise ValueError("Unverified review request")
    return datetime.now(timezone.utc) - timestamp(asked["created_at"]) >= WAIT


def verify():
    repo, n, head = os.environ["GITHUB_REPOSITORY"], int(os.environ["PR_NUMBER"]), os.environ["HEAD_SHA"]
    comment_id = os.environ.get("COMMENT_ID", "")
    if not SHA.fullmatch(head) or n <= 0:
        raise ValueError("Invalid review input")
    if os.environ.get("MODE") == "design":
        return design.verify_pick(repo, n, head, comment_id)
    expired = late(repo, n, head, os.environ.get("REQUEST_ID", ""))
    if not re.fullmatch(r"[1-9]\d*", comment_id):
        return 1 if expired else give_up(repo, n, head, "no comment")
    path = f"repos/{repo}/issues/comments/{comment_id}"
    comment = api(path)
    if (not bot(comment) or comment.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{n}"
            or not SHA.fullmatch(head)):
        raise ValueError("Unverified review comment")
    if expired:  # No receipt and no failed marker: the request already counts as late.
        run("api", "--method", "DELETE", path)
        print("Build critic: later than 30 minutes, deleted.", file=sys.stderr)
        return 1
    thread = api(f"repos/{repo}/issues/{n}/comments?per_page=100", paginate=True) if os.environ.get("MODE") == "last" else None
    if valid(comment["body"], head, None if thread is None else claims(strict_rounds(thread) or [])):
        cut = os.environ.get("PARTIAL") == "true"
        if cut:
            # Head-bound: this verdict can't confirm delivery (admission.delivery_gate), a later full review can.
            run("api", "--method", "POST", f"repos/{repo}/issues/{n}/comments", "--input", "-",
                input_data=json.dumps({"body": partial_mark(head, comment)}))
        finish(repo, n, comment_id)
        # After the receipt, which a push meanwhile must not cost (review of #705): the label describes the live version.
        if cut and api(f"repos/{repo}/pulls/{n}")["head"]["sha"] == head:
            run("label", "create", PARTIAL, "--color", "fbca04", "--force", "--repo", repo)
            run("api", "--method", "POST", f"repos/{repo}/issues/{n}/labels", "-f", f"labels[]={PARTIAL}")
        url = os.environ.get("SCREENSHOTS_URL", "")
        if url:
            one = rf"https://github\.com/{re.escape(repo)}/actions/runs/[1-9]\d*/artifacts/[1-9]\d*"
            if not re.fullmatch(rf"{one}(?: {one})*", url):
                raise ValueError("Invalid Quick Log screenshot artifact URL")
            pull(repo, n, head)
            run("api", "--method", "POST", f"repos/{repo}/issues/{n}/comments", "--input", "-",
                input_data=json.dumps({"body": f"Factory review screenshots (v1) {head}: {url}"}))
        return 0
    run("api", "--method", "DELETE", path)
    return give_up(repo, n, head, "malformed, deleted")


if __name__ == "__main__":
    command = sys.argv[1:]
    if command == ["collect"]:
        collect()
    elif command == ["verify"]:
        sys.exit(verify())
    else:
        sys.exit("usage: review collect|verify")
