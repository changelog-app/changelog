"""Org Project sync (`factory-project.yml`): flow facts from `flow.py` into the Project "Development".

Modes (`FLOW_MODE`). `update` (`project_update.py`): rows whose stage inputs changed since the last successful run
started and all open ideas, after a controller wake or a Mac build. `full` (here, manual): open and recently changed rows plus
history, CI rounds, Mac minutes and TestFlight. `daily` (cron or the controller fallback): `full` unless a full run
already succeeded since the daily anchor (`project_wake.daily_done`). Reads issues, PRs and Actions with the factory App
token and writes only Project items, field values, fields and views. History backfills newest first, `FLOW_CAP` items
per run. Logs counts only."""

from datetime import date, datetime, timedelta, timezone
import json
import math
import os
import re
import sys
import time

from . import flow, flow_fetch, project_wake
from .watchdog import GitHubOperationError, command

TITLE = "Development"
# Pinned destination: org project #1, private. Any other title or a public board stops the sync.
NUMBER = 1
WEEK0 = date(2026, 12, 7)
WEEKS = 60
# (name, type, options). Type is the GraphQL data type; values are written as `kind` below.
FIELDS = [("Stage", "SINGLE_SELECT", flow.STAGES), ("Kind", "SINGLE_SELECT", flow.KINDS),
          ("Filed", "DATE", None), ("Design approved", "DATE", None), ("Planned", "DATE", None),
          ("Build started", "DATE", None), ("PR opened", "DATE", None), ("Merged", "DATE", None),
          ("On TestFlight", "DATE", None), ("Until", "DATE", None), ("CI rounds", "NUMBER", None),
          ("Red rounds", "NUMBER", None), ("Mac minutes", "NUMBER", None), ("Lead time (h)", "NUMBER", None),
          ("TestFlight build", "TEXT", None), ("Shipped week", "ITERATION", None), ("Right now", "TEXT", None)]
COLORS = {"Idea": "GRAY", "Design": "PINK", "Planned": "BLUE", "Building": "PURPLE", "Built, waiting": "PURPLE", "In CI": "YELLOW",
          "Fixing": "RED", "Merge queue": "ORANGE", "Shipped": "GREEN", "Shelved": "GRAY"}
TERMINAL = {"Shipped", "Done, no PR", "Shelved"}
# Option renames keep the option ID, so existing values follow.
RENAMED = {"Factory PR": "Off-factory PR"}
# Share of a run's cap kept for history rows once open work is queued.
HISTORY_SHARE = 0.25
METRICS = ("CI rounds", "Red rounds", "Mac minutes", "On TestFlight", "TestFlight build")
SUMMARY = os.environ.get("GITHUB_STEP_SUMMARY")
# Terminal rows changed within a day plus slack: the daily full run reconciles what updates missed.
RECENT = timedelta(hours=26)
UPLOAD_WAIT = timedelta(hours=48)
# Every Mac build of an idea counts, however long ago it was.
BUILDS_BACK = timedelta(days=60)
DAY = re.compile(r"\A\d{4}-\d{2}-\d{2}\Z")
# Text the sync writes: a build number, or `Flow.step`'s own words with numbers. No title, link or comment text.
WORDS = re.compile(r"\d{1,9}|[A-Z][A-Za-z,:' ]*(?:#?\d{1,9}[A-Za-z,' ]*){0,20}")
BATCH = 20
# Seconds between write batches: stays clear of secondary rate limits during backfill.
PAUSE = 1


def detail(out, stderr):
    """Error codes only (GraphQL `type`, HTTP status): public Actions logs get no API message text."""
    types = sorted({e.get("type", "ERROR") for e in out.get("errors", []) if isinstance(e, dict)}) \
        if isinstance(out, dict) and isinstance(out.get("errors"), list) else []
    status = re.search(r"\bHTTP (\d{3})\b", stderr or "")
    return ",".join(types) or (f"HTTP {status[1]}" if status else "no response")


def call(args, body):
    """One gh api call with a JSON body. Raises with error codes so a red run says what kind of failure."""
    result = command(["gh", "api", *args, "--input", "-"], input=json.dumps(body), capture_output=True, text=True)
    try:
        out = json.loads(result.stdout) if result.stdout.strip() else None
    except ValueError:
        out = None
    if result.returncode or out is None or isinstance(out, dict) and out.get("errors"):
        raise GitHubOperationError("GitHub request failed: " + detail(out, result.stderr))
    return out


