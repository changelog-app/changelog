"""Event update of the org Project (ADR 0021; `FLOW_MODE=update`, started by the controller's `project` job or a Mac build).

Rows: issues and PRs whose stage inputs changed since the last successful sync run started (`project_wake.changes`),
plus their linked ideas, PRs and batch partners (same-repository closing references and `Part of` lines, both ways), plus
every open idea and PR: what one waits for changes with the others. Current state only: no Project scan, no CI history or
cost reads; Mac builds of the last weeks, jobs only of open ideas' builds that aren't over or failed and of open PRs' tests
that go on or failed for `github-actions[bot]`, CI runs only for open PRs. Writes Stage, Kind, dates and "Right now"; the
daily full run keeps CI rounds, Mac minutes and TestFlight. Rows over LIMIT wait for the daily full run."""

from datetime import timedelta
import json
from urllib.parse import urlencode

from . import flow, flow_fetch, project_sync as ps, project_wake as pw

LIMIT = 40
WIDEN_PAGES = 3
ROWS_QUERY = ("query($ids:[ID!]!){nodes(ids:$ids){... on Issue{number projectItems(first:10){nodes{id isArchived "
              "project{id} " + ps.FIELD_VALUES + "}}} ... on PullRequest{number projectItems(first:10){nodes{id "
              "isArchived project{id} " + ps.FIELD_VALUES + "}}}}}")


# PRs that mention an issue, newest 100; `%s` takes the cursor of the page after it.
MENTIONS = ("timelineItems(last:100,%sitemTypes:[CROSS_REFERENCED_EVENT]){pageInfo{hasPreviousPage startCursor} "
            "nodes{... on CrossReferencedEvent{source{... on PullRequest{number body headRefName isCrossRepository repository{nameWithOwner}}}}}}")


def closed_by(source, numbers):
    """{issue: [PR numbers in this repository that close it, name it in a `Part of` line or come from its Mac build]}, merged
    and closed PRs included, 40 issues a query."""
    owner, name = source.repo.split("/")
    out, numbers = {}, sorted(numbers)
    for i in range(0, len(numbers), 40):
        fields = " ".join(f"i{n}:issue(number:{int(n)}){{closedByPullRequestsReferences(first:20,includeClosedPrs:true)"
                          "{nodes{number repository{nameWithOwner}}} " + MENTIONS % "" + "}" for n in numbers[i:i + 40])
        data = source.graphql(f'query{{repository(owner:{json.dumps(owner)},name:{json.dumps(name)}){{{fields}}}}}')
        for n in numbers[i:i + 40]:
            issue = data["repository"].get(f"i{n}") or {}
            nodes = list((issue.get("closedByPullRequestsReferences") or {}).get("nodes") or [])
            page = issue.get("timelineItems") or {}
            while True:
                mentions = [(e or {}).get("source") or {} for e in page.get("nodes") or []]
                nodes += [pr for pr in mentions if str(n) in flow_fetch.PART_LINE.findall(pr.get("body") or "")
                          or not pr.get("isCrossRepository") and flow.built_idea(pr.get("headRefName")) == n]
                info = page.get("pageInfo") or {}
                if not info.get("hasPreviousPage"):
                    break
                before = MENTIONS % f"before:{json.dumps(info['startCursor'])},"
                older = source.graphql(f"query{{repository(owner:{json.dumps(owner)},name:{json.dumps(name)})"
                                       f"{{issue(number:{int(n)}){{{before}}}}}}}")
                page = (older["repository"].get("issue") or {}).get("timelineItems") or {}
            out[n] = sorted({x["number"] for x in nodes if x["repository"]["nameWithOwner"] == source.repo})
    return out


def linked(source, seeds, known):
    """Facts for the seeds, the PRs closing seed issues, the issues seed PRs close, and one more round of each, so
    an idea's stage sees every open PR and a batch PR's other ideas see theirs. `known`: facts already read."""

    def facts(numbers):
        for n in sorted(set(numbers) - set(known)):
            known[n] = flow_fetch.issue_facts(source.get(f"repos/{source.repo}/issues/{n}"))

    def named(numbers):
        """The issues among `Part of` numbers: free text, so one may not exist or be a PR."""
        out = set()
        for n in sorted(numbers):
            if n not in known:
                try:
                    row = flow_fetch.issue_facts(source.get(f"repos/{source.repo}/issues/{n}"))
                except flow_fetch.GitHubOperationError as error:
                    if not str(error).endswith(("HTTP 404", "HTTP 410")):
                        raise
                    continue
                if row["pr"]:
                    continue
                known[n] = row
            if not known[n]["pr"]:
                out.add(n)
        return out

    facts(seeds)
    issues, prs = {n for n in seeds if not known[n]["pr"]}, {n for n in seeds if known[n]["pr"]}
    done_issues, done_prs = set(), set()
    for _ in range(2):
        prs |= {p for found in closed_by(source, issues - done_issues).values() for p in found}
        done_issues |= issues
        new = prs - done_prs
        facts(new)
        links = flow_fetch.closing_links(source, new)
        for p in sorted(new):
            if "head" not in known[p]:
                known[p].update(flow_fetch.pull_facts(source.get(f"repos/{source.repo}/pulls/{p}")))
            known[p].update(fixes=links[p], links=True)
        done_prs |= new
        parts = {t for p in new for t in known[p]["part"]}
        parts |= {flow.built_idea(known[p]["head"]) for p in new if not known[p]["fork"]} - {None}
        issues = {t for p in new for t in links[p]} | named(parts)
        issues -= done_issues
        facts(issues)
        prs = set()
    return known


