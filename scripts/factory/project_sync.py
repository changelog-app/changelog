"""Hourly org Project sync (`factory-project.yml`): flow facts from `flow.py` into the Project "Development".

Reads issues, PRs and Actions with the factory App token and writes only Project items, field values, fields and
views. The Project is the state: finished items are skipped, so a normal hour costs tens of reads. History backfills
newest first, `FLOW_CAP` items per run. Logs counts only."""

from datetime import date, datetime, timedelta, timezone
import json
import math
import os
import re
import sys
import time

from . import flow, flow_fetch
from .watchdog import GitHubOperationError, command, failure

TITLE = "Development"
WEEK0 = date(2026, 12, 7)
WEEKS = 60
# (name, type, options). Type is the GraphQL data type; values are written as `kind` below.
FIELDS = [("Stage", "SINGLE_SELECT", flow.STAGES), ("Kind", "SINGLE_SELECT", flow.KINDS),
          ("Filed", "DATE", None), ("Design approved", "DATE", None), ("Planned", "DATE", None),
          ("Build started", "DATE", None), ("PR opened", "DATE", None), ("Merged", "DATE", None),
          ("On TestFlight", "DATE", None), ("Until", "DATE", None), ("CI rounds", "NUMBER", None),
          ("Red rounds", "NUMBER", None), ("Mac minutes", "NUMBER", None), ("Lead time (h)", "NUMBER", None),
          ("TestFlight build", "TEXT", None), ("Shipped week", "ITERATION", None)]
COLORS = {"Idea": "GRAY", "Design": "PINK", "Planned": "BLUE", "Building": "PURPLE", "In CI": "YELLOW",
          "Fixing": "RED", "Merge queue": "ORANGE", "Shipped": "GREEN", "Shelved": "GRAY"}
TERMINAL = {"Shipped", "Shelved"}
RECENT = timedelta(hours=3)
UPLOAD_WAIT = timedelta(hours=48)
DAY = re.compile(r"\A\d{4}-\d{2}-\d{2}\Z")
BATCH = 20
# Seconds between write batches: stays clear of secondary rate limits during backfill.
PAUSE = 1


def detail(out):
    """GitHub's own error text from a response body (GraphQL `errors`, REST `message`/`errors`); never the token."""
    if not isinstance(out, dict):
        return ""
    rows = out.get("errors") if isinstance(out.get("errors"), list) else []
    parts = [out.get("message", "")] + [
        " ".join(str(e.get(k, "")) for k in ("type", "code", "field", "message") if e.get(k)) if isinstance(e, dict)
        else str(e) for e in rows]
    return "; ".join(p for p in parts if p)[:500]


def call(args, body):
    """One gh api call with a JSON body. Raises with GitHub's error text so a red run says why."""
    result = command(["gh", "api", *args, "--input", "-"], input=json.dumps(body), capture_output=True, text=True)
    try:
        out = json.loads(result.stdout) if result.stdout.strip() else None
    except ValueError:
        out = None
    if result.returncode or out is None or isinstance(out, dict) and out.get("errors"):
        raise GitHubOperationError("GitHub request failed: " + (detail(out) or str(failure(result.stderr))))
    return out


def graphql(query, **variables):
    return call(["graphql"], {"query": query, "variables": variables})["data"]


def rest_post(path, body):
    return call(["--method", "POST", path, "-H", "X-GitHub-Api-Version: 2026-03-10"], body)


def ensure_project(org):
    data = graphql("query($o:String!,$q:String!){organization(login:$o){id projectsV2(first:20,query:$q){nodes{"
                   "id number title closed}}}}", o=org, q=TITLE)["organization"]
    found = [p for p in data["projectsV2"]["nodes"] if p["title"] == TITLE and not p["closed"]]
    if found:
        return min(found, key=lambda p: p["number"])
    # New org projects are private. Visibility stays an owner setting (run 51256549651: the App can't change it).
    made = graphql("mutation($o:ID!,$t:String!){createProjectV2(input:{ownerId:$o,title:$t}){projectV2{id number title}}}",
                   o=data["id"], t=TITLE)["createProjectV2"]["projectV2"]
    try:
        graphql("mutation($p:ID!,$d:String!){updateProjectV2(input:{projectId:$p,shortDescription:$d}){projectV2{id}}}",
                p=made["id"], d="All development, kept current by the factory every hour.")
    except GitHubOperationError as error:
        print(f"::warning::Project description not set: {error}")
    return made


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
        elif options and set(options) - {o["name"] for o in have[name]["options"]}:
            names = {o["name"] for o in have[name]["options"]}
            keep = [{"id": o["id"], "name": o["name"], "color": COLORS.get(o["name"], "GRAY"), "description": ""}
                    for o in have[name]["options"]]
            add = [{"name": o, "color": COLORS.get(o, "GRAY"), "description": ""} for o in options if o not in names]
            graphql("mutation($i:UpdateProjectV2FieldInput!){updateProjectV2Field(input:$i){clientMutationId}}",
                    i={"fieldId": have[name]["id"], "singleSelectOptions": keep + add})
            changed = True
    if changed:
        have = {f["name"]: f for f in graphql(FIELD_QUERY, p=pid)["node"]["fields"]["nodes"] if f}
    return have


