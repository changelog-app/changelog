"""Shared GitHub operations for main-only factory jobs. Reads back off on limits; writes run once."""

from datetime import datetime, timezone
import json
import os
import re
import subprocess
import time


BOT_ID = 41898282
COPILOT_ID = 198982749
DEPENDABOT_ID = 49699333


def timestamp(value):
    return datetime.fromisoformat(value.replace("Z", "+00:00"))


def metric(action, number=None):
    event = {"version": 1, "action": action, "time": datetime.now(timezone.utc).isoformat()}
    if number is not None:
        event["number"] = number
    print("factory-metric:v1 " + json.dumps(event), flush=True)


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
