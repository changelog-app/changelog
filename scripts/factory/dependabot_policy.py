"""Classify Dependabot update summaries without executing pull-request content."""

import json
import os
import re
import sys
from pathlib import Path


_UPDATE = re.compile(
    r"(?m)^Updates [`*]?([^`* ]+)[`*]? from v?(\d+(?:\.\d+)*) to v?(\d+(?:\.\d+)*)\s*$",
    re.IGNORECASE,
)


def classify(body: str) -> str:
    if not isinstance(body, str):
        raise ValueError("invalid Dependabot summary")
    updates = _UPDATE.findall(body)
    if not updates:
        raise ValueError("Dependabot summary has no recognized version updates")
    majors = [
        name.casefold()
        for name, old, new in updates
        if int(new.split(".", 1)[0]) > int(old.split(".", 1)[0])
    ]
    if any("firebase" in name for name in majors):
        return "firebase-major"
    if majors:
        return "major"
    return "routine"


def main():
    if len(sys.argv) != 2:
        raise ValueError("expected pull request metadata path")
    if sys.argv[1] == "--inventory":
        pages = json.load(sys.stdin)
        if not isinstance(pages, list) or not pages or not all(isinstance(page, list) for page in pages):
            raise ValueError("invalid pull request inventory")
        for page in pages:
            for pull in page:
                if (pull["user"]["id"] == 49699333 and pull["user"]["login"] == "dependabot[bot]"
                        and pull["state"] == "open" and not pull["draft"] and pull["base"]["ref"] == "main"
                        and (pull["head"]["repo"] or {}).get("full_name") == os.environ["GH_REPO"]
                        and not any(label["name"] == "factory:halt" for label in pull["labels"])):
                    print(f"tier={classify(pull['body'])}")
        return
    pull = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
    if not isinstance(pull, dict) or not isinstance(pull.get("user"), dict) or not isinstance(pull.get("base"), dict):
        raise ValueError("not an eligible Dependabot pull request")
    if (
        pull["user"].get("id") != 49699333
        or pull["user"].get("login") != "dependabot[bot]"
        or pull["base"].get("ref") != "main"
        or pull.get("state") != "open"
    ):
        raise ValueError("not an eligible Dependabot pull request")
    print(f"tier={classify(pull.get('body'))}")


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, TypeError, ValueError):
        print("Dependabot update could not be classified.", file=sys.stderr)
        sys.exit(1)
