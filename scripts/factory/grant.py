"""Approval validation primitives, not an installed check or a grant store.

The future trusted caller must load this module from the protected base,
authenticate all API data, enumerate the complete diff, and serialize grant
consumption with merging. A successful result here is not merge authorization.
"""

import datetime as dt
import json
import re


_BLOCK = re.compile(r"<!-- factory-grant:v1\n(.*?)\n-->", re.DOTALL)
_ID = re.compile(r"[a-z0-9][a-z0-9-]{0,63}\Z")


def _time(value):
    parsed = dt.datetime.fromisoformat(value.replace("Z", "+00:00"))
    if parsed.tzinfo is None:
        raise ValueError("Missing timezone")
    return parsed.astimezone(dt.timezone.utc)


def _unchanged(comment):
    return comment["created_at"] == comment["updated_at"]


def _unique_pairs(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate grant field")
        result[key] = value
    return result


def _pattern(value):
    if not isinstance(value, str) or not value or value.startswith("/"):
        raise ValueError("Invalid path pattern")
    parts = value.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise ValueError("Invalid path pattern")
    if any(char in value for char in ("\0", "\n", "\r", "?", "[", "]")) or "**" in value:
        raise ValueError("Invalid path pattern")
    if "*" in value and (
        "/" not in value or value.count("*") != 1 or "*" not in parts[-1]
        or len(parts[-1].split("*")[0]) < 3
    ):
        raise ValueError("Path pattern is too broad")
    return re.compile(re.escape(value).replace(r"\*", "[^/]*") + r"\Z")


def covers(paths, changes):
    """Match every changed path, including removals and both rename sides."""
    if not isinstance(paths, list) or not 1 <= len(paths) <= 25 or not changes:
        return False
    patterns = [_pattern(path) for path in paths]
    return all(
        status in ("A", "M", "D", "T")
        and isinstance(path, str)
        and any(pattern.fullmatch(path) for pattern in patterns)
        for status, path in changes
    )


def evaluate(*, repo, issue_ids, changes, plan, approval, owner, planner, labels, now, prior_uses):
    """Return whether supplied evidence is eligible for further trusted checks."""
    try:
        if (
            len(issue_ids) != 1 or type(issue_ids[0]) is not int or issue_ids[0] <= 0
            or not changes or "factory:halt" in labels or not owner or not planner
        ):
            return False
        if prior_uses != 0 or type(prior_uses) is not int:
            return False
        if plan["user"]["login"] != planner or approval["user"]["login"] != owner:
            return False
        if not _unchanged(plan) or not _unchanged(approval):
            return False
        blocks = _BLOCK.findall(plan["body"])
        if len(blocks) != 1:
            return False
        payload = json.loads(blocks[0], object_pairs_hook=_unique_pairs)
        if not isinstance(payload, dict) or set(payload) != {"id", "issue", "paths"}:
            return False
        grant_id, issue, paths = payload["id"], payload["issue"], payload["paths"]
        if not isinstance(grant_id, str) or not _ID.fullmatch(grant_id):
            return False
        if type(issue) is not int or issue != issue_ids[0]:
            return False
        issue_url = f"https://api.github.com/repos/{repo}/issues/{issue}"
        if plan["issue_url"] != issue_url or approval["issue_url"] != issue_url:
            return False
        if approval["body"].strip() != f"/approve {grant_id}":
            return False
        created = _time(approval["created_at"])
        brief_created = _time(plan["created_at"])
        if not brief_created <= created <= now < created + dt.timedelta(days=7):
            return False
        return covers(paths, changes)
    except (AttributeError, KeyError, TypeError, ValueError):
        return False
