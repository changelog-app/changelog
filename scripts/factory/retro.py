"""Publish numeric snapshots and propose fixes without assigning or changing work."""

from datetime import date, datetime, timedelta, timezone
import json
import math
import os
import re
import sys
from statistics import median
from urllib.parse import urlencode

from scripts.factory import queue_metrics
from scripts.factory.guardrail_report import stalled_changes
from scripts.factory.metrics import IncompleteSweep, ITEM_ERRORS, KEYS, collect
from scripts.factory.watchdog import BOT_ID, api, run, timestamp, write_json
from scripts.factory.sweep_transport import transport


LABEL = "factory:improve"
PROPOSAL = "<!-- factory-retro:v1 "
DAY = timedelta(days=1)
# All candidates preserve the existing checks. Never infer permission to relax one.
CANDIDATES = (
    ("startup_failures", "Diagnose recurring workflow startup failures",
     "Trace the first startup error and fix its cause without skipping the workflow.", 0),
    ("red_rounds", "Catch recurring CI failures before push",
     "Move feedback for the first failing required check earlier. Keep that check required.", 0),
    ("macos_queue_wait_min", "Reduce macOS runner queue time",
     "Identify redundant runner demand without reducing required test or scan coverage.", 1),
)


def week(day):
    return day.strftime("%G-W%V")


def marked_comment(comments, marker):
    found = [c for c in comments if c["user"]["id"] == BOT_ID and
             (c.get("body") or "").startswith(marker + "\n")]
    if len(found) > 1:
        raise ValueError("ambiguous factory comment")
    return found[0] if found else None


def save_comment(repo, number, existing, body):
    if not existing:
        write_json(f"repos/{repo}/issues/{number}/comments", "POST", {"body": body})
    elif existing["body"] != body:
        write_json(f"repos/{repo}/issues/comments/{int(existing['id'])}", "PATCH", {"body": body})


def ledger(comments, day):
    marker = f"<!-- factory-metrics:v1 {week(day)}"
    comment = marked_comment(comments, marker)
    records = {}
    if comment:
        payload = comment["body"].removeprefix(marker + "\n")
        if not payload.endswith("\n-->"):
            raise ValueError("invalid metrics comment")
        records = json.loads(payload.removesuffix("\n-->"))
        for key, row in records.items():
            if (week(date.fromisoformat(key)) != week(day) or
                set(row) not in (set(KEYS), set(KEYS) - {"human_dispatches"}) or
                (row.get("human_dispatches") is not None and type(row["human_dispatches"]) is not int) or
                not all(v is None or (type(v) in (int, float) and math.isfinite(v) and v >= 0)
                        for v in row.values())):
                raise ValueError("invalid metrics record")
            row.setdefault("human_dispatches", None)
    return marker, comment, records


def record_metrics(repo, number, comments, days, *, missing_only=False):
    marker, comment, records = ledger(comments, days[0])
    skipped = set()
    for day in days:
        key = str(day)
        previous = records.get(key, {})
        if missing_only and previous and None not in previous.values():
            continue
        try:
            sample = collect(repo, day, require_pages=True)
        except ITEM_ERRORS:
            skipped.add(key)
            continue
        records[key] = {k: previous[k] if missing_only and previous.get(k) is not None else
                        v if v is not None else previous.get(k) for k, v in sample.items()}
        # A recorded count covers a complete UTC day; later job-status refreshes do not revise it.
        if previous.get("human_dispatches") is not None:
            records[key]["human_dispatches"] = previous["human_dispatches"]
    if records:
        save_comment(repo, number, comment,
                     marker + "\n" + json.dumps(records, sort_keys=True, allow_nan=False) + "\n-->")
    if skipped:
        raise IncompleteSweep(skipped)
    return records


def recommendations(records):
    for metric, title, action, target in CANDIDATES:
        samples = [row[metric] for row in records.values() if row.get(metric) is not None]
        if sum(value > target for value in samples) < 2:
            continue
        baseline = median(samples)
        if baseline > target:
            yield metric, title, action, f"Median daily {metric}: {baseline:g} across {len(samples)} observed days.", target


