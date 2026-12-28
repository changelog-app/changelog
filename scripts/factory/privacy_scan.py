"""Scan each push to main for private terms. A hit in its end result opens a halted revert PR, one only in an earlier
commit a halted issue: no revert takes text out of public history. Never print a match; `find` does, on his machine."""

import json
import os
import re
import subprocess
import sys
import time

from .health_cards import card
from .privacy import denylisted
from .watchdog import BOT_ID, READ_DELAYS, GitHubOperationError, api, timestamp, write_json

SHA = re.compile(r"[0-9a-f]{40}")
NOREPLY = re.compile(r"[^@\s]+@users\.noreply\.github\.com|noreply@github\.com")
# needs:decision: the owner's open asks are one label filter (owner 2026-12-22); closing the revert answers it.
LABELS = ["factory:halt", "factory:privacy", "needs:decision"]
TITLE = "Privacy check: your decision is needed"
ALERT = """The privacy check found something from your private list in a recent push to `main`. A later commit in the same push \
removed it, so it isn't in the current files. The older commit is still in the public history, where anyone can read it.

Nothing was undone, because restoring the earlier files wouldn't take the text out of the history.

While this issue is open, the factory pauses most of what it starts by itself: ideas for fixes and follow-ups, Mac builder \
runs, conflict fixes on the builder's pull requests and most updates of the project board. Pull requests still merge, and \
Copilot still gets newly planned ideas.

To see what it found, run this on your own computer in a checkout of `main`. `~/my-list.txt` stands for your private list, \
one term per line, kept outside the repository.

```sh
git pull
python3 -m scripts.factory.privacy_scan find ~/my-list.txt
```

It prints the date, commit and file of every match in the history, newest first. A short word found in a picture is often \
chance, because image data contains random letters. This issue is public, so keep the output to yourself.

Your options (only closing this issue lifts the stop, a reply doesn't):

A. It's harmless: close this issue.
B. It has to go: rewrite the history of `main`, then ask GitHub Support to remove the old commits. [GitHub's guide]\
(https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/removing-sensitive-data-from-a-repository) \
has the steps. Close this issue when it's done."""
READABLE = re.compile(r"[^\x00-\x1f\x7f\ufffd]{8,}")
EMPTY = "4b825dc642cb6eb9a060e54bf8d69288fbee4904"  # Git's empty tree: what a first commit starts from.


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


def added(before, after, *paths):
    """Added lines, in order."""
    # `>` marks added lines only: no file header or removed line starts with it.
    diff = git("--literal-pathspecs", "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--no-renames", "--text",
               "--unified=0", "--output-indicator-new=>", before, after, "--", *paths)
    return [content(line[1:]) for line in diff.split("\n") if line.startswith(">")]


def pushed_text(before, after):
    """Added lines, touched paths and commit messages of one pushed range."""
    if not (SHA.fullmatch(before) and SHA.fullmatch(after)) or set(before) == {"0"}:
        raise ValueError("Unsupported push range")
    paths = git("diff", "--name-only", "--no-renames", "-z", before, after, "--").split("\0")
    return "\n".join([*paths, git("log", "--format=%B", f"{before}..{after}"), *added(before, after)])


def commits(revisions):
    """(SHA, date, parents, message) of each commit, newest first."""
    for row in git("log", "--no-show-signature", "--format=%H %cs %P%n%B%x00", revisions, "--").split("\0")[:-1]:
        head, _, message = row.lstrip("\n").partition("\n")
        sha, date, *parents = head.split()
        yield sha, date, parents or [EMPTY], message


def touched(before, after, *paths):
    """{path: Git's status letter}"""
    parts = git("--literal-pathspecs", "diff", "--name-status", "--no-renames", "-z", before, after, "--", *paths).split("\0")
    return dict(zip(parts[1::2], parts[::2]))


