"""First-attempt XCTest failures in ci-ios shards, even when XCTest's retry passed (factory review 2026-12-18).

Retries hide repeats. In the 24 h before #406, 72 failed attempts cost 571 min of shard test time; the costliest
site (TodayLayoutEvidence.swift:131, 40 min in 7 attempts) surfaced only by hand-reading logs. One #147 line per
UTC day names the costliest sites; the job summary lists every attempt (test, mode, minutes, SHA, run).
"""

from collections import defaultdict
from datetime import datetime, timedelta, timezone
import json
import os
import re

from .watchdog import BOT_ID, GitHubOperationError, api, read, write_json

STATUS, SHARDS = 147, ("ci-ios-test", "ci-ios-screens")
CASE = re.compile(r"Test Case '-\[[\w.]+ (\w+)\]' (started|failed|passed)(?: \(([\d.]+) seconds\))?")
SITE = re.compile(r"/([\w+]+\.swift):(\d+): error: -\[[\w.]+ (\w+)\]")
MODES = (("NightAX", "night-ax"), ("IncreasedContrast", "contrast"), ("Dark", "dark"), ("Night", "night"))


def attempts(log):
    """[(test, seconds, site)] per failed attempt in one shard log; site = File.swift:line of its first error."""
    out, first = [], {}
    for line in log.splitlines():
        if (m := SITE.search(line)) and m[3] not in first:
            first[m[3]] = f"{m[1]}:{m[2]}"
        if m := CASE.search(line):
            if m[2] == "started":
                first.pop(m[1], None)
            elif m[2] == "failed":
                out.append((m[1], float(m[3]), first.pop(m[1], "unknown site")))
    return out


def mode(test):
    return next((name for suffix, name in MODES if test.endswith(suffix)), "light")


def collect(repo, now):
    """Failed attempts in ci.yml shard jobs (every run attempt) created in the last 24 h, and the job count."""
    since = (now - timedelta(hours=24)).strftime("%Y-%m-%dT%H:%M:%SZ")
    pages = json.loads(read("--paginate", "--slurp", f"repos/{repo}/actions/workflows/ci.yml/runs?created=%3E%3D{since}&per_page=100"))
    rows, jobs = [], 0
    for run in (r for page in pages for r in page["workflow_runs"]):
        for job in api(f"repos/{repo}/actions/runs/{int(run['id'])}/jobs?filter=all&per_page=100")["jobs"]:
            if job["name"] not in SHARDS or not job.get("runner_name") or job["conclusion"] not in ("success", "failure", "cancelled"):
                continue
            try:
                log = read("--allow-escape-sequences", f"repos/{repo}/actions/jobs/{int(job['id'])}/logs")
            except GitHubOperationError as error:
                if str(error) != "HTTP 404":
                    raise
                continue  # A job cancelled early can have no log (run 51004991336, 12-22 reopen).
            jobs += 1
            rows += [{"test": test, "mode": mode(test), "seconds": seconds, "site": site, "sha": run["head_sha"][:7],
                      "run": run["id"], "event": run["event"]} for test, seconds, site in attempts(log)]
    return rows, jobs


def line(rows, jobs, day):
    sites = defaultdict(list)
    for row in rows:
        sites[(row["site"], row["test"])].append(row["seconds"])
    top = sorted(sites.items(), key=lambda kv: -sum(kv[1]))[:3]
    text = (f"First-attempt XCTest failures, 24 h: {len(rows)} in {jobs} ci-ios shard jobs, "
            f"{round(sum(r['seconds'] for r in rows) / 60)} test-min.")
    if top:
        text += " Costliest: " + "; ".join(f"`{site}` {test} ×{len(s)}, {round(sum(s) / 60)} min" for (site, test), s in top) + "."
    return f"{text}\n\n<!-- factory-flakes:v1:{day} -->"


def main():
    repo, now = os.environ["GH_REPO"], datetime.now(timezone.utc)
    day = now.date().isoformat()
    comments = api(f"repos/{repo}/issues/{STATUS}/comments?since={day}T00:00:00Z&per_page=100", paginate=True)
    if any(c["user"]["id"] == BOT_ID and f"<!-- factory-flakes:v1:{day} -->" in c["body"] for c in comments):
        return print("Already reported today.")
    rows, jobs = collect(repo, now)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a", encoding="utf-8") as out:
            out.write("| test | mode | min | site | SHA | run |\n|---|---|---|---|---|---|\n")
            out.writelines(f"| {r['test']} | {r['mode']} | {r['seconds'] / 60:.1f} | {r['site']} | {r['sha']} | {r['run']} |\n"
                           for r in rows)
    write_json(f"repos/{repo}/issues/{STATUS}/comments", "POST", {"body": line(rows, jobs, day)})


if __name__ == "__main__":
    main()
