"""Scan final serialized and decoded Pages data. Never print a match."""

import json
import os
from pathlib import Path
import re
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[2]))
from scripts.factory.privacy import passes


def strings(node):
    if isinstance(node, dict):
        for key, value in node.items():
            yield key
            yield from strings(value)
    elif isinstance(node, list):
        for value in node:
            yield from strings(value)
    elif isinstance(node, str):
        yield node


def safe(raw, denylist):
    text = "\n".join((raw, *strings(json.loads(raw))))
    return passes(text, denylist) and not re.search(r"\b(?:gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,})", text)


if __name__ == "__main__":
    try:
        if not safe(sys.stdin.read(), os.environ["FACTORY_PRIVACY_DENYLIST"]):
            raise ValueError
    except (ValueError, KeyError, RecursionError):
        sys.exit("privacy check failed")