def publish_proposals(repo, records, sunday, now):
    cutoff = now - 7 * DAY
    opened = [i for i in api(f"repos/{repo}/issues?state=open&labels={LABEL}&per_page=100", paginate=True)
              if "pull_request" not in i]
    since = urlencode({"since": cutoff.isoformat()})
    recent = [i for i in api(f"repos/{repo}/issues?state=all&{since}&per_page=100", paginate=True)
              if "pull_request" not in i and timestamp(i["created_at"]) >= cutoff and
              (any(label["name"] == LABEL for label in i["labels"]) or
               (i["user"]["id"] == BOT_ID and (i["body"] or "").startswith(PROPOSAL)))]
    slots = max(0, 3 - max(len(opened), len(recent)))
    links = [int(i["number"]) for i in opened if i["user"]["id"] == BOT_ID]
    label_known = bool(opened)
    skipped = set()
    for metric, title, action, evidence, target in recommendations(records):
        marker = f"{PROPOSAL}{week(sunday)} {metric} -->"
        if not slots:
            break
        if any(i["title"] == title for i in opened) or any(
                (i["body"] or "").startswith(marker) for i in recent):
            continue
        acceptance = (f"Measure {metric} over the next 7 days. Target: {target} or lower. "
                      "Compare at least five comparable changes and preserve all required checks.")
        form = urlencode(dict(template="idea.yml", title=title, problem=evidence,
                              outcome=action, acceptance=acceptance))
        body = (f"{marker}\nWeek {week(sunday)} (UTC). Class: speed-only.\n\n{evidence}\n\n"
                f"{action}\n\n{acceptance}\n\n"
                f"[Review and submit this idea to the planner](https://github.com/{repo}/issues/new?{form}).")
        # Create with its label in one request. A missing label would otherwise break quota tracking.
        if not label_known:
            labels = api(f"repos/{repo}/labels?per_page=100", paginate=True)
            if not any(label["name"] == LABEL for label in labels):
                run("label", "create", LABEL, "--repo", repo, "--color", "1d76db")
            label_known = True
        # A failed response can follow a successful POST. Reserve its slot until the next live read.
        slots -= 1
        try:
            issue = json.loads(write_json(f"repos/{repo}/issues", "POST",
                                          {"title": title, "body": body, "labels": [LABEL]}))
            links.append(int(issue["number"]))
        except ITEM_ERRORS:
            skipped.add("proposals")
    if skipped:
        raise IncompleteSweep(skipped)
    return links


def guardrail_reviews(repo, sunday):
    marker = f"<!-- factory-guardrail:weekly:v1:{sunday - 6 * DAY} -->\n"
    query = urlencode({"creator": "github-actions[bot]", "since": f"{sunday + DAY}T00:00:00Z"})
    for issue in api(f"repos/{repo}/issues?state=open&{query}&per_page=100", paginate=True):
        if ("pull_request" not in issue and issue["user"]["id"] == BOT_ID and
                (issue.get("body") or "").startswith(marker)):
            return f"Review the weekly guardrail report: #{int(issue['number'])}."
    return None


def weekly_stalls(repo, start, end):
    query = urlencode({"since": start.isoformat(), "per_page": 100})
    return stalled_changes(api(f"repos/{repo}/issues/comments?{query}", paginate=True), start, end)


def dispatch_summary(records, sunday):
    samples = [records.get(str(sunday - i * DAY), {}).get("human_dispatches") for i in range(3)]
    count = sum(samples) if None not in samples else "unknown (incomplete evidence)"
    return f"Human factory dispatches, {sunday - 2 * DAY} through {sunday} (UTC): {count}."


def digest(repo, links, expiry, today, guardrails=None, stalled=()):
    base = f"https://github.com/{repo}"
    query = "q=is%3Aopen+label%3Aneeds%3Adecision"
    lines = [f"Open decisions awaiting your reply: [issues]({base}/issues?{query}) and "
             f"[pull requests]({base}/pulls?{query})."]
    if guardrails:
        lines.append(guardrails)
    if stalled:
        lines.append("Stopped after two red CI rounds: " + ", ".join(f"#{n}" for n in sorted(stalled)) + ".")
    if links:
        lines.append("Review the proposed fixes and submit the ideas you want planned: " +
                     ", ".join(f"#{n}" for n in sorted(links)) + ".")
    lines.append(
        "Weekly documentation review:\n"
        "- [ ] Check agent docs for `caveman` full style. Compare claims in the docs "
        "and README with merged code and workflows. Fix any drift.\n"
        "- [ ] Review README’s Built / In progress / Next list against merged work and "
        "open issues. Link issues in progress and batch any updates in one PR. Use `humanizer`."
    )
    if expiry <= today:
        lines.append(f"The recorded assignment token expiry was {expiry}. Replace the token privately "
                     "and update the expiry date.")
    else:
        lines.append(f"Renew the 30-day assignment token privately before {expiry}, then update the expiry date.")
    return "\n\n".join(lines)


