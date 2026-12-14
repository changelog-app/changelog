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
FAILED = {"failure", "startup_failure", "timed_out"}
PROBES = {
    "factory-controller.yml": {"assign", "enable", "decisions-probe", "report-probe"},
    "factory-canary.yml": {"hashes", "smoke"},
    "factory-planner.lock.yml": {"deduplicate"},
    "factory-smoke.yml": {"detect"},
    "factory-trusted-checks.yml": {"smoke_evaluate", "publish"},
}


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


def inventory():
    actual = {p.name for p in WORKFLOWS.glob("factory-*") if p.suffix in (".yml", ".yaml")}
    if PROBES.keys() != actual:
        raise ValueError("Smoke inventory differs from factory workflows")


def factory_merge(sha):
    if not re.fullmatch("[0-9a-f]{40}", sha):
        raise ValueError("Invalid merge SHA")
    paths = subprocess.check_output(["git", "diff", "--no-renames", "--name-only", "-z", sha + "^1", sha, "--"])
    return any(path.startswith(PREFIXES) for path in paths.split(b"\0"))


def original_pr(repo, sha, attempts=7):
    if not factory_merge(sha):
        return None
    # The commit-to-PR index lags a fresh merge. An empty answer is not evidence yet.
    for attempt in range(attempts):
        if number := merged_pr(repo, sha):
            return number
        if attempt + 1 < attempts:
            time.sleep(10)
    return None


def merge_commit(repo, number):
    """API 2026-03-10 omits merge_commit_sha; GraphQL still binds a PR to its merge commit."""
    owner, name = repo.split("/")
    query = ("query($o:String!,$r:String!,$n:Int!){repository(owner:$o,name:$r){"
             "pullRequest(number:$n){merged baseRefName mergeCommit{oid}}}}")
    pr = json.loads(subprocess.run(
        ["gh", "api", "graphql", "-f", "query=" + query, "-f", "o=" + owner, "-f", "r=" + name, "-F", f"n={number}"],
        check=True, stdout=subprocess.PIPE, text=True, timeout=30,
    ).stdout)["data"]["repository"]["pullRequest"]
    return (pr["mergeCommit"] or {}).get("oid") if pr["merged"] and pr["baseRefName"] == "main" else None


def merged_pr(repo, sha):
    matches = set()
    for page in api(repo, f"commits/{sha}/pulls?per_page=100", pages=True):
        for pr in page:
            if (pr.get("merged_at") and pr["base"]["ref"] == "main" and pr["base"]["repo"]["full_name"] == repo
                    and merge_commit(repo, pr["number"]) == sha):
                matches.add(pr["number"])
    if len(matches) > 1:
        raise ValueError("Ambiguous merged PR")
    return next(iter(matches), None)


def jobs(repo, run):
    return [job for page in api(repo, f"actions/runs/{run}/attempts/1/jobs?per_page=100", pages=True)
            for job in page["jobs"]]


def job_url(repo, run, job):
    return f"https://github.com/{repo}/actions/runs/{int(run)}/job/{int(job['id'])}"


def output(key, value):
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        print(f"{key}={value}", file=out)


def probe(repo, sha, deadline):
    inventory()
    pending = {}
    failures = []
    for name in PROBES:
        try:
            response = api(repo, f"actions/workflows/{name}/dispatches", data={"ref": "main", "inputs": {"dry_run": True}})
            run = response["workflow_run_id"]
            if type(run) is not int or run <= 0 or run in pending:
                raise ValueError("Missing or repeated dispatch receipt")
            pending[run] = name
        except subprocess.CalledProcessError as error:
            # A rejected workflow on the same protected revision is evidence.
            # An ambiguous transport failure is not. Never replay a dispatch.
            try:
                status = str(json.loads(error.stdout)["status"])
            except (TypeError, KeyError, ValueError):
                status = ""
            rejected = status in {"404", "422"} and api(repo, "git/ref/heads/main")["object"]["sha"] == sha
            failures.append((name, None, rejected))
        except (KeyError, ValueError, subprocess.SubprocessError):
            failures.append((name, None, False))
    while pending and not any(verified for _, _, verified in failures) and time.monotonic() < deadline:
        for run, name in list(pending.items()):
            try:
                result = api(repo, f"actions/runs/{run}")
            except (ValueError, subprocess.SubprocessError):
                continue  # Reads may be retried until the deadline.
            if (result["head_sha"] != sha or result["event"] != "workflow_dispatch" or result["run_attempt"] != 1
                    or (result.get("head_repository") or {}).get("full_name") != repo
                    or result["path"] != f".github/workflows/{name}" or result["head_branch"] != "main"):
                # GitHub dispatch accepts a branch or tag, not a commit SHA.
                # A concurrent main push is not evidence against this merge.
                del pending[run]
                failures.append((name, None, False))
                continue
            if result["status"] != "completed":
                continue
            try:
                children = jobs(repo, run)
            except (ValueError, subprocess.SubprocessError):
                continue
            del pending[run]
            failed_job = next((job for job in children if job["conclusion"] in FAILED), None)
            bad = failed_job or next((job for job in children if job["conclusion"] not in ("success", "skipped")), None)
            successful = {job["name"] for job in children if job["conclusion"] == "success"}
            missing = PROBES[name] - successful
            if bad or result["conclusion"] != "success" or missing:
                skipped = next((job for job in children if job["name"] in missing and job["conclusion"] == "skipped"), None)
                verified = (result["conclusion"] in FAILED or failed_job is not None
                            or (result["conclusion"] == "success" and skipped is not None))
                evidence = bad or skipped
                failures.append((name, job_url(repo, run, evidence) if evidence else None, verified))
        if pending and not any(verified for _, _, verified in failures):
            time.sleep(10)
    if failures or pending:
        name, url, verified = max(failures, key=lambda failure: failure[2]) if failures else (
            next(iter(pending.values())), None, False)
        output("failed_workflow", name)
        if url:
            output("failure_url", url)
        if verified:
            output("verified_failure", "true")
        raise RuntimeError(f"No successful smoke result for {name}")


def main(command):
    repo = os.environ["GITHUB_REPOSITORY"]
    sha = os.environ["GITHUB_SHA"]
    if command == "detect":
        number = original_pr(repo, sha)
        if number is not None:
            output("original_pr", int(number))
    elif command == "inventory":
        inventory()
    elif command == "probe":
        probe(repo, sha, time.monotonic() + 15 * 60)
    else:
        raise ValueError("Unknown smoke command")


if __name__ == "__main__":
    main(sys.argv[1])
