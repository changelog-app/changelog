#!/usr/bin/env python3
"""Real-app baseline for HTML mockups (owner 2026-12-21, ADR 0020): newest green `main` CI screenshots.

python3 scripts/design/baseline.py [dest]   (default docs/design/mockups/baseline, gitignored)

Downloads the `quick-log-screenshots` and `quick-log-screenshots-screens` artifacts of the newest successful CI run on
`main` (synthetic data; the full suite renders light, dark, AX and widgets) and flattens their PNGs into dest.
Writes dest/SOURCE.json {"run", "sha", "created_at"}; copy it into each round.json as `baseline`. Copilot setup steps
run this before the agent firewall. Never fails the caller: no artifact → SOURCE.json says "unavailable".
"""

import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import zipfile

ARTIFACTS = ("quick-log-screenshots", "quick-log-screenshots-screens")
DEFAULT = Path(__file__).resolve().parents[2] / "docs/design/mockups/baseline"
LIMIT = 400 * 1024 * 1024


def gh(*args, raw=False):
    out = subprocess.run(["gh", "api", *args], capture_output=True, check=True, timeout=300).stdout
    return out if raw else json.loads(out)


def newest(repo):
    """Newest successful `main` CI run with its screenshots: (run, {name: artifact id}). The full suite needs a second Mac, and
    so has the second artifact, only when its lists are long (ADR 0025)."""
    found = {}
    for name in ARTIFACTS:
        rows = gh(f"repos/{repo}/actions/artifacts?name={name}&per_page=50")["artifacts"]
        for a in rows:
            run = a.get("workflow_run") or {}
            if not a["expired"] and run.get("head_branch") == "main" and run.get("id"):
                found.setdefault(run["id"], {})[name] = a["id"]
    for run_id in sorted(found, reverse=True):
        if ARTIFACTS[0] not in found[run_id]:
            continue
        run = gh(f"repos/{repo}/actions/runs/{run_id}")
        if (run["conclusion"] == "success" and run["head_branch"] == "main" and run["path"] == ".github/workflows/ci.yml"
                and re.fullmatch(r"[a-f0-9]{40}", run["head_sha"])):
            return run, found[run_id]
    return None, None


def fetch(repo, dest):
    run, ids = newest(repo)
    if not run:
        return {"unavailable": "no successful main CI run with screenshot artifacts"}
    shutil.rmtree(dest, ignore_errors=True)
    dest.mkdir(parents=True)
    count = 0
    for name in ids:
        blob = gh(f"repos/{repo}/actions/artifacts/{ids[name]}/zip", raw=True)
        with zipfile.ZipFile(io.BytesIO(blob)) as z:
            for info in z.infolist():
                base = Path(info.filename).name
                if info.is_dir() or not re.fullmatch(r"[a-z0-9][a-z0-9-]*\.png", base) or info.file_size > LIMIT:
                    continue
                (dest / base).write_bytes(z.read(info))
                count += 1
    return {"run": run["id"], "sha": run["head_sha"], "created_at": run["created_at"], "images": count}


def main(argv):
    dest = Path(argv[0]) if argv else DEFAULT
    repo = os.environ.get("GITHUB_REPOSITORY") or "changelog-app/changelog"
    try:
        source = fetch(repo, dest)
    except (OSError, ValueError, KeyError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        source = {"unavailable": type(error).__name__}
    dest.mkdir(parents=True, exist_ok=True)
    (dest / "SOURCE.json").write_text(json.dumps(source, indent=2) + "\n")
    if "unavailable" in source:
        print(f"Baseline: unavailable ({source['unavailable']}); set round.json baseline to \"unavailable\".")
    else:
        print(f"Baseline: {source['images']} screenshots from main {source['sha'][:7]} (run {source['run']}).")


if __name__ == "__main__":
    main(sys.argv[1:])