def expiry_date(value):
    try:
        expiry = date.fromisoformat(value)
        if str(expiry) == value:
            return expiry
    except ValueError:
        pass
    raise ValueError("assignment expiry must be YYYY-MM-DD")


def main(*, dry_run=False):
    now = datetime.now(timezone.utc)
    today = now.date()
    until = now.replace(hour=0, minute=0, second=0, microsecond=0) - today.weekday() * DAY
    deadline = until + timedelta(hours=3, minutes=37)
    tick = not dry_run and os.environ.get("FACTORY_TICK") == "true"
    ci = not dry_run and not tick and os.environ.get("GITHUB_EVENT_NAME") == "workflow_run"
    completed = timestamp(os.environ["CI_COMPLETED_AT"]) if ci else now
    due = os.environ.get("WEEKLY_RETRO") == "true" and deadline <= completed <= now
    if (tick or ci) and not due:
        return
    repo = os.environ["GH_REPO"]
    number = int(os.environ["FACTORY_CONTROLS_ISSUE"])
    controls = api(f"repos/{repo}/issues/{number}")
    if "pull_request" in controls or controls["state"] != "open":
        raise ValueError("configure an open controls issue")
    if not dry_run and any(label["name"] == "factory:halt" for label in controls["labels"]):
        return
    comments = api(f"repos/{repo}/issues/{number}/comments?per_page=100", paginate=True)
    sunday = until.date() - DAY
    marker = f"<!-- factory-digest:v1 {week(sunday)} -->"
    if dry_run:
        _, _, records = ledger(comments, sunday)
        marked_comment(comments, marker)
        expiry_date(os.environ["ASSIGNMENT_EXPIRY"])
        print(f"Validated {len(records)} daily metrics records for {week(sunday)}.")
        return
    due = due and not marked_comment(comments, marker)
    skipped = set()

    def attempt(action, *args, **kwargs):
        try:
            return action(*args, **kwargs)
        except IncompleteSweep as error:
            skipped.update(error.items)
        except ITEM_ERRORS:
            skipped.add("retro")
        return None

    if not (tick or ci) and (not due or today - DAY != sunday):
        attempt(record_metrics, repo, number, comments, [today - DAY])
    if not due:
        if skipped:
            raise IncompleteSweep(skipped)
        return

    start = until - 7 * DAY
    expiry = expiry_date(os.environ["ASSIGNMENT_EXPIRY"])
    records = attempt(record_metrics, repo, number, comments, [sunday - i * DAY for i in range(7)],
                      missing_only=True)
    queue = attempt(queue_metrics.collect, repo, start, until)
    guardrails = attempt(guardrail_reviews, repo, sunday)
    stalled = attempt(weekly_stalls, repo, start, until)
    links = attempt(publish_proposals, repo, records, sunday, now) if records is not None else []
    if skipped:
        raise IncompleteSweep(skipped)
    save_comment(repo, number, None, marker + "\n" + digest(repo, links, expiry, today, guardrails, stalled) +
                 "\n\n" + dispatch_summary(records, sunday) +
                 "\n<!-- factory-queue:v1 " + json.dumps(queue, sort_keys=True, allow_nan=False) + " -->")


def cli(*, dry_run=False):
    try:
        main(dry_run=dry_run)
        return
    except IncompleteSweep as error:
        skipped = {v for v in error.items if isinstance(v, str) and (
            re.fullmatch(r"[1-9][0-9]{0,14}|[0-9]{4}-[0-9]{2}-[0-9]{2}", v) or v in {"retro", "proposals"})}
    except ITEM_ERRORS:
        skipped = {"retro"}
    tokens = " ".join(sorted(skipped)[:100]) or "retro"
    if output := os.environ.get("GITHUB_OUTPUT"):
        with open(output, "a", encoding="utf-8") as file:
            file.write(f"skipped={tokens}\n")
            reasons = [f"{n}:retro_error" for n in sorted(skipped) if n.isdecimal()]
            if reasons:
                file.write("reasons=" + " ".join(reasons) + "\n")
    raise SystemExit(f"Retro incomplete; retry: {tokens}")


if __name__ == "__main__":
    try:
        if sys.argv[1:] not in ([], ["--dry-run"]):
            raise SystemExit("unknown option")
        cli(dry_run=bool(sys.argv[1:]))
    finally:
        transport.output()
