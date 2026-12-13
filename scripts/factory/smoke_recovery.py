"""Open one checked revert and one incident per merged PR; caller serializes by PR."""

import json
import os
import re
import subprocess
import sys

from .smoke_identity import LABELS, WRITER, WRITER_ID, writer


def command(args, *, data=None, token=None, check=True):
    env = os.environ.copy()
    if token:
        env["GH_TOKEN"] = os.environ[token]
    env.pop("ISSUE_TOKEN", None)
    result = subprocess.run(args, input=data, capture_output=True, text=True, env=env)
    if check and result.returncode:
        raise RuntimeError(f"{args[0]} {args[1]} failed ({result.returncode})")
    return result


def api(repo, path, *, data=None, method=None, pages=False, issue=False):
    args = ["gh", "api", f"repos/{repo}/{path}"]
    if pages:
        args += ["--paginate", "--slurp"]
    if data is not None:
        args += ["--method", method or "POST", "--input", "-"]
    result = command(args, data=json.dumps(data) if data is not None else None,
                     token="ISSUE_TOKEN" if issue else "GH_TOKEN")
    obj = json.loads(result.stdout)
    return [row for page in obj for row in page] if pages else obj


def git(*args):
    return command(["git", *args]).stdout.strip()


def label_names(row):
    return {entry["name"] for entry in row["labels"]}


def marker(n, sha):
    return f"<!-- factory-smoke-revert:v1:{n}:{sha} -->"


def reverted(n):
    return f"<!-- factory-smoke-revert-pr:v1:{n} -->"


def revert_metadata(pr, commit_message):
    body = pr["body"] or ""
    return (bool({"factory:revert", "revert"} & label_names(pr)) or
            re.search(r"(?:^|/)(?:smoke-)?revert[-/]", pr["head"]["ref"], re.I) or
            re.match(r"revert\b", pr["title"], re.I) or "<!-- factory-smoke-revert:" in body or
            re.search(r"^(?:Revert\b|Reverts (?:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[1-9][0-9]*\b|"
                      r"This reverts commit [0-9a-f]{7,40}\b)", commit_message + "\n" + body, re.I | re.M))


def halted(*rows):
    return any(row and "factory:halt" in label_names(row) for row in rows)


def prepare_branch(repo, branch, sha, *, can_push, expected=None):
    # A full main checkout is required. Never apply the reverse patch on main itself.
    command(["gh", "auth", "setup-git", "--hostname", "github.com"], token="GH_TOKEN")
    if git("remote", "get-url", "origin") not in (f"https://github.com/{repo}", f"https://github.com/{repo}.git"):
        raise ValueError("unexpected checkout origin")
    if git("status", "--porcelain", "--untracked-files=no"):
        raise ValueError("dirty checkout")
    git("fetch", "--no-tags", "origin", "refs/heads/main")
    base = git("rev-parse", "FETCH_HEAD")
    git("merge-base", "--is-ancestor", sha, base)
    parents = git("show", "-s", "--format=%P", sha).split()
    if len(parents) not in (1, 2):
        raise ValueError("unsupported parent count")
    ref = f"refs/heads/{branch}"
    existing = None
    if git("ls-remote", "--refs", "origin", ref):
        git("fetch", "--no-tags", "origin", ref)
        existing = git("rev-parse", "FETCH_HEAD")
        if expected and existing != expected:
            raise ValueError("reserved recovery head changed")
        previous = git("show", "-s", "--format=%P", existing).split()
        # Replay against its original main revision, never check out the recovery head.
        mainline = git("rev-list", "--first-parent", f"{sha}^1..{base}").splitlines()
        if len(previous) != 1 or previous[0] not in mainline or sha not in mainline:
            raise ValueError("unexpected recovery parent")
        base = previous[0]
    elif expected:
        raise ValueError("reserved recovery branch missing")
    git("switch", "--detach", base)
    args = ["git", "-c", "core.hooksPath=/dev/null", "revert", "--no-commit"]
    result = command([*args, *(["-m", "1"] if len(parents) == 2 else []), sha], check=False)
    if result.returncode:
        if not git("ls-files", "-u"):
            raise RuntimeError(f"git revert failed ({result.returncode})")
        git("revert", "--abort")
        return False
    tree = git("write-tree")
    if tree == git("rev-parse", "HEAD^{tree}"):
        return False
    if existing:
        if git("rev-parse", existing + "^{tree}") != tree:
            raise ValueError("unexpected recovery branch")
        return existing
    commit = git("-c", f"user.name={WRITER}", "-c",
                 f"user.email={WRITER_ID}+{WRITER}@users.noreply.github.com",
                 "commit-tree", tree, "-p", base, "-m", f"Revert factory merge {sha}")
    if not can_push():
        return None
    git("push", f"--force-with-lease={ref}:", "origin", f"{commit}:{ref}")
    return commit


