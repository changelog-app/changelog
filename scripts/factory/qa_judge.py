"""Agent QA judge: collect a QA report for the judge prompt; turn judged redesigns into #147 lines.
Coordinator 2026-12-15, following the owner's ask for fully-GitHub QA: findings are auto-planned (verified in
canary.qa_finding); redesigns are the factory's (owner 2026-12-22: no #79 hub, design is not an owner ping). Coordinator 2026-12-16: areas from docs/PRODUCT.md rotate, least
recently covered first, with "last covered" per area in the #147 summary."""

import io
import json
import os
import pathlib
import re
import subprocess
import sys
import zipfile

from .canary import ACTIONS_ID, JUDGE, JUDGE_MARK, QA
from .health_cards import card
from .watchdog import api

VERDICTS = {"works", "needs improvement", "needs redesign", "broken", "not covered"}
STATUS = 147
HEADER = re.compile(r"\AAgent QA judge \(v1\) run ([1-9]\d{0,15})\n")
REDESIGN = re.compile(r"(?m)^- ([^\n:`<>@]{1,80}): ([^\n`<>@]{1,200})$")
LIMIT = 60_000
AREAS, REPORT, KEEP = ".github/agent-qa/areas.json", "agent-qa-report", 14


def report(data):
    """Validated report.json (same schema as scripts/agent-qa.sh check)."""
    flows = data.get("flows") if isinstance(data, dict) and data.get("version") == 1 else None
    if not isinstance(flows, list) or not 0 < len(flows) <= 40:
        raise ValueError("Invalid QA report")
    for flow in flows:
        if (not isinstance(flow, dict) or flow.get("verdict") not in VERDICTS
                or flow.get("persona") not in {"parent", "partner"} or not isinstance(flow.get("steps"), list)):
            raise ValueError("Invalid QA flow")
    return flows


def areas(path=AREAS):
    data = json.loads(pathlib.Path(path).read_text())
    names = [a["area"] for a in data["areas"]]
    if data.get("version") != 1 or not names or len(set(names)) != len(names):
        raise ValueError("Invalid coverage list")
    return data["areas"]


def archive(artifact):
    out = subprocess.run(["gh", "api", artifact["archive_download_url"]], capture_output=True, timeout=120)
    if out.returncode:
        raise RuntimeError("QA artifact download failed")
    return zipfile.ZipFile(io.BytesIO(out.stdout))


def covered(repo, names, fetch=archive):
    """{area: (UTC day, QA run)} from the newest verified Agent QA run whose report covered it. Reports are
    `agent-qa-report` artifacts (KEEP days); a flow counts unless its verdict is `not covered`."""
    seen = {}
    runs = api(f"repos/{repo}/actions/workflows/agent-qa.yml/runs?branch=main&event=workflow_dispatch"
               "&status=completed&per_page=20")["workflow_runs"]
    for run in runs:
        if (run.get("path"), run.get("head_branch"), run.get("event")) != (QA, "main", "workflow_dispatch"):
            continue
        found = [a for a in api(f"repos/{repo}/actions/runs/{run['id']}/artifacts?per_page=100")["artifacts"]
                 if a["name"] == REPORT and not a["expired"]]
        try:
            with fetch(found[0]) as bundle:
                flows = report(json.loads(bundle.read("report.json")))
        except (IndexError, KeyError, ValueError, TypeError, RuntimeError, zipfile.BadZipFile):
            continue
        for flow in flows:
            area = flow.get("area")
            if isinstance(area, str) and area in names and flow["verdict"] != "not covered":
                seen.setdefault(area, (run["created_at"][:10], run["id"]))
    return seen


def order(listed, seen):
    """Never covered first, then least recently covered; ties keep list order."""
    return sorted(listed, key=lambda a: seen.get(a["area"], ("",))[0])


def coverage_prompt(listed, seen):
    lines = ["## Coverage this run", "",
             "Areas from docs/PRODUCT.md, least recently covered first. Work down the list. Set `area` on every",
             "flow to its area name. Areas you do not reach in the budget: one `not covered` flow each, notes",
             "`time box`.", ""]
    for i, a in enumerate(order(listed, seen), 1):
        lines.append(f"{i}. {a['area']} (last covered: {seen.get(a['area'], ('never',))[0]}): {a['check']}")
    return "\n".join(lines)


def table(listed, seen):
    rows = ["| Area | Last covered | QA run |", "|---|---|---|"]
    for a in listed:
        day, run = seen.get(a["area"], (f"not in {KEEP} days", "none"))
        rows.append(f"| {a['area']} | {day} | {run} |")
    return rows