def graphql(query, **variables):
    return call(["graphql"], {"query": query, "variables": variables})["data"]


def rest_post(path, body):
    return call(["--method", "POST", path, "-H", "X-GitHub-Api-Version: 2026-03-10"], body)


def ensure_project(org):
    """Project #NUMBER, only if it is the private Development board."""
    project = graphql("query($o:String!,$n:Int!){organization(login:$o){projectV2(number:$n){id number title public "
                      "closed}}}", o=org, n=NUMBER)["organization"]["projectV2"]
    if not project or project["title"] != TITLE or project["closed"] or project["public"] is not False:
        raise SystemExit(f"Project #{NUMBER} is not the private, open {TITLE} board: sync stopped.")
    return project


FIELD_QUERY = ("query($p:ID!){node(id:$p){... on ProjectV2{fields(first:60){nodes{"
               "... on ProjectV2FieldCommon{id databaseId name dataType}"
               "... on ProjectV2SingleSelectField{options{id name}}"
               "... on ProjectV2IterationField{configuration{iterations{id startDate} completedIterations{id startDate}}}"
               "}}}}}")


def weeks_config():
    return {"startDate": WEEK0.isoformat(), "duration": 7, "iterations": [
        {"startDate": (WEEK0 + timedelta(weeks=i)).isoformat(), "duration": 7,
         "title": (WEEK0 + timedelta(weeks=i)).strftime("Week of %b %-d")} for i in range(WEEKS)]}


def ensure_fields(pid):
    """Field metadata by name; creates missing fields and options. Never deletes or renames."""
    have = {f["name"]: f for f in graphql(FIELD_QUERY, p=pid)["node"]["fields"]["nodes"] if f}
    changed = False
    for name, kind, options in FIELDS:
        if name not in have:
            spec = {"projectId": pid, "dataType": kind, "name": name}
            if kind == "SINGLE_SELECT":
                spec["singleSelectOptions"] = [{"name": o, "color": COLORS.get(o, "GRAY"), "description": ""} for o in options]
            if kind == "ITERATION":
                spec["iterationConfiguration"] = weeks_config()
            graphql("mutation($i:CreateProjectV2FieldInput!){createProjectV2Field(input:$i){clientMutationId}}", i=spec)
            changed = True
        elif options and (set(options) - {RENAMED.get(o["name"], o["name"]) for o in have[name]["options"]}
                          or any(o["name"] in RENAMED for o in have[name]["options"])):
            names = {RENAMED.get(o["name"], o["name"]) for o in have[name]["options"]}
            keep = [{"id": o["id"], "name": RENAMED.get(o["name"], o["name"]),
                     "color": COLORS.get(o["name"], "GRAY"), "description": ""} for o in have[name]["options"]]
            for i, o in enumerate(options):  # After the one before it: the board's columns follow this order.
                if o not in names:
                    at = next((k + 1 for k, old in enumerate(keep) if i and old["name"] == options[i - 1]), len(keep))
                    keep.insert(at, {"name": o, "color": COLORS.get(o, "GRAY"), "description": ""})
            graphql("mutation($i:UpdateProjectV2FieldInput!){updateProjectV2Field(input:$i){clientMutationId}}",
                    i={"fieldId": have[name]["id"], "singleSelectOptions": keep})
            changed = True
    if changed:
        have = {f["name"]: f for f in graphql(FIELD_QUERY, p=pid)["node"]["fields"]["nodes"] if f}
    conf = have["Shipped week"]["configuration"]
    last = max(date.fromisoformat(i["startDate"]) for i in conf["iterations"] + conf["completedIterations"])
    if last - date.today() < timedelta(weeks=8):
        print(f"::warning::Shipped week iterations end {last + timedelta(days=7)}; extend the field before then.")
    return have