def unused_request(repo, n, sha, body, requested):
    """Return a reserved head only when a lost create cannot account for any PR."""
    lines = body.splitlines()
    heads = [line for line in lines if line.startswith("<!-- factory-smoke-head:")]
    requests = [line for line in lines if line.startswith("<!-- factory-smoke-pr-request:")]
    if len(heads) != 1 or requests != [requested] or (requested, heads[0]) not in zip(lines, lines[1:]):
        return None
    head = re.fullmatch(r"<!-- factory-smoke-head:v1:([a-f0-9]{40}) -->", heads[0])
    if not head:
        return None
    # Head lookups miss renamed branches. Paginate every PR in creation order, including closed PRs.
    pulls = api(repo, "pulls?state=all&sort=created&direction=asc&per_page=100", pages=True)
    seen = set()
    for row in pulls:
        number = row.get("number")
        if type(number) is not int or number < 1 or number in seen:
            return None
        seen.add(number)
        if number == n and row.get("merge_commit_sha") != sha:
            return None
        if number > n:
            user_id = (row.get("user") or {}).get("id")
            if type(user_id) is not int or user_id < 1 or user_id == WRITER_ID:
                return None
    return head[1] if n in seen else None


def recover(repo, n, sha, url, workflow, *, incident_only=False):
    from .smoke import original_pr

    if (not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo) or
            not re.fullmatch(r"[1-9][0-9]*", n) or not re.fullmatch(r"[0-9a-f]{40}", sha) or
            not re.fullmatch(rf"https://github\.com/{re.escape(repo)}/actions/runs/[1-9][0-9]*/job/[1-9][0-9]*", url) or
            not re.fullmatch(r"(?:\.github/workflows/)?[A-Za-z0-9][A-Za-z0-9 _.()-]{0,100}", workflow)):
        raise ValueError("invalid recovery inputs")
    if not os.environ.get("GH_TOKEN") or not os.environ.get("ISSUE_TOKEN"):
        raise ValueError("missing recovery credential")
    if original_pr(repo, sha) != int(n):
        return
    pr = api(repo, f"pulls/{n}")
    if (pr["number"] != int(n) or pr["state"] != "closed" or not pr["merged"] or
            pr["merge_commit_sha"] != sha or pr["base"]["ref"] != "main" or
            pr["base"]["repo"]["full_name"] != repo or halted(pr)):
        return
    was_revert = revert_metadata(pr, git("show", "-s", "--format=%B", sha))

    stamp = marker(n, sha)
    incident = f"<!-- factory-smoke-bug:v1:{n} -->"
    requested = f"<!-- factory-smoke-pr-request:v1:{n}:{sha} -->"
    branch = f"fix/smoke-revert-{n}"
    # Scan all states. Search indexing and open-only lists lose closed or fresh receipts.
    issues = api(repo, "issues?state=all&creator=github-actions%5Bbot%5D&per_page=100", pages=True, issue=True)
    receipts = [row for row in issues if "pull_request" not in row and row["user"]["id"] == 41898282
                and (row["body"] or "").startswith("<!-- factory-smoke-bug:v1:")]
    was_revert = was_revert or any(reverted(n) in row["body"].splitlines() for row in receipts)
    bugs = [row for row in receipts if row["body"].splitlines()[0] == incident]
    owner = repo.split("/")[0]
    prior = api(repo, f"pulls?state=all&head={owner}:{branch}&per_page=100", pages=True)
    if len(bugs) > 1 or len(prior) > 1:
        raise ValueError("ambiguous recovery records")
    if halted(*bugs, *prior):
        return
    bug = bugs[0] if bugs else api(repo, "issues", data={
        "title": f"Factory smoke could not verify #{n}: {workflow}",
        "body": f"{incident}\n\nSmoke could not verify merge #{n} while checking `{workflow}`.\n\n[Failing job]({url}).",
        "labels": ["bug"],
    }, issue=True)
    if bug["user"]["id"] != 41898282:
        raise ValueError("unexpected incident author")
    if incident_only:
        return
    bug_path = f"issues/{bug['number']}"

    def note(message):
        live = api(repo, bug_path, issue=True)
        if not halted(live, api(repo, f"pulls/{n}")) and message not in live["body"]:
            api(repo, bug_path, method="PATCH", data={"body": live["body"] + "\n\n" + message}, issue=True)

    def clear():
        return not halted(api(repo, f"pulls/{n}"), api(repo, bug_path, issue=True))

    if was_revert:
        note("No automatic revert: this merge is itself a revert.")
        return
    if prior:
        pull = prior[0]
        if (not writer(pull["user"]) or stamp not in (pull["body"] or "").splitlines() or
                pull["head"]["ref"] != branch or pull["base"]["ref"] != "main" or
                (pull["head"]["repo"] or {}).get("full_name") != repo):
            raise ValueError("unverified prior revert")
    elif "<!-- factory-smoke-revert-pr:v1:" in bug["body"]:
        return
    else:
        if not clear():
            return
        reserved = None
        if "<!-- factory-smoke-pr-request:" in bug["body"] or "<!-- factory-smoke-head:" in bug["body"]:
            reserved = unused_request(repo, int(n), sha, bug["body"], requested)
            if not reserved:
                return
        created = prepare_branch(repo, branch, sha, can_push=clear, expected=reserved)
        if created is None:
            return
        if not created:
            note("No revert PR opened: the change conflicts with current `main` or is already absent.")
            return
        if not clear():
            return
        intent = f"{requested}\n<!-- factory-smoke-head:v1:{created} -->"
        if not reserved:
            note(intent)
        if intent not in api(repo, bug_path, issue=True)["body"] or not clear():
            return
        pull = api(repo, "pulls", data={
            "title": f"Revert factory merge #{n} after smoke failure",
            "body": f"{stamp}\n\nReverts #{n}. [Failing job]({url}).\n\nFixes #{bug['number']}.",
            "head": branch, "base": "main",
        })
    if not writer(pull["user"]):
        raise ValueError("unexpected recovery PR author")
    note(f"Revert: #{pull['number']}.\n{reverted(pull['number'])}")
    if pull["state"] == "open" and not LABELS <= label_names(pull):
        live = api(repo, f"pulls/{pull['number']}")
        record = api(repo, bug_path, issue=True)
        if live["state"] != "open" or halted(api(repo, f"pulls/{n}"), record, live):
            return
        if f"<!-- factory-smoke-head:v1:{live['head']['sha']} -->" not in record["body"].splitlines():
            raise ValueError("recovery head changed before labeling")
        existing = {label["name"] for label in api(repo, "labels?per_page=100", pages=True, issue=True)}
        for missing in sorted(LABELS - existing):
            try:
                api(repo, "labels", data={"name": missing, "color": "b60205"}, issue=True)
            except RuntimeError:
                # Another original PR may have created the repository label concurrently.
                if api(repo, f"labels/{missing}", issue=True)["name"] != missing:
                    raise
        assigned = api(repo, f"issues/{pull['number']}/labels", data={"labels": sorted(LABELS)}, issue=True)
        if not LABELS <= {label["name"] for label in assigned}:
            raise ValueError("missing recovery labels")


def main(args):
    if args not in ([], ["incident"]):
        raise ValueError("unexpected smoke recovery arguments")
    recover(*(os.environ[k] for k in ("GH_REPO", "ORIGINAL_PR", "MERGE_SHA", "FAILURE_URL", "FAILED_WORKFLOW")),
            incident_only=bool(args))


if __name__ == "__main__":
    main(sys.argv[1:])