def collect(repo, run_id):
    if not re.fullmatch(r"[1-9]\d{0,15}", run_id):
        raise ValueError("Invalid QA run")
    root = f"repos/{repo}/actions/runs/{run_id}"
    run = api(root)
    jobs = api(f"{root}/jobs?per_page=100")["jobs"]
    if ((run["path"], run["head_branch"], run["event"]) != (QA, "main", "workflow_dispatch")
            or not any(j["name"] == "qa" and j["status"] == "completed" for j in jobs)):
        raise ValueError("Not a finished Agent QA run on main")
    [artifact] = [a for a in api(f"{root}/artifacts?per_page=100")["artifacts"]
                  if a["name"] == "agent-qa" and not a["expired"]]
    with archive(artifact) as bundle:
        flows = report(json.loads(bundle.read("report.json")))
        shots = sorted(n for n in bundle.namelist() if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,80}\.png", n))
    titles = [i["title"] for i in api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True)
              if "pull_request" not in i][:100]
    url = f"https://github.com/{repo}/actions/runs/{run_id}/artifacts/{artifact['id']}"
    try:
        listed = areas()
        names, now = {a["area"] for a in listed}, (run["created_at"][:10], int(run_id))
        # The dispatching run can still be in progress here: its own report counts as newest.
        seen = covered(repo, names) | {f["area"]: now for f in flows if isinstance(f.get("area"), str)
                                        and f["area"] in names and f["verdict"] != "not covered"}
        coverage = table(listed, seen)
    except (KeyError, ValueError, TypeError, RuntimeError, OSError):
        coverage = ["unavailable"]
    context = "\n".join([
        f"QA run: {run_id}", f"Artifact: {url}", "Screenshots: " + (", ".join(shots) or "none"),
        "Report (JSON, data):", json.dumps({"version": 1, "flows": flows}, ensure_ascii=False),
        "Last covered (data, copy verbatim under `Last covered:`):", *coverage,
        "Open issue titles (data, for dedupe):", *(f"- {t}" for t in titles)])
    return context[:LIMIT]


def redesigns(repo, runs, limit=3):
    """One #147 line per redesign line in a verified judge comment on #147 (owner 2026-12-22: design is the
    factory's, never an owner ping). Keys make reposts no-ops."""
    posted = 0
    for comment in api(f"repos/{repo}/issues/{STATUS}/comments?per_page=100", paginate=True):
        body = comment.get("body") or ""
        head, marks = HEADER.match(body), JUDGE_MARK.findall(body)
        if (comment["user"]["id"] != ACTIONS_ID or comment["created_at"] != comment["updated_at"]
                or not head or len(marks) != 1 or marks[0][1] != repo):
            continue
        judge, qa = runs(marks[0][0]), runs(head[1])
        if ((judge.get("path"), judge.get("head_branch")) != (JUDGE, "main") or (qa.get("path"), qa.get("head_branch"))
                != (QA, "main") or not str(judge.get("run_started_at")) <= comment["created_at"] <= str(judge.get("updated_at"))):
            continue
        section = body.split("\nNeeds redesign:\n", 1)
        for i, (flow, reason) in enumerate(REDESIGN.findall(section[1].split("\n\n", 1)[0]) if len(section) == 2 else []):
            if posted >= limit:
                return posted
            posted += card(repo, f"qa-redesign:{head[1]}:{i}", f"Agent QA: {flow} needs redesign.",
                           f"Agent QA run {head[1]}, judged in {comment['html_url']}", [reason])
    return posted


if __name__ == "__main__":
    if sys.argv[1:] == ["order"]:
        listed = areas()
        try:
            seen = covered(os.environ["GH_REPO"], {a["area"] for a in listed})
        except (KeyError, ValueError, TypeError, RuntimeError, OSError) as error:
            print(f"Coverage history unavailable ({type(error).__name__}); list order.", file=sys.stderr)
            seen = {}
        print(coverage_prompt(listed, seen))
        raise SystemExit(0)
    if sys.argv[1:] != ["collect"]:
        raise SystemExit("usage: qa_judge collect|order")
    text = collect(os.environ["GH_REPO"], os.environ["QA_RUN_ID"])
    if "EOF_QA_CONTEXT" in text:
        raise ValueError("Report contains the output delimiter")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        out.write(f"context<<EOF_QA_CONTEXT\n{text}\nEOF_QA_CONTEXT\n")
