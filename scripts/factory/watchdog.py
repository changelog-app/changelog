"""Shared GitHub operations for main-only factory jobs. Never retry mutations."""

from datetime import datetime, timezone
import json
import re
import subprocess

from .sweep_transport import transport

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


def run(*args, allowed=(0,), input_data=None):
    if args[:3] == ("api", "--paginate", "--slurp") and len(args) == 4:
        return json.dumps(list(api_pages(args[3])))
    if args[:1] == ("api",) and not args[1].startswith("-") and (
        len(args) == 2 or len(args) == 4 and args[2] == "--jq"
    ):
        try:
            return transport.read(args[1], args[2:])
        except RuntimeError as err:
            raise GitHubOperationError(str(err)) from None
    result = transport.command(["gh", *args], input=input_data, capture_output=True, text=True)
    if result.returncode not in allowed:
        match = re.search(r"\bHTTP [1-5]\d\d\b", result.stderr)
        raise GitHubOperationError(match[0] if match else "GitHub API request failed")
    return result.stdout


def api_pages(path):
    yield from transport.pages(path)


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