def views(fields):
    """Views created once by name (REST views API). Roadmap dates and Insights charts are owner clicks."""
    fid = {name: f["databaseId"] for name, f in fields.items()}
    pick = lambda *names: [fid[n] for n in names if n in fid]
    return [
        {"name": "Board", "layout": "board", "filter": "kind:Idea is:open", "vertical_group_by": pick("Stage"),
         "visible_fields": pick("Title", "Labels", "Build started", "Red rounds")},
        {"name": "Needs my decision", "layout": "table", "filter": 'is:open label:"needs:decision"',
         "visible_fields": pick("Title", "Kind", "Stage", "Labels", "Filed"), "sort_by": [[fid["Filed"], "asc"]]},
        {"name": "In flight", "layout": "table", "filter": 'is:open stage:Building,"In CI",Fixing,"Merge queue"',
         "group_by": pick("Stage"), "visible_fields": pick("Title", "Kind", "Build started", "PR opened", "CI rounds",
                                                           "Red rounds", "Mac minutes"),
         "sort_by": [[fid["Build started"], "asc"]]},
        {"name": "Shipped, last 7 days", "layout": "table", "filter": "kind:Idea stage:Shipped merged:>=@today-7d",
         "visible_fields": pick("Title", "Merged", "Lead time (h)", "CI rounds", "Red rounds", "Mac minutes",
                                "TestFlight build"), "sort_by": [[fid["Merged"], "desc"]]},
        {"name": "Filed to merged", "layout": "roadmap", "filter": "kind:Idea -stage:Shelved"},
        {"name": "Factory PRs", "layout": "table", "filter": 'kind:"Factory PR"',
         "visible_fields": pick("Title", "Stage", "PR opened", "Merged", "CI rounds", "Mac minutes"),
         "sort_by": [[fid["PR opened"], "desc"]]},
    ]


def ensure_views(org, project, fields):
    have = {v["name"] for v in graphql("query($p:ID!){node(id:$p){... on ProjectV2{views(first:50){nodes{name}}}}}",
                                       p=project["id"])["node"]["views"]["nodes"]}
    for view in views(fields):
        if view["name"] not in have:
            try:
                rest_post(f"orgs/{org}/projectsV2/{int(project['number'])}/views", view)
            except GitHubOperationError as error:
                # Views are convenience; field values still sync. The owner can add a missing view by hand.
                print(f"::warning::Project view not created: {view['name']}: {error}")


ITEMS_QUERY = (
    "query($p:ID!,$a:String){node(id:$p){... on ProjectV2{items(first:100,after:$a){pageInfo{hasNextPage endCursor}"
    "nodes{id content{... on Issue{number repository{nameWithOwner}} ... on PullRequest{number repository{nameWithOwner}}}"
    "fieldValues(first:40){nodes{"
    "... on ProjectV2ItemFieldSingleSelectValue{name field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldDateValue{date field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldNumberValue{number field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldTextValue{text field{... on ProjectV2FieldCommon{name}}}"
    "... on ProjectV2ItemFieldIterationValue{iterationId field{... on ProjectV2FieldCommon{name}}}"
    "}}}}}}}")


def project_items(pid, repo):
    """{number: {"id": item id, "values": {field: value}}} for this repository's items."""
    out, after = {}, None
    ours = {name for name, _, _ in FIELDS}
    while True:
        page = graphql(ITEMS_QUERY, p=pid, a=after)["node"]["items"]
        for node in page["nodes"]:
            content = node.get("content") or {}
            if (content.get("repository") or {}).get("nameWithOwner") != repo:
                continue
            values = {}
            for v in node["fieldValues"]["nodes"]:
                name = ((v or {}).get("field") or {}).get("name")
                if name in ours:
                    values[name] = next(v[k] for k in ("name", "date", "number", "text", "iterationId") if k in v)
            out[content["number"]] = {"id": node["id"], "values": values}
        if not page["pageInfo"]["hasNextPage"]:
            return out
        after = page["pageInfo"]["endCursor"]


def in_scope(item):
    return item["pr"] or item["idea"] or item["state"] == "open" and flow.ASK in item["labels"]


def select(known, current, now, cap):
    """Items to recompute, highest priority first: not in the Project yet (newest first), then open or recently
    changed, then shipped items still waiting for their TestFlight build."""
    todo = []
    for n, item in known.items():
        row = current.get(n)
        if not in_scope(item) and row is None:
            continue
        values = row["values"] if row else {}
        recent = now - flow.ts(item["updated"]) <= RECENT
        merged = values.get("Merged")
        waiting = (values.get("Stage") == "Shipped" and not values.get("On TestFlight") and merged
                   and now - datetime.fromisoformat(merged).replace(tzinfo=timezone.utc) <= UPLOAD_WAIT)
        if row is None:
            todo.append((0, -n))
        elif values.get("Stage") not in TERMINAL or recent:
            todo.append((1, -n))
        elif waiting:
            todo.append((2, -n))
    return [-n for _, n in sorted(todo)[:cap]]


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
            "Mac minutes": rec["mac"] if has_pr else None,
            "Lead time (h)": round(rec["lead_h"], 1) if rec["lead_h"] is not None else None,
            "TestFlight build": str(int(rec["build"])) if rec["build"] else None,
            "Shipped week": week_id(fields, rec["merged"]) if rec["stage"] == "Shipped" else None}


