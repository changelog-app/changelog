"""Dispatch once, then observe only the returned runs for the merged revision."""

import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time


WORKFLOWS = Path(__file__).resolve().parents[2] / ".github/workflows"
PREFIXES = (b".github/workflows/factory-", b"scripts/factory/", b".github/factory/")


def api(repo, route, *, data=None, pages=False):
    args = ["gh", "api", "-H", "X-GitHub-Api-Version: 2026-03-10"]
    if pages:
        args += ["--paginate", "--slurp"]
    if data is not None:
        args += ["--method", "POST", "--input", "-"]
    return json.loads(subprocess.run(
        [*args, f"repos/{repo}/{route}"], input=json.dumps(data) if data is not None else None,
        check=True, stdout=subprocess.PIPE, text=True, timeout=30,
    ).stdout)


def inventory(names):
    actual = {p.name for p in WORKFLOWS.glob("factory-*") if p.suffix in (".yml", ".yaml")}
    if not names or sorted(names) != sorted(actual):
        raise ValueError("Smoke inventory differs from factory workflows")


def factory_merge(sha):
    if not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("Invalid merge SHA")
    paths = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", sha + "^1", sha, "--"])
    return any(path.startswith(PREFIXES) for path in paths.split(b"\0"))


def original_pr(repo, sha):
    if not factory_merge(sha):
        return None
    matches = {pr["number"] for page in api(repo, f"commits/{sha}/pulls?per_page=100", pages=True)
               for pr in page if pr.get("merged_at") and pr["merge_commit_sha"] == sha
               and pr["base"]["ref"] == "main" and pr["base"]["repo"]["full_name"] == repo}
    if len(matches) > 1:
        raise ValueError("Ambiguous merged PR")
    return next(iter(matches), None)


def jobs(repo, run):
    return [job for page in api(repo, f"actions/runs/{run}/jobs?per_page=100", pages=True)
            for job in page["jobs"]]


def job_url(repo, run, job):
    return f"https://github.com/{repo}/actions/runs/{int(run)}/job/{int(job['id'])}"


def output(key, value):
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print(f"{key}={value}", file=out)


def probe(repo, sha, names, deadline):
    inventory(names)
    pending = {}
    failures = []
    for name in names:
        try:
            response = api(repo, f"actions/workflows/{name}/dispatches", data={"ref": "main", "inputs": {"dry_run": True}})
            run = response["workflow_run_id"]
            if type(run) is not int or run <= 0 or run in pending:
                raise ValueError("Missing or repeated dispatch receipt")
            pending[run] = name
        except (KeyError, ValueError, subprocess.SubprocessError):
            failures.append((name, None))
    while pending and not failures and time.monotonic() < deadline:
        for run, name in list(pending.items()):
            result = api(repo, f"actions/runs/{run}")
            if (result["head_sha"] != sha or result["event"] != "workflow_dispatch"
                    or result["path"] != f".github/workflows/{name}" or result["head_branch"] != "main"):
                # GitHub dispatch accepts a branch or tag, not a commit SHA.
                # A concurrent main push is not evidence against this merge.
                output("unattributed", "true")
                raise ValueError("Dispatch receipt does not identify the merged revision")
            if result["status"] != "completed":
                continue
            del pending[run]
            children = jobs(repo, run)
            bad = next((job for job in children if job["conclusion"] not in ("success", "skipped")), None)
            if bad or result["conclusion"] != "success" or not any(job["conclusion"] == "success" for job in children):
                failures.append((name, job_url(repo, run, bad) if bad else None))
        if pending and not failures:
            time.sleep(10)
    if failures or pending:
        name, url = failures[0] if failures else (next(iter(pending.values())), None)
        if not url and api(repo, "git/ref/heads/main")["object"]["sha"] != sha:
            output("unattributed", "true")
        output("failed_workflow", name)
        if url:
            output("failure_url", url)
        raise RuntimeError(f"No successful smoke result for {name}")


def main(command):
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = os.environ["GITHUB_SHA"]
    if command == "detect":
        number = original_pr(repo, sha)
        if number is not None:
            output("original_pr", int(number))
    elif command == "inventory":
        inventory(os.environ["SMOKE_WORKFLOWS"].split())
    elif command == "probe":
        probe(repo, sha, os.environ["SMOKE_WORKFLOWS"].split(), time.monotonic() + 15 * 60)
    else:
        raise ValueError("Unknown smoke command")


if __name__ == "__main__":
    main(sys.argv[1])
