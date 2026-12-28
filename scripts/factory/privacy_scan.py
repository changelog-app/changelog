"""Scan each push to main for private terms; on a hit, open a halted revert PR. Never print a match."""

import json
import os
import re
import subprocess
import sys

from .health_cards import card
from .privacy import denylisted

SHA = re.compile(r"[0-9a-f]{40}")
NOREPLY = re.compile(r"[^@\s]+@users\.noreply\.github\.com|noreply@github\.com")
# needs:decision: the owner's open asks are one label filter (owner 2026-12-22); closing the revert answers it.
LABELS = ["factory:halt", "factory:privacy", "needs:decision"]
READABLE = re.compile(r"[^\x00-\x1f\x7f\ufffd]{8,}")


def git(*args):
    """Git's output with its line endings as they are."""
    return subprocess.run(["git", *args], check=True, capture_output=True).stdout.decode("utf-8", "replace")


def content(line):
    """An added line. Of image data the parts the scan always read and all readable text: chance letters in the rest
    match short terms."""
    if "\ufffd" not in line:
        return line
    parts = [part[1:] for part in f"+{line}".splitlines() if part.startswith("+")]
    return "\n".join([*parts, *READABLE.findall(line)])


def pushed_text(before, after):
    """Added lines, touched paths and commit messages of one pushed range."""
    if not (SHA.fullmatch(before) and SHA.fullmatch(after)) or set(before) == {"0"}:
        raise ValueError("Unsupported push range")
    # `>` marks added lines only: no file header or removed line starts with it.
    diff = git("diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--text", "--unified=0",
               "--output-indicator-new=>", before, after, "--")
    added = [content(line[1:]) for line in diff.split("\n") if line.startswith(">")]
    paths = git("diff", "--name-only", "--no-renames", "-z", before, after, "--").split("\0")
    return "\n".join([*paths, git("log", "--format=%B", f"{before}..{after}"), *added])


def nonpublic(before, after):
    """SHAs in before..after whose author or committer address is not a GitHub noreply one."""
    if not (SHA.fullmatch(before) and SHA.fullmatch(after)) or set(before) == {"0"}:
        raise ValueError("Unsupported commit range")
    rows = (line.split() for line in git("log", "--format=%H %ae %ce", f"{before}..{after}").splitlines())
    return [sha for sha, *emails in rows if not all(NOREPLY.fullmatch(email.lower()) for email in emails)]


def identities_public(before, after):
    """Every pushed commit must carry GitHub noreply author and committer addresses."""
    return not nonpublic(before, after)


def app(method, path, payload=None):
    args = ["gh", "api", "--method", method, path]
    env = os.environ | {"GH_TOKEN": os.environ["APP_TOKEN"]}
    result = subprocess.run(args + (["--input", "-"] if payload is not None else []), env=env, timeout=60,
                            input=json.dumps(payload) if payload is not None else None, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError("Privacy revert write failed")
    return json.loads(result.stdout or "null")


def revert(repo, before, after):
    """Open one PR whose tree is the pre-push tree. Replays reuse it."""
    root, branch = f"repos/{repo}", f"fix/privacy-revert-{after[:12]}"
    owner = repo.split("/")[0]
    existing = app("GET", f"{root}/pulls?state=all&head={owner}:{branch}&per_page=1")
    if existing:
        number = existing[0]["number"]
    else:
        tree = app("GET", f"{root}/git/commits/{before}")["tree"]["sha"]
        commit = app("POST", f"{root}/git/commits", {"message": f"Revert {after[:12]}: privacy check failed",
                                                      "tree": tree, "parents": [after]})
        app("POST", f"{root}/git/refs", {"ref": f"refs/heads/{branch}", "sha": commit["sha"]})
        number = app("POST", f"{root}/pulls", {
            "title": "Revert: privacy check failed", "head": branch, "base": "main",
            "body": "Privacy check failed on a push to `main`. This PR restores the previous tree. Owner review required.",
        })["number"]
    app("POST", f"{root}/issues/{number}/labels", {"labels": LABELS})
    card(repo, f"privacy:{after}", "privacy check failed", "Opened this PR to restore the previous tree.", on=number,
         owner=True)
    return number


def main(argv):
    before, after = os.environ["BEFORE"], os.environ["AFTER"]
    if argv == ["scan"]:
        hit = (denylisted(pushed_text(before, after), os.environ["FACTORY_PRIVACY_DENYLIST"])
               or not identities_public(before, after))
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print(f"hit={str(hit).lower()}", file=output)
        print("privacy check failed" if hit else "privacy check passed")
    elif argv == ["identities"]:
        # ci-core on PRs and merge groups (coordinator 2026-12-16, #347: a laptop merge used a private address).
        # SHAs only: never print an address.
        bad = nonpublic(before, after)
        for sha in bad:
            print(f"::error::Commit {sha} needs a GitHub noreply author and committer address.")
        if bad:
            raise SystemExit(1)
        print("commit identities public")
    elif argv == ["revert"]:
        print(f"Opened revert #{revert(os.environ['GH_REPO'], before, after)}.")
    else:
        raise SystemExit("usage: privacy_scan scan|identities|revert")


if __name__ == "__main__":
    main(sys.argv[1:])
