"""Build critic (owner decision 2026-12-14): one cross-family review per Copilot PR, fail open, one fix round."""

from datetime import timedelta
import json
import os
import re
import secrets
import sys
import time

from .owner_identity import is_owner, owner_login
from .watchdog import BOT_ID, GitHubOperationError, api, run, timestamp

WORKFLOW = "actions/workflows/factory-review.lock.yml"
WAIT = timedelta(minutes=30)
SKIPPED = "factory:critic-skipped"
REQUEST = "<!-- factory-review-requested:v1:{} -->"
# Route posts this when the run ends without a usable verdict: admission fails open now, not after WAIT (#223).
FAILED = re.compile(r"<!-- factory-review-failed:v1:[a-f0-9]{40} -->\Z")
FIX = "<!-- factory-review-fix:v1:"
# gh-aw strips HTML comments from agent output and appends a footer: the verdict is a visible, line-anchored line.
VERDICT = re.compile(r"(?m)^Verdict: (clean|must-fix)$")
HEADER = re.compile(r"Factory review \(v1\) ([a-f0-9]{40})\n")
SHA = re.compile(r"[a-f0-9]{40}")
# Prompt data arrives as env vars (128 KiB each on Linux): header plus two diff chunks, 150 KB of patches (#223).
DIFF_CAP, CHUNK, MAX_LISTED = 150_000, 100_000, 300
PARTIAL = "factory:critic-partial"
# Generated or binary: listed with line counts, never inlined.
SUMMARIZED = re.compile(r"\.lock\.yml$|\.(?:png|jpe?g|gif|webp|pdf|zip|ipa)$|(?:^|/)pebble-tokens\.json$"
                        r"|\.pbxproj$|(?:^|/)Package\.resolved$")
SCREENSHOT_WAIT = 600


def bot(c):
    return (c.get("user") or {}).get("id") == BOT_ID and c["created_at"] == c["updated_at"]


def verdict(c):
    """(head, clean|must-fix) for a bot comment opening `Factory review (v1) <head>` with one Verdict line."""
    head = HEADER.match(c["body"]) if bot(c) else None
    found = VERDICT.findall(c["body"]) if head else []
    return (head[1], found[0]) if len(found) == 1 else None


def state(comments):
    """(none|pending|failed|clean|must_fix|fixed, requested time). One review per PR; a fix round ends it."""
    if any(is_owner(c.get("user") or {}) and FIX in c["body"] for c in comments):
        return "fixed", None
    verdicts = [v[1] for c in comments if (v := verdict(c))]
    if verdicts:
        return ("must_fix" if verdicts[-1] == "must-fix" else "clean"), None
    if any(bot(c) and FAILED.search(c["body"]) for c in comments):
        return "failed", None
    asked = [timestamp(c["created_at"]) for c in comments
             if bot(c) and re.fullmatch(r"<!-- factory-review-requested:v1:[a-f0-9]{40} -->", c["body"])]
    return ("pending", min(asked)) if asked else ("none", None)


def reviewed_head(comments):
    """Head of the newest verdict, else None."""
    heads = [v[0] for c in comments if (v := verdict(c))]
    return heads[-1] if heads else None


def requested(comments):
    """{head: first request time} for every build critic request."""
    asked = {}
    for c in comments:
        if bot(c) and (m := re.fullmatch(r"<!-- factory-review-requested:v1:([a-f0-9]{40}) -->", c["body"])):
            asked.setdefault(m[1], timestamp(c["created_at"]))
    return asked


def failed(comments, head):
    return any(bot(c) and FAILED.search(c["body"]) and head in c["body"] for c in comments)


def request(repo, n, head, write):
    """Marker first: a lost dispatch still starts the fail-open clock."""
    write(f"repos/{repo}/issues/{n}/comments", "POST", {"body": REQUEST.format(head)})
    write(f"repos/{repo}/{WORKFLOW}/dispatches", "POST", {"ref": "main", "inputs": {
        "pr_number": str(n), "head_sha": head, "aw_context": json.dumps({
            "item_type": "pull_request", "event_type": "pull_request", "item_number": str(n), "repo": repo,
            "actor": owner_login(), "trigger_label": "factory-review"})}})


def pull(repo, n, head):
    pr = api(f"repos/{repo}/pulls/{n}")
    if (pr["number"] != n or pr["state"] != "open" or pr["head"]["sha"] != head or pr["base"]["ref"] != "main"
            or (pr["head"]["repo"] or {}).get("full_name") != repo):
        raise ValueError("PR changed or not eligible")
    return pr