def views(fields):
    """Views created once by name (REST views API). Roadmap dates and charts have no API."""
    fid = {name: f["databaseId"] for name, f in fields.items()}
    pick = lambda *names: [fid[n] for n in names if n in fid]
    # Whatever can need a Mac. An idea stands for its own pull request.
    work = 'kind:Idea,"Off-factory PR",Dependabot is:open'
    return [
        {"name": "Board", "layout": "board", "filter": work, "vertical_group_by": pick("Stage"),
         "visible_fields": pick("Title", "Right now", "Labels", "Kind", "Build started", "Red rounds")},
        {"name": "Needs my decision", "layout": "table", "filter": 'is:open label:"needs:decision"',
         "visible_fields": pick("Title", "Right now", "Kind", "Stage", "Labels", "Filed"), "sort_by": [[fid["Filed"], "asc"]]},
        {"name": "In flight", "layout": "table",
         "filter": work + ' stage:Building,"Built, waiting","In CI",Fixing,"Merge queue"',
         "group_by": pick("Stage"), "visible_fields": pick("Title", "Right now", "Kind", "Build started", "PR opened",
                                                           "CI rounds", "Red rounds", "Mac minutes"),
         "sort_by": [[fid["Build started"], "asc"]]},
        {"name": "Shipped, last 7 days", "layout": "table", "filter": "kind:Idea stage:Shipped merged:>=@today-6d",
         "visible_fields": pick("Title", "Merged", "Lead time (h)", "CI rounds", "Red rounds", "Mac minutes",
                                "TestFlight build"), "sort_by": [[fid["Merged"], "desc"]], "was": "Shipped, last 7 days"},
        {"name": "Filed to merge or today", "layout": "roadmap", "filter": "kind:Idea -stage:Shelved",
         "was": "Filed to merged"},
        {"name": "Off-factory PRs", "layout": "table", "filter": 'kind:"Off-factory PR"',
         "visible_fields": pick("Title", "Stage", "PR opened", "Merged", "CI rounds", "Mac minutes"),
         "sort_by": [[fid["PR opened"], "desc"]], "was": "Factory PRs"},
    ]


def ensure_views(org, project, fields):
    """Create missing views (REST); rename or refilter existing ones in place (GraphQL `updateProjectV2View`). An existing view
    that lacks "Right now" gets it after the title; its other columns stay as he set them."""
    have = {v["name"]: v for v in graphql("query($p:ID!){node(id:$p){... on ProjectV2{views(first:50){nodes{"
                                          "id name filter fields(first:50){nodes{... on ProjectV2FieldCommon{id}}}}}}}}",
                                          p=project["id"])["node"]["views"]["nodes"]}
    line = fields["Right now"]
    for view in views(fields):
        old = have.get(view["name"]) or have.get(view.get("was"))
        try:
            if old is None:
                rest_post(f"orgs/{org}/projectsV2/{int(project['number'])}/views",
                          {k: v for k, v in view.items() if k != "was"})
                continue
            shown = [f["id"] for f in old["fields"]["nodes"] if f]
            want = {"viewId": old["id"], "name": view["name"], "filter": view["filter"]}
            if line["databaseId"] in view.get("visible_fields", ()) and line["id"] not in shown:
                want["configuration"] = {"visibleFieldIds": shown[:1] + [line["id"]] + shown[1:]}
            if "configuration" in want or (old["name"], old["filter"]) != (view["name"], view["filter"]):
                graphql("mutation($i:UpdateProjectV2ViewInput!){updateProjectV2View(input:$i){clientMutationId}}", i=want)
        except GitHubOperationError as error:
            # Views are convenience; field values still sync. The owner can fix a view by hand.
            print(f"::warning::Project view not set: {view['name']}: {error}")


FIELD_VALUES = (
    "fieldValues(first:40){nodes{"
    "... on ProjectV2ItemFieldSingleSelectValue{name field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldDateValue{date field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldNumberValue{number field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldTextValue{text field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldIterationValue{iterationId field{... on ProjectV2FieldCommon{name}}}"
    "}}")
ITEMS_QUERY = (
    "query($p:ID!,$a:String){node(id:$p){... on ProjectV2{items(first:100,after:$a){pageInfo{hasNextPage endCursor}"
    "nodes{id content{... on Issue{number repository{nameWithOwner}} ... on PullRequest{number repository{nameWithOwner}}}"
    + FIELD_VALUES + "}}}}}")


def row_values(node):
    """{field: value} of one Project item for the fields this sync owns."""
    ours, values = {name for name, _, _ in FIELDS}, {}
    for v in node["fieldValues"]["nodes"]:
        name = ((v or {}).get("field") or {}).get("name")
        if name in ours:
            values[name] = next(v[k] for k in ("name", "date", "number", "text", "iterationId") if k in v)
    return values


def project_items(pid, repo):
    """{number: {"id": item id, "values": {field: value}}} for this repository's items."""
    out, after = {}, None
    while True:
        page = graphql(ITEMS_QUERY, p=pid, a=after)["node"]["items"]
        for node in page["nodes"]:
            content = node.get("content") or {}
            if (content.get("repository") or {}).get("nameWithOwner") != repo:
                continue
            out[content["number"]] = {"id": node["id"], "values": row_values(node)}
        if not page["pageInfo"]["hasNextPage"]:
            return out
        after = page["pageInfo"]["endCursor"]


