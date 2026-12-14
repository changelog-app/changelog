"""Owner-preauthorized daily canary idea. Only an exact controller-opened issue qualifies."""

import re

APP_ID, APP_LOGIN = 368122559, "changelog-factory[bot]"
LABEL, PATH = "factory:canary", "docs/factory-canary.md"
SENSITIVE = ("Data or privacy", "Money or billing", "Authentication or authorization")
MARKER = re.compile(r"<!-- factory-canary:v1:(\d{4}-\d\d-\d\d) -->\Z")


def title(day):
    return f"Factory canary {day}"


def body(day):
    return "\n\n".join([
        "### Problem", f"Daily autonomy canary for {day}. It proves an idea reaches `main` with no human step.",
        "### Desired outcome", f"`{PATH}` names the latest canary day.",
        "### Acceptance criteria",
        f"- Replace the only line in `{PATH}` with `Last canary: {day}`.\n- Change no other file.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-canary:v1:{day} -->",
    ])


def canary_day(issue):
    """Return the UTC day of a verified controller-opened canary idea, else None."""
    match = MARKER.search(issue.get("body") or "") if isinstance(issue, dict) else None
    user = issue.get("user") or {} if match else {}
    if (not match or "pull_request" in issue
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or LABEL not in {label.get("name") for label in issue.get("labels") or []}
            or (issue.get("title"), issue.get("body")) != (title(match[1]), body(match[1]))
            or not str(issue.get("created_at") or "").startswith(match[1] + "T")):
        return None
    return match[1]


def planner_output(issue, output):
    """gh-aw drops text of App-authored issues (bot role = none). Supply only the verified canary text."""
    if (issue.get("user") or {}).get("id") != APP_ID:
        return 0
    if canary_day(issue) is None:
        return 1
    output.write(f"text<<EOF_CANARY\n{issue['title']}\n\n{issue['body']}\nEOF_CANARY\n")
    return 0


if __name__ == "__main__":
    import json
    import os
    import sys

    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        sys.exit(planner_output(json.load(sys.stdin), out))