def screenshot_status(repo, n, head):
    """Artifact URLs from both ci-ios shards (space-joined: a GITHUB_OUTPUT line), "pending" or None."""
    names = ("quick-log-screenshots", "quick-log-screenshots-screens")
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
        if row["conclusion"] != "success":
            continue
        urls = []
        for name in names:
            artifacts = api(f"repos/{repo}/actions/runs/{run_id}/artifacts?name={name}")
            for artifact in artifacts["artifacts"]:
                artifact_id = artifact["id"]
                if (artifact["name"] == name and artifact["expired"] is False
                        and type(artifact_id) is int and artifact_id > 0):
                    urls.append(f"https://github.com/{repo}/actions/runs/{run_id}/artifacts/{artifact_id}")
                    break
        if urls:
            return " ".join(urls)
    return "pending" if pending else None


def screenshots(repo, n, head):
    deadline = time.monotonic() + SCREENSHOT_WAIT
    status = screenshot_status(repo, n, head)
    while status == "pending" and (remaining := deadline - time.monotonic()) > 0:
        time.sleep(min(15, remaining))
        if time.monotonic() >= deadline:
            break
        status = screenshot_status(repo, n, head)
    return status


def rank(path):
    """App code first, then tests, other code and config, docs last."""
    if path.endswith(".swift") or path.startswith(("App/", "Packages/")):
        return 0
    if re.search(r"(?:^|/)tests?/|Tests?/|(?:^|/)test_", path):
        return 1
    return 3 if path.endswith(".md") else 2


def fenced(blocks):
    body = "".join(blocks)
    fence = "`" * max(3, max((len(m) for m in re.findall(r"`+", body)), default=0) + 1)
    return f"{fence}diff\n{body}{fence}\n"


def diff_sections(files):
    """(two fenced chunks, unreviewed paths): whole-file patches by rank within DIFF_CAP, each chunk < CHUNK."""
    chunks, total, unreviewed = [[]], 0, []
    for f in sorted(files, key=lambda f: (rank(f["filename"]), f["filename"])):
        path = f["filename"]
        if SUMMARIZED.search(path):
            continue
        block = f"diff --git a/{path} b/{path}\n{f['patch']}\n" if f.get("patch") is not None else ""
        size = len(block.encode())
        if not block or total + size > DIFF_CAP or size > CHUNK - 1_000:
            unreviewed.append(path)
            continue
        if sum(len(b.encode()) for b in chunks[-1]) + size > CHUNK - 1_000:
            if len(chunks) == 2:
                unreviewed.append(path)
                continue
            chunks.append([])
        chunks[-1].append(block)
        total += size
    return [fenced(c) if c else "" for c in chunks + [[]] * (2 - len(chunks))], unreviewed


def file_list(files, unreviewed):
    lines = []
    for f in files[:MAX_LISTED]:
        path = f["filename"]
        note = (" (generated or binary, not inlined)" if SUMMARIZED.search(path)
                else " (NOT SHOWN: too large or no patch)" if path in unreviewed else "")
        lines.append(f"- {path} [{f['status']}] +{f['additions']} -{f['deletions']}{note}")
    if len(files) > MAX_LISTED:
        lines.append(f"- … {len(files) - MAX_LISTED} more files not listed")
    return "\n".join(lines)