def in_scope(item):
    if flow.canary(item):
        return False
    return item["pr"] or item["idea"] or item["state"] == "open" and flow.ASK in item["labels"]


def select(known, current, now, cap):
    """Items to recompute, in order: open asks; open items and incomplete rows (no Stage or Kind, e.g. a run that stopped
    mid-write); terminal rows changed lately or still waiting for a TestFlight build; then history not yet on
    the board, newest first, which keeps HISTORY_SHARE of the cap once other work is queued."""
    work, history = [], []
    # A row written before `Part of` PRs counted: its stage is wrong however old it is.
    delivered = {t for item in known.values() if item["pr"] and item.get("merged") for t in item.get("part", [])}
    for n, item in known.items():
        row = current.get(n)
        if not in_scope(item):
            continue
        values = row["values"] if row else {}
        incomplete = not values.get("Stage") or not values.get("Kind")
        recent = now - flow.ts(item["updated"]) <= RECENT
        merged = values.get("Merged")
        waiting = (values.get("Stage") == "Shipped" and not values.get("On TestFlight") and merged
                   and now - datetime.fromisoformat(merged).replace(tzinfo=timezone.utc) <= UPLOAD_WAIT)
        if item["state"] == "open" and flow.ASK in item["labels"]:
            work.append((0, -n))
        elif row is None and item["state"] == "closed":
            history.append(-n)
        elif item["state"] == "open" or incomplete:
            work.append((1, -n))
        elif (values.get("Stage") not in TERMINAL or recent or waiting
              or values["Stage"] == "Done, no PR" and n in delivered):
            work.append((2, -n))
    work = [-n for _, n in sorted(work)]
    history = [-n for n in sorted(history)]
    keep = min(len(history), max(1, int(cap * HISTORY_SHARE))) if work else len(history)
    return (work[:cap - min(keep, cap)] + history)[:cap] if len(work) + len(history) > cap else work + history


def stale(current, known):
    """Board rows that left scope (factory canaries): archived so counts match the local page."""
    return {n: row["id"] for n, row in current.items() if n in known and not in_scope(known[n])}


def day(when):
    return when.astimezone(timezone.utc).date().isoformat() if when else None


def week_id(fields, when):
    if not when:
        return None
    conf = fields["Shipped week"]["configuration"]
    d = when.astimezone(timezone.utc).date()
    for it in conf["iterations"] + conf["completedIterations"]:
        start = date.fromisoformat(it["startDate"])
        if start <= d < start + timedelta(days=7):
            return it["id"]
    return None


def values(rec, fields, now):
    """Field values for one record; None clears the field."""
    has_pr = bool(rec["prs"])
    until = rec["merged"] or (rec["closed"] if rec["stage"] == "Shelved" else None) or now
    return {"Stage": rec["stage"], "Kind": rec["kind"], "Filed": day(rec["filed"]),
            "Design approved": day(rec["design_approved"]), "Planned": day(rec["planned"]),
            "Build started": day(rec["build_started"]), "PR opened": day(rec["pr_opened"]), "Merged": day(rec["merged"]),
            "On TestFlight": day(rec["testflight"]), "Until": day(until),
            "CI rounds": rec["rounds"] if has_pr else None, "Red rounds": rec["red"] if has_pr else None,
            "Mac minutes": rec["mac"] if has_pr or rec["mac"] else None, "Right now": rec["now"] and rec["now"][0],
            "Lead time (h)": round(rec["lead_h"], 1) if rec["lead_h"] is not None else None,
            "TestFlight build": str(int(rec["build"])) if rec["build"] else None,
            "Shipped week": week_id(fields, rec["merged"]) if rec["stage"] == "Shipped" else None}


def literal(kind, value, field):
    """GraphQL value literal, validated: only dates, numbers, option and iteration IDs, and WORDS get written."""
    if kind == "SINGLE_SELECT":
        option = next(o["id"] for o in field["options"] if o["name"] == value)
        return "singleSelectOptionId:" + json.dumps(option)
    if kind == "DATE" and DAY.match(value):
        return "date:" + json.dumps(value)
    if kind == "NUMBER" and isinstance(value, (int, float)) and math.isfinite(value):
        return f"number:{float(value)}"
    if kind == "TEXT" and WORDS.fullmatch(value):
        return "text:" + json.dumps(value)
    if kind == "ITERATION" and re.fullmatch(r"[A-Za-z0-9_-]{1,64}", value):
        return "iterationId:" + json.dumps(value)
    raise ValueError("Invalid field value")


