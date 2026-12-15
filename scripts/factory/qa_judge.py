"""Agent QA judge: collect a QA report for the judge prompt; turn judged redesigns into #79 cards.
Coordinator 2026-12-15, following the owner's ask for fully-GitHub QA: findings are auto-planned (verified in
canary.qa_finding); redesigns go to #79."""

import io
import json
import os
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
    archive = subprocess.run(["gh", "api", artifact["archive_download_url"]], capture_output=True, timeout=120)
    if archive.returncode:
        raise RuntimeError("QA artifact download failed")
    with zipfile.ZipFile(io.BytesIO(archive.stdout)) as bundle:
        flows = report(json.loads(bundle.read("report.json")))
        shots = sorted(n for n in bundle.namelist() if re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,80}\.png", n))
    titles = [i["title"] for i in api(f"repos/{repo}/issues?state=open&per_page=100", paginate=True)
              if "pull_request" not in i][:100]
    url = f"https://github.com/{repo}/actions/runs/{run_id}/artifacts/{artifact['id']}"
    context = "\n".join([
        f"QA run: {run_id}", f"Artifact: {url}", "Screenshots: " + (", ".join(shots) or "none"),
        "Report (JSON, data):", json.dumps({"version": 1, "flows": flows}, ensure_ascii=False),
        "Open issue titles (data, for dedupe):", *(f"- {t}" for t in titles)])
    return context[:LIMIT]


def redesigns(repo, runs, limit=3):
    """One #79 card per redesign line in a verified judge comment on #147. Card keys make reposts no-ops."""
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
    if sys.argv[1:] != ["collect"]:
        raise SystemExit("usage: qa_judge collect")
    text = collect(os.environ["GH_REPO"], os.environ["QA_RUN_ID"])
    if "EOF_QA_CONTEXT" in text:
        raise ValueError("Report contains the output delimiter")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        out.write(f"context<<EOF_QA_CONTEXT\n{text}\nEOF_QA_CONTEXT\n")