def own(commit, parents, *paths):
    """New paths and added lines of one commit that none of its parents had. A merge's other text has commits of its own
    or was on main."""
    first, *rest = [touched(parent, commit, *paths) for parent in parents]
    if not any(all(path in other for other in rest) for path in first):
        return []
    lines, *others = [added(parent, commit, *paths) for parent in parents]
    others = [set(other) for other in others]
    return [*(path for path in first if all(state.get(path) == "A" for state in (first, *rest))),
            *(line for line in lines if all(line in other for other in others))]


def in_a_commit(before, after, denylist):
    """Whether a commit of the push has a private term that the end result doesn't have, in text that main didn't have
    before. Messages: `pushed_text`."""
    end, known = pushed_text(before, after), None
    denylist = "\n".join(term for term in denylist.splitlines() if term.strip() and not denylisted(end, term))
    if not denylist:
        return False
    for sha, _, parents, _ in commits(f"{before}..{after}"):
        text = own(sha, parents)
        if denylisted("\n".join(text), denylist):
            known = known or {*touched(EMPTY, before), *added(EMPTY, before)}
            # A known line without a term of its own stays: it may be half of one that spans two lines.
            if denylisted("\n".join(part for part in text if part not in known or not denylisted(part, denylist)), denylist):
                return True
    return False


def find(denylist):
    """For the owner's machine: every commit of main with a private term, and where in it."""
    found = 0
    for sha, date, parents, message in commits("origin/main"):
        places = ["commit message"] if denylisted(message, denylist) else []
        if denylisted("\n".join(own(sha, parents)), denylist):
            places += [path for path in touched(parents[0], sha)
                       if denylisted("\n".join(own(sha, parents, path)), denylist)] or ["across two files"]
        for place in places:
            found += 1
            print(date, sha, place, flush=True)
    print(f"Done, newest first. Places found: {found}.")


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


def alerted(repo, pushed):
    """An alert names no commit: that would point readers to the text. So any opened since this push covers it, also when
    the push is scanned again: `find` reads all of main."""
    return any("pull_request" not in row and row["user"]["id"] == BOT_ID
               and timestamp(row["created_at"]).timestamp() >= int(pushed)
               for row in api(f"repos/{repo}/issues?labels=factory%3Aprivacy&state=all&per_page=100", paginate=True))


def alert(repo, pushed):
    """One halted issue. A failed write may have arrived all the same: look before the next try."""
    for delay in READ_DELAYS:
        time.sleep(delay)
        if delay and alerted(repo, pushed):
            return
        try:
            write_json(f"repos/{repo}/issues", "POST", {"title": TITLE, "body": ALERT, "labels": LABELS})
            return
        except GitHubOperationError:
            continue
    raise RuntimeError("Privacy alert write failed")


def main(argv):
    if argv[:1] == ["find"] and len(argv) == 2 and "GITHUB_ACTIONS" not in os.environ:  # Its logs are public.
        with open(argv[1], encoding="utf-8") as terms:
            return find(terms.read())
    before, after = os.environ["BEFORE"], os.environ["AFTER"]
    if argv == ["scan"]:
        hit = (denylisted(pushed_text(before, after), os.environ["FACTORY_PRIVACY_DENYLIST"])
               or not identities_public(before, after))
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print(f"hit={str(hit).lower()}", file=output)
        print("privacy check failed" if hit else "privacy check passed")
    elif argv == ["commits"]:
        # This public log belongs to one push: same words with and without a hit, same reads, no traceback.
        repo, pushed = os.environ["GH_REPO"], os.environ["PUSHED"]
        try:
            done = alerted(repo, pushed)
            if in_a_commit(before, after, os.environ["FACTORY_PRIVACY_DENYLIST"]) and not done:
                alert(repo, pushed)
        except Exception:
            raise SystemExit("Commit check failed. Run it again.") from None
        print("Every commit read.")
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
        raise SystemExit("usage: privacy_scan scan|commits|identities|revert, or on your own machine: find FILE")


if __name__ == "__main__":
    main(sys.argv[1:])