def collect():
    repo, n, head = os.environ["GITHUB_REPOSITORY"], int(os.environ["PR_NUMBER"]), os.environ["HEAD_SHA"]
    if n <= 0 or not SHA.fullmatch(head):
        raise ValueError("Invalid review input")
    pr = pull(repo, n, head)
    links = re.findall(r"(?im)^\s*(?:- )?(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed)) +#([1-9]\d*)[. \t]*$", pr["body"] or "")
    found, decisions = [], []
    # A batch (coordinator 2026-12-16) closes up to 3 ideas; the critic checks every plan, delivery per issue.
    for link in dict.fromkeys(links) if len(set(links)) <= 3 else ():
        rows = api(f"repos/{repo}/issues/{link}/comments?per_page=100", paginate=True)
        plans = [c["body"] for c in rows if bot(c) and c["body"].startswith("Factory plan (v1)")]
        if len(plans) == 1:
            head_line = f"Plan for #{link}:\n\n" if len(set(links)) > 1 else ""
            found.append(head_line + plans[0][:20_000 // len(set(links))])
        # A written owner answer can go beyond the plan's options (#228); it is not scope drift.
        receipts = [c["body"] for c in rows if bot(c) and c["body"].startswith(("Recorded your choice", "Recorded your answer"))]
        if receipts:
            decisions.append((f"#{link}: " if len(set(links)) > 1 else "") + receipts[-1].split("\n\n<!--", 1)[0][:2_000])
    plan = "\n\n".join(found) or "No linked plan found."
    decision = "\n\n".join(decisions) or "none"
    files = api(f"repos/{repo}/pulls/{n}/files?per_page=100", paginate=True)
    diffs, unreviewed = diff_sections(files)
    try:
        evidence = screenshots(repo, n, head)
    except GitHubOperationError:
        print("::warning::Quick Log screenshot artifact lookup failed.")
        evidence = None
    body = (pr["body"] or "")[:8_000]  # Claimed evidence, checked against plan and diff (#206 screenshots).
    shots = ("CI still running" if evidence == "pending" else "none found" if not evidence else
             "present; the factory links it under your verdict" + ("" if " " in evidence else
             # One green-run artifact: ci-ios-screens skipped because no changed path draws (owner 2026-12-18 Mac budget).
             ". Light and night captures only: no changed path draws, so the dark, night-AX, contrast and widget "
             "shard skipped by design; do not require those captures"))
    adds, dels = sum(f["additions"] for f in files), sum(f["deletions"] for f in files)
    text = (f"Head SHA: {head}\n\nPublished plan:\n\n{plan}\n\n"
            f"Owner decision on the plan (overrides its options):\n\n{decision}\n\n"
            f"Pull request description:\n\n{body}\n\n"
            f"Quick Log screenshots artifact (found by the factory in this PR's CI): {shots}\n\n"
            f"Changed files ({len(files)}, +{adds} -{dels}):\n{file_list(files, unreviewed)}\n\n"
            f"Pull request diff (whole files, app code first):")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        for key, value in (("context", text), ("diff_1", diffs[0]), ("diff_2", diffs[1])):
            fence = "EOF_" + secrets.token_hex(16)
            out.write(f"{key}<<{fence}\n{value}\n{fence}\n")
        out.write(f"partial={'true' if unreviewed else 'false'}\n")
        out.write(f"screenshots_url={evidence if evidence and evidence != 'pending' else ''}\n")
        if evidence == "pending":
            print("Quick Log screenshot CI is still pending.")


def valid(body, head):
    """`Factory review (v1) <head>`, `Verdict:`, Must-fix and Nits; verdict agrees with must-fix bullets."""
    found = VERDICT.findall(body)
    # gh-aw re-renders markdown: blank line between each label and its bullets.
    sections = re.match(rf"Factory review \(v1\) {head}\n+Verdict: (clean|must-fix)\n+Must-fix:\n+((?:- [^\n]+\n)+)"
                        r"\n*Nits:\n+((?:- [^\n]+(?:\n|$))+)", body)
    if len(found) != 1 or not sections:
        return False
    # No mentions. `@` only inside code spans: Swift attributes like `@ScaledMetric` (#266 verdict dropped).
    if "@" in re.sub(r"`[^`\n]*`", "", sections[2] + sections[3]):
        return False
    must = [line for line in sections[2].splitlines() if line.strip().lower() != "- none"]
    return bool(must) == (sections[1] == "must-fix")


def give_up(repo, n, head, why):
    run("api", "--method", "POST", f"repos/{repo}/issues/{n}/comments", "--input", "-", input_data=json.dumps({
        "body": f"Build critic gave no usable verdict ({why}); admitting without review.\n\n"
                f"<!-- factory-review-failed:v1:{head} -->"}))
    print(f"Build critic: {why}; admission fails open now.", file=sys.stderr)
    return 1


def verify():
    repo, n, head = os.environ["GITHUB_REPOSITORY"], int(os.environ["PR_NUMBER"]), os.environ["HEAD_SHA"]
    comment_id = os.environ.get("COMMENT_ID", "")
    if not SHA.fullmatch(head) or n <= 0:
        raise ValueError("Invalid review input")
    if not re.fullmatch(r"[1-9]\d*", comment_id):
        return give_up(repo, n, head, "no comment")
    path = f"repos/{repo}/issues/comments/{comment_id}"
    comment = api(path)
    if (not bot(comment) or comment.get("issue_url") != f"https://api.github.com/repos/{repo}/issues/{n}"
            or not SHA.fullmatch(head)):
        raise ValueError("Unverified review comment")
    if valid(comment["body"], head):
        if os.environ.get("PARTIAL") == "true":
            pull(repo, n, head)
            run("label", "create", PARTIAL, "--color", "fbca04", "--force", "--repo", repo)
            run("api", "--method", "POST", f"repos/{repo}/issues/{n}/labels", "-f", f"labels[]={PARTIAL}")
        url = os.environ.get("SCREENSHOTS_URL", "")
        if url:
            one = rf"https://github\.com/{re.escape(repo)}/actions/runs/[1-9]\d*/artifacts/[1-9]\d*"
            if not re.fullmatch(rf"{one}(?: {one})?", url):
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
