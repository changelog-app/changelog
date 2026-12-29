"""Shared GitHub operations for main-only factory jobs. Reads back off on limits; writes run once."""

from datetime import datetime
import json
import os
import re
import subprocess
import time


BOT_ID = 41898282
# Bot log (owner 2026-12-22: #147 Factory status retired). Closed #84 (the old autonomy gate) keeps machine-read lines:
# gate verdicts, drill stages, daily flakes, coordinator notes. Nothing there needs the owner.
LOG = 84
COPILOT_ID = 198982749
DEPENDABOT_ID = 49699333
# The lines of a pull request that name its issues: the keyword comes first, a sentence may follow, as GitHub reads them
# (#749 waited on `Fixes #736. The plan's one-word fix.`).
NAMES = r"(?im)^\s*(?:- )?(?:fix(?:es|ed)?|clos(?:e|es|ed)|resolv(?:e|es|ed)%s) +#([1-9]\d*)\b"
FIXES, LINKS = re.compile(NAMES % ""), re.compile(NAMES % "|part of")
PART = re.compile(r"(?im)^\s*(?:- )?part of +#([1-9]\d*)\b")
PART_LINE = re.compile(r"(?im)^\s*(?:- )?part of +#([1-9]\d*)[. \t]*$")  # Nothing else on it.


def timestamp(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


class GitHubOperationError(RuntimeError):
    pass


READ_DELAYS = (0, 10, 60)
RETRYABLE = re.compile(r"\bHTTP (?:403|429|5\d\d)\b|rate limit|abuse detection", re.I)


def command(argv, **kwargs):
    """One gh operation, never replayed: a lost response may still have written."""
    if argv[0] != "gh" or "--paginate" in argv:
        raise ValueError("expected a single gh operation")
    env = os.environ.copy()
    env.pop("GH_DEBUG", None)
    try:
        return subprocess.run(argv, env=env, timeout=90, **kwargs)
    except subprocess.TimeoutExpired:
        raise GitHubOperationError("GitHub request timed out") from None  # argv may hold a payload
    except subprocess.CalledProcessError:
        raise GitHubOperationError("GitHub operation failed") from None


def failure(stderr):
    match = re.search(r"\bHTTP [1-5]\d\d\b", stderr)
    return GitHubOperationError(match[0] if match else "GitHub API request failed")


def newest(runs):
    """Newest check run per (name, app) across check suites, as GitHub judges a required check. `filter=latest` only
    dedups within a suite: a close/reopen keeps the old suites' red runs on the same head (#553, #549 2026-12-22)."""
    latest = {}
    for r in runs:
        key = (r["name"], r["app"]["id"])
        if key not in latest or r["id"] > latest[key]["id"]:
            latest[key] = r
    return list(latest.values())


def read(*args):
    """GET with bounded backoff on rate limits and server errors only."""
    for delay in READ_DELAYS:
        time.sleep(delay)
        result = subprocess.run(["gh", "api", *args], env={k: v for k, v in os.environ.items() if k != "GH_DEBUG"},
                                capture_output=True, text=True, timeout=90)
        if result.returncode == 0:
            return result.stdout
        if not RETRYABLE.search(result.stderr):
            break
    raise failure(result.stderr)


def run(*args, allowed=(0,), input_data=None):
    if args[:3] == ("api", "--paginate", "--slurp") and len(args) == 4 or args[:1] == ("api",) and not args[1].startswith("-") and (
        len(args) == 2 or len(args) == 4 and args[2] == "--jq"
    ):
        return read(*args[1:])
    result = command(["gh", *args], input=input_data, capture_output=True, text=True)
    if result.returncode not in allowed:
        raise failure(result.stderr)
    return result.stdout


def api_pages(path):
    pages = json.loads(read("--paginate", "--slurp", path))
    if not isinstance(pages, list):
        raise ValueError("Invalid response pages")
    yield from pages


def api(path, *, paginate=False):
    if not paginate:
        return json.loads(run("api", path))
    rows = []
    for page in api_pages(path):
        if not isinstance(page, list):
            raise ValueError("Invalid response page")
        rows.extend(page)
    return rows


def write(path, *args):
    run("api", "--method", "POST", path, *args)


def write_json(path, method, body):
    return run("api", "--method", method, path, "--input", "-", input_data=json.dumps(body))