def board_rows(pid, known, numbers):
    """{number: {"id", "values"}} for rows already on the board (archived rows are left alone: None)."""
    out, ids = {}, [known[n]["node"] for n in numbers]
    for i in range(0, len(ids), 20):
        for node in ps.graphql(ROWS_QUERY, ids=ids[i:i + 20])["nodes"]:
            if not node:
                continue
            row = next((r for r in node["projectItems"]["nodes"] if r["project"]["id"] == pid), None)
            if row is not None:
                out[node["number"]] = None if row["isArchived"] else {"id": row["id"], "values": ps.row_values(row)}
    return out


def ci_runs(source, item):
    query = urlencode({"branch": item["head"], "event": "pull_request", "per_page": 100})
    return {r["id"]: flow_fetch.run_facts(r)
            for r in source.get(f"repos/{source.repo}/actions/workflows/ci.yml/runs?{query}")["workflow_runs"]}


def scope(known, changed):
    """Rows to write, newest change first, then what is open, then other linked rows; in-scope only (no canaries)."""
    order = sorted(changed, key=lambda n: (changed[n], n), reverse=True)
    order += sorted(set(known) - set(changed), key=lambda n: (known[n]["state"] == "open", n), reverse=True)
    return [n for n in order if ps.in_scope(known[n])]


def update(repo, now, budget):
    source = flow_fetch.Source(repo, budget=budget, workers=4, once=True)
    runs = source.get(f"repos/{repo}/actions/workflows/{pw.WORKFLOW}/runs?status=success&per_page=1")["workflow_runs"]
    since = pw.since(runs, now)
    changed, complete = pw.changes(source.get, repo, since)
    if not complete:
        # A list ran past its page limit: every issue or PR touched since then, newest first.
        query = urlencode({"state": "all", "since": pw.stamp(since), "sort": "updated", "direction": "desc",
                           "per_page": 100})
        for page in range(1, WIDEN_PAGES + 1):
            rows = source.get(f"repos/{repo}/issues?{query}&page={page}")
            for r in rows:
                changed.setdefault(r["number"], r["updated_at"])
            if len(rows) < 100:
                break
    lines = [("Mode", "update"), ("Since", pw.stamp(since)), ("Changed", len(changed))]
    if not changed:
        ps.report(lines + [("Rows", 0), ("Read attempts", f"{source.calls} of {budget}")])
        return
    project = ps.ensure_project(repo.split("/")[0])
    fields = ps.ensure_fields(project["id"])
    # Every open issue and PR: an idea may wait for any of them, and one that isn't here is closed.
    known = {r["number"]: flow_fetch.issue_facts(r) for r in source.pages(f"repos/{repo}/issues?state=open")}
    for r in source.pages(f"repos/{repo}/pulls?state=open"):
        if r["number"] in known:
            known[r["number"]].update(flow_fetch.pull_facts(r))
    ideas, pushed = {n for n, i in known.items() if i["idea"]}, flow_fetch.pushed(source.get, repo)
    prs = {n for n, i in known.items() if i["pr"]}
    known = linked(source, {*changed, *ideas, *prs, *(flow.built_idea(under) for under in pushed.values() if under)}, known)
    rows = scope(known, changed)
    rows, left = rows[:LIMIT], rows[LIMIT:]
    base = flow.Flow({"items": known, "events": {}, "runs": {}, "jobs": {}}, now)
    # An idea's stage reads its open PRs' timelines and runs, even when the PR row itself waits.
    need = set(rows) | {p for n in rows for p in base.prs_of[n]}
    snap = {"items": known, "events": flow_fetch.timelines(source, [known[n] for n in sorted(need)]),
            "runs": flow_fetch.runs(source, now - ps.BUILDS_BACK, now, "mac-builder.yml"), "jobs": {}, "attempts": {},
            "pushed": pushed} | flow_fetch.starts(source)
    for n in sorted(need):
        if known[n]["pr"] and known[n]["state"] == "open" and known[n].get("head"):
            snap["runs"].update(ci_runs(source, known[n]))
    f = flow.Flow(snap, now)
    snap["jobs"].update(flow_fetch.jobs(source, [r for n in ideas for r in f.builds.get(n, []) if r["conclusion"] in (None, "failure")]
                                        + [r for n in need for r in f.ci_runs.get(n, []) if r["status"] != "completed"
                                           # Red without a job? Only a run GitHub started for a bot's push can be.
                                           or (r["conclusion"], r["trigger"]) == ("failure", "github-actions[bot]")]))
    current = board_rows(project["id"], known, rows)
    rows = [n for n in rows if current.get(n, {}) is not None]
    new = ps.add_items(project["id"], {n: known[n]["node"] for n in rows if n not in current})
    ops = []
    for n in rows:
        want = {k: v for k, v in ps.values(f.record(n), fields, now).items() if k not in ps.METRICS}
        ops += ps.changes(current[n]["id"] if n in current else new[n], want, current.get(n, {}).get("values", {}),
                          fields)
    ps.write(project["id"], ops)
    ps.report(lines + [("Rows", len(rows)), ("Added", len(new)), ("Field writes", len(ops)),
                       ("Left for the daily run", len(left)), ("Read attempts", f"{source.calls} of {budget}")])
