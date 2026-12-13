"""Evaluate authenticated PR evidence using only policy from protected main.

Caller verifies author, repo, immutable complete diff, and approval provenance.
`plan` is None or {"paths": [...]} from that approval, never from PR content.
`pr["trusted_environments"]` contains only names verified main-only via API.
"""

import difflib
import json
import os
from pathlib import Path
import subprocess

from . import diff_inventory, grant, privacy
from .trusted_reasons import INVARIANTS, PASS, PRIVACY, SCOPE


ROOT = Path(__file__).resolve().parents[2]


class UnsupportedChange(ValueError):
    pass


def _inventory(changes):
    if not isinstance(changes, list) or not changes:
        raise ValueError
    result = []
    seen = set()
    for change in changes:
        path, status, old, new = (change[key] for key in ("path", "status", "old", "new"))
        if (not isinstance(path, str) or any(part in ("", ".", "..") for part in path.split("/"))
                or not path.isprintable() or "\\" in path or path in seen):
            raise ValueError
        if status not in ("A", "M", "D"):
            raise ValueError
        for absent, text in ((status == "A", old), (status == "D", new)):
            if absent and text is not None or not absent and (not isinstance(text, str) or "\0" in text):
                raise ValueError
        result.append((status, path))
        seen.add(path)
    return result


def _hunks(changes):
    data = []
    for change in changes:
        old, new = change["old"] or "", change["new"] or ""
        if change["status"] == "M" and old == new:
            raise UnsupportedChange("Mode-only changes are unsupported")
        before, after = old.splitlines(keepends=True), new.splitlines(keepends=True)
        if len(before) * len(after) > 50_000_000:
            raise UnsupportedChange("Diff too large")
        patch = list(difflib.unified_diff(before, after, n=3))
        data.append({"path": change["path"], "status": change["status"], "patch": patch})
    return data


def _encode(data):
    return json.dumps(data, ensure_ascii=False)


def review_patch(changes):
    """Return the same bounded diff representation inspected by the privacy gate."""
    _inventory(changes)
    text = _encode(_hunks(changes))
    if len(text.encode()) > 128_000:
        raise ValueError("Review input too large")
    return text


def _invariants(pr, changes, inventory):
    if diff_inventory.classify(inventory)["architecture_update_required"]:
        return False
    environments = pr["trusted_environments"]
    if not isinstance(environments, (set, frozenset, list)) or not all(type(v) is str and v for v in environments):
        return False
    workflows = [change for change in changes if change["path"].startswith(".github/workflows/")
                 and change["path"].lower().endswith((".yaml", ".yml"))]
    data = {"base": pr["base"]["sha"], "environments": sorted(environments), "workflows": workflows}
    result = subprocess.run(
        ["ruby", "--disable-gems", ROOT / "scripts/factory/workflow-invariants.rb", "--overlay"],
        input=json.dumps(data).encode(), cwd=ROOT, timeout=30,
        env={"PATH": os.defpath, "LANG": "C.UTF-8"},
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    if result.returncode not in (0, 1):
        result.check_returncode()
    return result.returncode == 0


def evaluate(pr, changes, plan, denylist):
    try:
        inventory = _inventory(changes)
    except (TypeError, KeyError, ValueError):
        return dict.fromkeys((INVARIANTS, PRIVACY, SCOPE), "change_unsupported")
    results = {PRIVACY: "policy_privacy_unavailable", SCOPE: "plan_missing", INVARIANTS: "policy_invariants"}
    try:
        texts = [pr["title"], pr["body"] if pr["body"] is not None else "", pr["head"]["ref"]]
        hunks = _hunks(changes)
        texts.append(_encode(hunks))
        for item in hunks:
            texts.append(item["path"])
            # Inspect unescaped old/new hunk text too, including review context.
            for side in ("-", "+"):
                texts.append("".join(line[1:] for line in item["patch"] if line[:1] in (side, " ")))
        results[PRIVACY] = PASS if privacy.passes("\n".join(texts), denylist) else "policy_privacy"
    except UnsupportedChange:
        results[PRIVACY] = "change_unsupported"
    except (AttributeError, TypeError, KeyError, ValueError):
        pass
    try:
        if plan is not None:
            results[SCOPE] = "policy_scope"
            if isinstance(plan, dict) and set(plan) == {"paths"} and grant.covers(plan["paths"], inventory):
                results[SCOPE] = PASS
    except (TypeError, ValueError):
        pass
    try:
        if _invariants(pr, changes, inventory):
            results[INVARIANTS] = PASS
    except (OSError, subprocess.SubprocessError, TypeError, KeyError, ValueError):
        results[INVARIANTS] = "evaluation_incomplete"
    return results