def literal(kind, value, field):
    """GraphQL value literal, validated: only dates, numbers, option and iteration IDs, and digit text get written."""
    if kind == "SINGLE_SELECT":
        option = next(o["id"] for o in field["options"] if o["name"] == value)
        return "singleSelectOptionId:" + json.dumps(option)
    if kind == "DATE" and DAY.match(value):
        return "date:" + json.dumps(value)
    if kind == "NUMBER" and isinstance(value, (int, float)) and math.isfinite(value):
        return f"number:{float(value)}"
    if kind == "TEXT" and value.isdigit():
        return "text:" + json.dumps(value)
    if kind == "ITERATION" and re.fullmatch(r"[A-Za-z0-9_-]{1,64}", value):
        return "iterationId:" + json.dumps(value)
    raise ValueError("Invalid field value")


def same(kind, old, new):
    if old is None or new is None:
        return old is None and new is None
    return abs(float(old) - float(new)) < 0.05 if kind == "NUMBER" else old == new


def changes(item_id, want, have, fields):
    kinds = {name: kind for name, kind, _ in FIELDS}
    out = []
    for name, value in want.items():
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
    """CI runs whose jobs the records need: each PR's own and merge-group runs, and for a merged PR its main push
    run plus the next three (a newer pending upload cancels an older one)."""
    out = {}
    for p in numbers:
        for r in f.ci_runs[p]:
            out[r["id"]] = r
        own = f.own_push(p)
        if own is not None:
            out.update((r["id"], r) for r in f.pushes()[own:own + 4])
    return [r for r in out.values() if r["status"] == "completed"]


def sync(repo, now, cap, budget):
    org = repo.split("/")[0]
    project = ensure_project(org)
    fields = ensure_fields(project["id"])
    ensure_views(org, project, fields)
    current = project_items(project["id"], repo)
    source = flow_fetch.Source(repo, budget=budget, workers=4)
    known = flow_fetch.items(source)
    todo = select(known, current, now, cap)
    base = flow.Flow({"items": known, "events": {}, "runs": {}, "jobs": {}}, now)
    linked = {n: {n} | base.prs_of[n] | base.ideas_of[n] | {p for i in base.ideas_of[n] for p in base.prs_of[i]}
              for n in todo}
    prs = [n for n in set().union(*linked.values()) if known[n]["pr"]]
    snap = {"items": known, "events": {}, "runs": {}, "jobs": {}}
    if prs:
        start = min(flow.ts(known[n]["created"]) for n in prs) - timedelta(hours=1)
        snap["runs"] = flow_fetch.runs(source, max(start, now - timedelta(days=60)), now, "ci.yml")
    runs_index = flow.Flow(snap, now)
    done = added = writes = 0
    # Chunk by chunk, reads then writes: a time limit or the read budget only stops the chunks not yet written
    # (run 51265112088 hit 20 min writing 300 items at the end and kept none of the field values it had read).
    for i in range(0, len(todo), 10):
        chunk = todo[i:i + 10]
        need = sorted(set().union(*(linked[n] for n in chunk)) - set(snap["events"]))
        missing = [r for r in needed_runs(runs_index, [p for n in chunk for p in linked[n] if known[p]["pr"]])
                   if r["id"] not in snap["jobs"]]
        # A jobs list over 100 rows takes a second page.
        if source.calls + len(need) + 2 * len(missing) > budget:
            break
        snap["events"].update(flow_fetch.timelines(source, [known[n] for n in need]))
        snap["jobs"].update(flow_fetch.jobs(source, missing))
        f = flow.Flow(snap, now)
        new = add_items(project["id"], {n: known[n]["node"] for n in chunk if n not in current})
        ops = []
        for n in chunk:
            item_id = current[n]["id"] if n in current else new[n]
            ops += changes(item_id, values(f.record(n), fields, now), current.get(n, {}).get("values", {}), fields)
        write(project["id"], ops)
        done, added, writes = done + len(chunk), added + len(new), writes + len(ops)
    print(f"Project {project['number']}: {done} of {len(todo)} items checked, {added} added, {writes} field writes, "
          f"{source.calls} reads.")


def main():
    cap = int(os.environ.get("FLOW_CAP") or 80)
    budget = int(os.environ.get("FLOW_BUDGET") or 2500)
    if not 1 <= cap <= 1000 or not 100 <= budget <= 4000:
        raise ValueError("Invalid limits")
    sync(os.environ["GH_REPO"], datetime.now(timezone.utc).replace(microsecond=0), cap, budget)


if __name__ == "__main__":
    try:
        main()
    except flow_fetch.BudgetExceeded:
        sys.exit("Project sync stopped at its read budget; the next run continues.")
