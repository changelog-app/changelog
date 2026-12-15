"""Controller-opened ideas the planner accepts: the daily canary and Swift CodeQL findings. Exact text only."""

import re

APP_ID, APP_LOGIN = 368122559, "changelog-factory[bot]"
LABEL, PATH = "factory:canary", "docs/factory-canary.md"
SENSITIVE = ("Data or privacy", "Money or billing", "Authentication or authorization")
MARKER = re.compile(r"<!-- factory-canary:v1:(\d{4}-\d\d-\d\d) -->\Z")
FINDING_LABEL = "factory:codeql"
RULE, FILE = r"swift/[a-z0-9-]{1,60}", r"(?:App|Packages)/[A-Za-z0-9/_.-]{1,150}\.swift"
NOTE = re.compile(r"[A-Za-z0-9 .,:;'()/_-]{1,200}")
FINDING = re.compile(rf"<!-- factory-codeql:v1:({RULE}):({FILE}) -->\Z")
PROBLEM = re.compile(rf"\A### Problem\n\nCodeQL Swift scan of `main` flags `({RULE})` at `({FILE})` line ([1-9]\d{{0,5}}): (.*?)\n\n###")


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


def finding_title(rule, path):
    return f"CodeQL {rule} in {path}"


def finding_body(rule, path, line, note):
    """Rule, file and line only: no code excerpt. Fix lands through the normal idea path."""
    return "\n\n".join([
        "### Problem", f"CodeQL Swift scan of `main` flags `{rule}` at `{path}` line {line}: {note}",
        "### Desired outcome", f"`codeql-swift` on `main` reports no `{rule}` finding in `{path}`.",
        "### Acceptance criteria",
        f"- Fix the flagged code in `{path}`; no suppression comment or query exclusion.\n"
        "- A test covers the fixed behavior.",
        "### Sensitive areas", "\n".join(f"- [ ] {area}" for area in SENSITIVE),
        f"<!-- factory-codeql:v1:{rule}:{path} -->",
    ])


def finding(issue):
    """Return (rule, path) of a verified controller-opened CodeQL finding idea, else None."""
    text = issue.get("body") or "" if isinstance(issue, dict) else ""
    marker, problem = FINDING.search(text), PROBLEM.search(text)
    user = issue.get("user") or {} if marker and problem else {}
    if (not marker or not problem or "pull_request" in issue
            or (user.get("id"), user.get("login"), user.get("type")) != (APP_ID, APP_LOGIN, "Bot")
            or FINDING_LABEL not in {label.get("name") for label in issue.get("labels") or []}):
        return None
    rule, path, line, note = problem.groups()
    if ((rule, path) != marker.groups() or not NOTE.fullmatch(note)
            or (issue.get("title"), text) != (finding_title(rule, path), finding_body(rule, path, line, note))):
        return None
    return rule, path


def verified(issue):
    return canary_day(issue) is not None or finding(issue) is not None


def planner_output(issue, output):
    """gh-aw drops text of App-authored issues (bot role = none). Supply only verified controller idea text."""
    if (issue.get("user") or {}).get("id") != APP_ID:
        return 0
    if not verified(issue):
        return 1
    output.write(f"text<<EOF_CANARY\n{issue['title']}\n\n{issue['body']}\nEOF_CANARY\n")
    return 0


if __name__ == "__main__":
    import json
    import os
    import sys

    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        sys.exit(planner_output(json.load(sys.stdin), out))
