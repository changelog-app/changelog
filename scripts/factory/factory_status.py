"""Typed public status. No API title, comment, or check output enters the report."""

import re
from datetime import date, datetime

from . import guardrail_report, status_signals
from .trusted_reasons import CHECK_REASONS

TITLE = "Factory status"
MARKER = "<!-- factory-status:v1 -->"
ACTOR = "__typename login ... on Bot { databaseId }"
PROVENANCE = f"""
  title author {{ {ACTOR} }} editor {{ {ACTOR} }} lastEditedAt
  renames: timelineItems(last: 1, itemTypes: [RENAMED_TITLE_EVENT]) {{
    nodes {{ ... on RenamedTitleEvent {{ actor {{ {ACTOR} }} }} }}
  }}
"""
COLUMNS = "| Item | Head | State | Last update (UTC) |"
RULE = "| --- | --- | --- | --- |"
STATES = {"Halted", "Parked", "Blocked", "Needs decision", "Rejected", "Assigned", "Planned",
          "Open", "Draft", "In review", "Merge requested", "Major update pending"}
TRUSTED = {"trusted_unverified": "Cannot verify trusted checks",
           "trusted_blocked_evidence:state_unverified": "Trusted admission blocked: state_unverified"}
CHECKS = {"checks_failed": "Required CI failed", "checks_waiting": "Waiting for required CI",
          "session_waiting": "Waiting for Copilot to finish"}
DEQUEUED = "Merge-group checks failed on this head"
STOPPED = "Stopped after two red CI rounds"
EXHAUSTED = "Two repair requests used"
for check, codes in CHECK_REASONS.items():
    for code in codes | {"check_pending", "check_unverified"}:
        for outcome in ("warned", "blocked"):
            TRUSTED[f"trusted_{outcome}_{check.removeprefix('factory/')}:{code}"] = (
                f"Trusted admission {outcome}: {check} ({code})")


def trusted_source(item):
    def writer(actor):
        return actor and actor["__typename"] == "Bot" and actor["databaseId"] == 41898282

    return (item and item["title"] == TITLE and writer(item["author"])
            and (not (item["lastEditedAt"] or item["editor"]) or writer(item["editor"]))
            and all(event and writer(event["actor"]) for event in item["renames"]["nodes"]))


def number(value):
    if type(value) is not int or not 0 < value < 10**15:
        raise ValueError("Invalid issue number")
    return value


def row(item, pull, reasons, admission_verified=True):
    n = number(item["number"])
    labels = {label["name"] for label in item["labels"]}
    state = next((state for label, state in (
        ("factory:halt", "Halted"), ("factory:parked", "Parked"), ("factory:blocked", "Blocked"),
        ("blocked", "Blocked"), ("factory:rejected", "Rejected"), ("needs:decision", "Needs decision"),
        ("factory:major-pending", "Major update pending")) if label in labels), None)
    if pull:
        head = item["head"]["sha"]
        base = item["base"]["sha"]
        if not all(re.fullmatch(r"[a-f0-9]{40}", sha) for sha in (head, base)):
            raise ValueError("Invalid revision")
        notes = sorted({TRUSTED[code] for code in TRUSTED if f"{n}:{code}:{head}:{base}" in reasons})
        notes.extend(CHECKS[code] for code in CHECKS if f"{n}:{code}:{head}:{base}" in reasons)
        if f"{n}:queue_failed:{head}" in reasons:
            notes.append(DEQUEUED)
        if not admission_verified or f"{n}:merge_error" in reasons:
            notes = sorted(set(notes + [TRUSTED["trusted_unverified"]]))
        state = state or ("Merge requested" if item["auto_merge"] else "Draft" if item["draft"] else "In review")
    else:
        head, notes = "—", []
        state = state or ("Assigned" if item["assignees"] else "Planned" if "plan:posted" in labels else "Open")
    stamp = item["updated_at"]
    datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ")
    return (n, "PR" if pull else "Issue", head, "; ".join([state, *notes]), stamp)


def render(repo, rows, setup, changes, through):
    lines = [MARKER, "", setup, "", COLUMNS, RULE]
    for n, kind, head, state, stamp in sorted(rows):
        lines.append(f"| {kind} #{n} | {head} | {state} | {stamp} |")
    lines += ["", f"Guardrail changes in the seven UTC days through {through}:"]
    for n, category in changes:
        lines.append(f"- #{number(n)}: {category}")
    body = "\n".join(lines)
    parse(body, repo)
    return body


def parse(body, repo):
    lines = body.splitlines()
    if (len(lines) < 8 or lines[:2] != [MARKER, ""]
            or lines[2] not in {status_signals.CI, status_signals.CHECK_SETUP, status_signals.UNKNOWN}
            or lines[3:6] != ["", COLUMNS, RULE]):
        raise ValueError("Invalid factory status")
    end = lines.index("", 6)
    rows = []
    for line in lines[6:end]:
        match = re.fullmatch(r"\| (Issue|PR) #([1-9]\d{0,14}) \| (—|[a-f0-9]{40}) \| ([^|]+) \| "
                             r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ) \|", line, re.ASCII)
        if not match:
            raise ValueError("Invalid status row")
        kind, n, head, state, stamp = match.groups()
        primary, *notes = state.split("; ")
        if (primary not in STATES or not set(notes) <= set(TRUSTED.values()) | set(CHECKS.values()) | {DEQUEUED, STOPPED, EXHAUSTED}
                or (kind == "Issue") != (head == "—")):
            raise ValueError("Invalid state")
        datetime.strptime(stamp, "%Y-%m-%dT%H:%M:%SZ")
        rows.append(dict(kind=kind, number=int(n), head=head, state=state, updated=stamp))
    match = re.fullmatch(r"Guardrail changes in the seven UTC days through (\d{4}-\d\d-\d\d):",
                         lines[end + 1] if end + 1 < len(lines) else "")
    if not match:
        raise ValueError("Invalid guardrail section")
    through = date.fromisoformat(match[1])
    changes = []
    for line in lines[end + 2:]:
        match = re.fullmatch(r"- #([1-9][0-9]{0,14}): (.+)", line)
        if not match or not set(match[2].split(", ")) <= guardrail_report.CATEGORIES:
            raise ValueError("Invalid guardrail observation")
        changes.append([int(match[1]), match[2]])
    return dict(setup=lines[2], rows=rows, changes=changes, through=through.isoformat())
