"""Reconcile live PR state. Bot handles stops; owner credential only starts repairs."""

from datetime import datetime, timezone
import json
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile

from scripts import mac_builder
from scripts.ci_paths import built, hit
from . import guardrail_report, parking
from .assignment import SOURCE
from .watchdog import api, read, write_json

SHA = re.compile(r"[a-f0-9]{40}")


def positive(n):
    if type(n) is not int or n <= 0:
        raise ValueError("Invalid GitHub number")
    return n


def inspect(rows, operation):
    for row in rows:
        try:
            operation(row)
        except (KeyError, ValueError, TypeError, RuntimeError, OSError) as error:
            number = row.get("number") if isinstance(row, dict) else None
            item = f"#{number}" if type(number) is int and number > 0 else "item"
            print(f"::warning::Skipping unverifiable {item} ({type(error).__name__}).")


def for_mac(request, pr, repo):
    """The builder's pull request in conflict with `main`: [number, its commit, `main`'s, whether the Mac builder solves that]. It does if
    both changed an app source file (ADR 0026), else Copilot."""
    if not built(pr) or request("GET", f"pulls/{positive(pr['number'])}")["mergeable_state"] != "dirty":
        return None
    head, base = pr["head"]["sha"], request("GET", "commits/main")["sha"]
    try:
        with tempfile.TemporaryDirectory() as store:
            _, files, _, wrong = mac_builder.merge(mac_builder.history(repo, Path(store), head, base), head, base)
    except subprocess.SubprocessError:
        raise RuntimeError("Git could not merge") from None  # The next pass tries again.
    return [pr["number"], head, base, not wrong and any(hit(path, SOURCE) for path in files)]


def main(mode):
    if os.environ.get("GITHUB_REF") != "refs/heads/main" or os.environ.get("GITHUB_RUN_ATTEMPT") != "1":
        raise ValueError("Untrusted controller invocation")
    repo = os.environ["GITHUB_REPOSITORY"]
    root = f"repos/{repo}"
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not all(isinstance(s, str) and s for s in allowed):
        raise ValueError("Invalid factory author allowlist")
    if mode == "plan":
        from . import planner_recovery
        now = datetime.now(timezone.utc)
        # Owner 2026-12-22: a reopened shelved idea re-plans from scratch, in this same pass.
        inspect(api(root + "/issues?state=open&labels=shelved&per_page=100", paginate=True),
                lambda issue: parking.revive(repo, issue, {s.casefold() for s in allowed}))
        inspect(api(root + "/issues?state=open&per_page=100", paginate=True),
                lambda issue: planner_recovery.reconcile(repo, issue, now, frozenset(allowed), api, write_json))
        return
    if mode != "stop":
        raise ValueError("Invalid controller mode")
    def request(method, path, body=None):
        return api(f"{root}/{path}") if method == "GET" else write_json(f"{root}/{path}", method, body)
    if os.environ.get("GITHUB_EVENT_NAME") in {"schedule", "workflow_dispatch", "issues"}:
        inspect(api(root + "/issues?state=open&labels=factory%3Aparked&per_page=100", paginate=True),
                lambda issue: parking.resume(repo, issue, {s.casefold() for s in allowed}))
    inspect(api(root + "/issues?state=open&labels=factory%3Aparked&per_page=100", paginate=True),
            lambda item: parking.resume_pr(repo, item))
    inspect(api(root + "/issues?state=open&labels=factory%3Astalled&per_page=100", paginate=True),
            lambda item: parking.resume_stalled(repo, item))
    checked, conflicts = [], []
    def stop(pr):
        if not guardrail_report.eligible(pr, repo, allowed):
            # A parked recovery head still gets its runner-starved jobs re-run (#605, 2026-12-23).
            guardrail_report.rerun_parked(request, pr, repo, allowed)
            return
        def log(job):
            return read("--allow-escape-sequences", f"{root}/actions/jobs/{positive(job)}/logs")
        n, head = positive(pr["number"]), pr["head"]["sha"]
        # A compile failure is no red round, but it gets its fix round. A stalled PR is judged below.
        stalled = any(label["name"] == guardrail_report.STALLED for label in pr["labels"])
        if SHA.fullmatch(head) and not stalled and guardrail_report.uncompiled(repo, head, log):
            hold = "compile"
        else:
            hold = guardrail_report.reconcile_red(request, pr, repo, allowed, log)
        if SHA.fullmatch(head):
            # Held (CI infra or a known flake): repair starts no round for it. `compile` still gets one, `running`
            # only for a red ci-core.
            checked.append([n, head, hold] if hold else [n, head])
            conflicts.extend(filter(None, [for_mac(request, pr, repo)]))  # Last: a failure here holds up nothing else.
    inspect(api(root + "/pulls?state=open&base=main&per_page=100", paginate=True), stop)
    try:
        guardrail_report.rerun_main(request)
    except (KeyError, ValueError, TypeError, RuntimeError, OSError) as error:
        print(f"::warning::Main CI re-run check skipped ({type(error).__name__}).")
    if checked and os.environ.get("CHECK_REPAIR_HEALTH") == "true":
        with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
            print("checked=" + json.dumps(checked, separators=(",", ":")), file=output)
            if conflicts:
                print("conflicts=" + json.dumps(conflicts, separators=(",", ":")), file=output)


if __name__ == "__main__":
    main(sys.argv[1])