def same(kind, old, new):
    if old is None or new is None:
        return old is None and new is None
    return abs(float(old) - float(new)) < 0.05 if kind == "NUMBER" else old == new


def changes(item_id, want, have, fields):
    """Field writes for one row. Stage goes last: a row whose writes stop midway stays non-terminal and is retried."""
    kinds = {name: kind for name, kind, _ in FIELDS}
    out = []
    for name, value in sorted(want.items(), key=lambda kv: kv[0] == "Stage"):
        if not same(kinds[name], have.get(name), value):
            field = fields[name]
            out.append(f'{{projectId:$p,itemId:{json.dumps(item_id)},fieldId:{json.dumps(field["id"])}'
                       + (f",value:{{{literal(kinds[name], value, field)}}}}}" if value is not None else "}"))
    return out


def write(pid, ops):
    for i in range(0, len(ops), BATCH):
        if i:
            time.sleep(PAUSE)
        body = " ".join(
            f"m{k}:{'updateProjectV2ItemFieldValue' if 'value:' in op else 'clearProjectV2ItemFieldValue'}(input:{op})"
            "{clientMutationId}" for k, op in enumerate(ops[i:i + BATCH]))
        graphql(f"mutation($p:ID!){{{body}}}", p=pid)


def add_items(pid, nodes):
    """Project item IDs for new content node IDs."""
    out = {}
    nodes = list(nodes.items())
    for i in range(0, len(nodes), BATCH):
        if i:
            time.sleep(PAUSE)
        chunk = nodes[i:i + BATCH]
        body = " ".join(f"a{k}:addProjectV2ItemById(input:{{projectId:$p,contentId:{json.dumps(node)}}}){{item{{id}}}}"
                        for k, (_, node) in enumerate(chunk))
        data = graphql(f"mutation($p:ID!){{{body}}}", p=pid)
        out.update({n: data[f"a{k}"]["item"]["id"] for k, (n, _) in enumerate(chunk)})
    return out


def needed_runs(f, numbers):
    """Runs whose jobs the records need: each PR's own and merge-group runs, for a merged PR its main push run plus the next
    three (a newer pending upload cancels an older one), and an idea's Mac builds. Builds and a PR's tests also while they go on."""
    out = {}
    for p in numbers:
        for r in f.ci_runs.get(p, []) + f.builds.get(p, []):
            out[r["id"]] = r
        own = f.own_push(p)
        if own is not None:
            out.update((r["id"], r) for r in f.pushes()[own:own + 4])
    return [r for r in out.values() if r["status"] == "completed" or r["path"] == flow.BUILDER or r["event"] == "pull_request"]


def archive(pid, rows):
    for i in range(0, len(rows), BATCH):
        body = " ".join(f"a{k}:archiveProjectV2Item(input:{{projectId:$p,itemId:{json.dumps(item)}}}){{clientMutationId}}"
                        for k, item in enumerate(list(rows.values())[i:i + BATCH]))
        graphql(f"mutation($p:ID!){{{body}}}", p=pid)
    return len(rows)


def report(lines):
    print(" ".join(f"{k}: {v}." for k, v in lines))
    if SUMMARY:
        with open(SUMMARY, "a") as out:
            out.write("| " + " | ".join(k for k, _ in lines) + " |\n|" + "---|" * len(lines) + "\n| "
                      + " | ".join(str(v) for _, v in lines) + " |\n")


