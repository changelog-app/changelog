"""Open one checked revert and one incident per merged PR; caller serializes by PR."""

import json
import os
import re
import subprocess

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


def prepare_branch(repo, branch, sha, *, can_push):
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
    ref = f"refs/heads/{branch}"
    if git("ls-remote", "--refs", "origin", ref):
        # Resume a push whose PR creation failed, but never adopt an unrelated branch.
        git("fetch", "--no-tags", "origin", ref)
        if git("show", "-s", "--format=%P %T", "FETCH_HEAD") != f"{base} {tree}":
            raise ValueError("unexpected recovery branch")
    else:
        commit = git("-c", f"user.name={WRITER}", "-c",
                     f"user.email={WRITER_ID}+{WRITER}@users.noreply.github.com",
                     "commit-tree", tree, "-p", base, "-m", f"Revert factory merge {sha}")
        if not can_push():
            return None
        git("push", f"--force-with-lease={ref}:", "origin", f"{commit}:{ref}")
    return True


def recover(repo, n, sha, url, workflow):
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
        "title": f"Factory smoke failed after #{n}: {workflow}",
        "body": f"{incident}\n\n`{workflow}` failed after #{n} merged.\n\n[Failing job]({url}).",
        "labels": ["bug"],
    }, issue=True)
    if bug["user"]["id"] != 41898282:
        raise ValueError("unexpected incident author")
    bug_path = f"issues/{bug['number']}"

    def note(message):
        live = api(repo, bug_path, issue=True)
        if not halted(live, api(repo, f"pulls/{n}")) and message not in live["body"]:
            api(repo, bug_path, method="PATCH", data={"body": live["body"] + "\n\n" + message}, issue=True)

    def clear():
        return not halted(api(repo, f"pulls/{n}"), api(repo, bug_path, issue=True))

    if was_revert:
        note("No automatic revert: the failing merge is itself a revert.")
        return
    if prior:
        pull = prior[0]
        if (not writer(pull["user"]) or stamp not in (pull["body"] or "").splitlines() or
                pull["head"]["ref"] != branch or pull["base"]["ref"] != "main" or
                (pull["head"]["repo"] or {}).get("full_name") != repo):
            raise ValueError("unverified prior revert")
    elif requested in bug["body"].splitlines() or "<!-- factory-smoke-revert-pr:v1:" in bug["body"]:
        # A lost create response or a renamed head cannot authorize a second PR.
        return
    else:
        if not clear():
            return
        created = prepare_branch(repo, branch, sha, can_push=clear)
        if created is None:
            return
        if not created:
            note("No revert PR opened: the change conflicts with current `main` or is already absent.")
            return
        if not clear():
            return
        note(requested)
        if requested not in api(repo, bug_path, issue=True)["body"].splitlines() or not clear():
            return
        pull = api(repo, "pulls", data={
            "title": f"Revert factory merge #{n} after smoke failure",
            "body": f"{stamp}\n\nReverts #{n}. [Failing job]({url}).\n\nFixes #{bug['number']}.",
            "head": branch, "base": "main",
        })
    if not writer(pull["user"]):
        raise ValueError("unexpected recovery PR author")
    note(f"Revert: #{pull['number']}.\n{reverted(pull['number'])}")
    if pull["state"] == "open" and not LABELS <= label_names(pull) and not halted(
            api(repo, f"pulls/{n}"), api(repo, bug_path, issue=True), api(repo, f"pulls/{pull['number']}")):
        existing = {label["name"] for label in api(repo, "labels?per_page=100", pages=True, issue=True)}
        for missing in sorted(LABELS - existing):
            api(repo, "labels", data={"name": missing, "color": "b60205"}, issue=True)
        assigned = api(repo, f"issues/{pull['number']}/labels", data={"labels": sorted(LABELS)}, issue=True)
        if not LABELS <= {label["name"] for label in assigned}:
            raise ValueError("missing recovery labels")


if __name__ == "__main__":
    recover(*(os.environ[k] for k in ("GH_REPO", "ORIGINAL_PR", "MERGE_SHA", "FAILURE_URL", "FAILED_WORKFLOW")))