def sync(repo, now, cap, budget):
    org = repo.split("/")[0]
    project = ensure_project(org)
    fields = ensure_fields(project["id"])
    ensure_views(org, project, fields)
    current = project_items(project["id"], repo)
    source = flow_fetch.Source(repo, budget=budget, workers=4)
    known = flow_fetch.items(source)
    archived = archive(project["id"], stale(current, known))
    backlog = select(known, current, now, 10 ** 6)
    todo = backlog[:cap] if len(backlog) <= cap else select(known, current, now, cap)
    base = flow.Flow({"items": known, "events": {}, "runs": {}, "jobs": {}}, now)
    linked = {n: {n} | base.prs_of[n] | base.ideas_of[n] | {p for i in base.ideas_of[n] for p in base.prs_of[i]}
              for n in todo}
    prs = [n for n in set().union(*linked.values()) if known[n]["pr"]]
    # Not only with PRs: an idea has none while a Mac builds it.
    snap = {"items": known, "events": {}, "runs": flow_fetch.runs(source, now - BUILDS_BACK, now, "mac-builder.yml"), "jobs": {},
            "attempts": {}, "pushed": flow_fetch.pushed(source.get, repo)} | flow_fetch.starts(source)
    since = max(min((flow.ts(known[n]["created"]) for n in prs), default=now) - timedelta(hours=1),
                now - timedelta(days=60))
    if prs:
        snap["runs"] |= flow_fetch.runs(source, since, now, "ci.yml")
    runs_index = flow.Flow(snap, now)
    done, added, writes, unread = [], 0, 0, set()
    # Chunk by chunk, reads then writes: a time limit or the read budget only stops the chunks not yet written.
    for i in range(0, len(todo), 10):
        chunk = todo[i:i + 10]
        need = sorted(set().union(*(linked[n] for n in chunk)) - set(snap["events"]))
        wanted = needed_runs(runs_index, [p for n in chunk for p in linked[n]])
        missing = [r for r in wanted if r["id"] not in snap["jobs"]]
        reruns = [r for r in wanted if r["attempt"] > 1 and r["id"] not in snap["attempts"]]
        # A jobs list over 100 rows takes a second page; a re-run reads one row per earlier attempt.
        if source.calls + len(need) + 2 * len(missing) + sum(r["attempt"] - 1 for r in reruns) > budget:
            break
        snap["events"].update(flow_fetch.timelines(source, [known[n] for n in need]))
        snap["jobs"].update(flow_fetch.jobs(source, missing))
        snap["attempts"].update(flow_fetch.attempts(source, reruns))
        unread |= {r["id"] for r in missing if r["id"] not in snap["jobs"]}
        unread |= {r["id"] for r in reruns if r["id"] not in snap["attempts"]}
        f = flow.Flow(snap, now)
        new = add_items(project["id"], {n: known[n]["node"] for n in chunk if n not in current})
        ops = []
        for n in chunk:
            want = values(f.record(n), fields, now)
            mine = {r["id"] for r in needed_runs(runs_index, linked[n])}
            if mine & unread:
                # Keep the last known costs, rounds and upload rather than write numbers from partial reads.
                for name in METRICS:
                    want.pop(name, None)
            item_id = current[n]["id"] if n in current else new[n]
            ops += changes(item_id, want, current.get(n, {}).get("values", {}), fields)
        write(project["id"], ops)
        done += chunk
        added, writes = added + len(new), writes + len(ops)
    left = [n for n in backlog if n not in set(done)]
    oldest = min(left, key=lambda n: known[n]["created"], default=None)
    report([("Mode", "full"), ("Project", f"#{project['number']}"), ("Checked", len(done)), ("Selected", len(todo)),
            ("Left", len(left)), ("Added", added), ("Archived", archived), ("Field writes", writes),
            ("Read attempts", f"{source.calls} of {budget}"), ("Unread runs", len(unread)),
            ("Oldest pending", f"#{oldest} filed {known[oldest]['created'][:10]}" if oldest else "none"),
            ("CI history from", since.date().isoformat())])
    if todo and not done:
        raise SystemExit("Project sync made no progress with work left; see the read attempts and unread runs.")


def main():
    mode = os.environ.get("FLOW_MODE") or "full"
    cap = int(os.environ.get("FLOW_CAP") or 300)
    budget = int(os.environ.get("FLOW_BUDGET") or (800 if mode == "update" else 2500))
    if mode not in ("full", "daily", "update") or not 1 <= cap <= 1000 or not 100 <= budget <= 4000:
        raise ValueError("Invalid limits")
    repo, now = os.environ["GH_REPO"], datetime.now(timezone.utc).replace(microsecond=0)
    if mode == "update":
        from . import project_update
        project_update.update(repo, now, budget)
    elif mode == "daily" and project_wake.daily_done(project_wake.sync_runs(flow_fetch.Source(repo).get, repo, now), now):
        # Cron and the controller fallback can both start one; the second finds the first and stops.
        report([("Mode", "daily"), ("Full run", "already done since the daily anchor")])
    else:
        sync(repo, now, cap, budget)


if __name__ == "__main__":
    try:
        main()
    except flow_fetch.BudgetExceeded:
        sys.exit("Project sync stopped at its read budget; the next run continues.")
