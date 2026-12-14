"""The narrow #84 daily idea. GitHub issue state and controller run evidence are separate."""

from datetime import date, datetime, timezone
import json
import os
import re

from .planner import parse_comment, revision
from .watchdog import api, write_json


LABEL = "factory:canary"
FILE = "docs/factory-canary.md"
CONTROLLER = ".github/workflows/factory-controller.yml"


def title(day):
    return f"Daily factory canary: {day.isoformat()}"


def marker(day):
    return f"<!-- factory-canary:v1:{day.isoformat()} -->"


def path(day):
    return FILE


def content(day):
    return f"Synthetic factory canary: {day.isoformat()}\n"


def lenses(day):
    return {
        "architecture": f"Replace the single line in {FILE} with `{content(day).rstrip()}`.",
        "design": "Keep one line with a final newline.",
        "security": "Change no other file, content, or file mode.",
        "test": "Run ci-core and ci-ios. Stop after two red CI rounds; the weekly retro must flag the stalled change.",
    }


def body(day, run_id):
    if not re.fullmatch(r"[1-9][0-9]*", str(run_id)):
        raise ValueError("Invalid controller run")
    return (f"### Problem\n\nExercise the daily synthetic factory path.\n\n### Desired outcome\n\n"
            f"{lenses(day)['architecture']}\n\n### Acceptance criteria\n\n"
            f"{lenses(day)['design']} {lenses(day)['security']} {lenses(day)['test']}\n\n"
            "### Sensitive areas\n\n- [ ] Data or privacy\n- [ ] Money or billing\n"
            f"- [ ] Authentication or authorization\n\n{marker(day)}\n<!-- factory-canary-run:{run_id} -->")


def creation_run(issue):
    match = re.search(r"\n<!-- factory-canary-run:([1-9][0-9]*) -->\Z", issue.get("body") or "")
    return int(match[1]) if match else None


def issue_day(issue):
    match = re.fullmatch(r"Daily factory canary: (\d{4}-\d\d-\d\d)", issue["title"])
    return date.fromisoformat(match[1]) if match else None


def trusted_issue(repo, issue, day=None):
    """Match the exact live REST issue, including closed issues for historical proof."""
    try:
        day = issue_day(issue) if day is None else day
        run = creation_run(issue)
        actor = issue["user"]
        when = datetime.fromisoformat(issue["created_at"])
        return (type(day) is date and run is not None and when.tzinfo is not None
                and when.astimezone(timezone.utc).date() == day and "pull_request" not in issue
                and type(issue["number"]) is int and issue["number"] > 0
                and issue["url"] == f"https://api.github.com/repos/{repo}/issues/{issue['number']}"
                and actor["type"] == "Bot" and actor["login"] == "github-actions[bot]" and actor["id"] == 41898282
                and LABEL in {label["name"] for label in issue["labels"]}
                and issue["title"] == title(day) and issue["body"] == body(day, run))
    except (AttributeError, KeyError, TypeError, ValueError):
        return False


def creation_verified(repo, issue, read, *, completed=False):
    """Only the main scheduled creation step may bind this issue to planner recovery."""
    run_id = creation_run(issue)
    root = f"repos/{repo}/actions/runs/{run_id}"
    run = read(root)
    if not (run["id"] == run_id and run["path"] == CONTROLLER and run["event"] == "schedule"
            and run["head_branch"] == "main" and run["run_attempt"] == 1
            and all(run[k]["full_name"] == repo for k in ("head_repository", "repository"))
            and (not completed or run["status"] == "completed")):
        return False
    result = read(root + "/attempts/1/jobs")
    if result["total_count"] != len(result["jobs"]):
        return False
    name = f"Created factory canary #{issue['number']}"
    return sum(step["name"] == name and step["conclusion"] == "success"
               for job in result["jobs"] if job["name"] == "plan-retry" and job["run_id"] == run_id
               and (not completed or job["conclusion"] == "success")
               for step in job["steps"]) == 1


def ensure_canary(repo, day):
    """Caller holds factory-plan-retry concurrency; never replay a POST with an unknown outcome."""
    root = f"repos/{repo}"
    if (type(day) is not date or repo != os.environ["GITHUB_REPOSITORY"]
            or os.environ["GITHUB_REF"] != "refs/heads/main" or os.environ["GITHUB_RUN_ATTEMPT"] != "1"
            or os.environ["GITHUB_EVENT_NAME"] != "schedule" or day != datetime.now(timezone.utc).date()):
        raise ValueError("Untrusted canary creation")
    rows = api(f"{root}/issues?state=all&since={day.isoformat()}T00:00:00Z&per_page=100", paginate=True)
    matches = [i for i in rows if "pull_request" not in i and i["user"]["id"] == 41898282
               and (i["title"] == title(day) or marker(day) in (i["body"] or "")
                    or i["created_at"][:10] == day.isoformat() and LABEL in {l["name"] for l in i["labels"]})]
    if matches:
        if len(matches) != 1 or not trusted_issue(repo, matches[0], day):
            raise ValueError("Ambiguous daily canary")
        return matches[0]
    if not any(l["name"] == LABEL for l in api(root + "/labels?per_page=100", paginate=True)):
        write_json(root + "/labels", "POST", {"name": LABEL, "color": "bfdadc"})
    issue = json.loads(write_json(root + "/issues", "POST", {
        "title": title(day), "body": body(day, os.environ["GITHUB_RUN_ID"]), "labels": [LABEL]}))
    if not trusted_issue(repo, issue, day):
        raise ValueError("Unconfirmed daily canary")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"created={issue['number']}", file=output)
    return issue


CHECKLIST = ("Architecture/simplicity", "Design/accessibility", "Security/privacy", "Test")


def plan_prompt(issue):
    fields = lenses(issue_day(issue))
    return ("Daily synthetic issue; use these four exact strings as both the checklist text and JSON lenses: "
            + json.dumps(fields) + ". Set risk low and decision_needed false. Include no extra prose.")


def exact_plan(repo, issue, comment):
    """Allow formatting differences in JSON, never extra instructions in the plan."""
    if not trusted_issue(repo, issue):
        return False
    try:
        day = issue_day(issue)
        if (comment["user"]["id"] != 41898282 or comment["created_at"] != comment["updated_at"]
                or datetime.fromisoformat(comment["created_at"]) < datetime.fromisoformat(issue["created_at"])
                or comment["issue_url"] != issue["url"]):
            return False
        raw = comment["body"]
        fields = lenses(day)
        plan = parse_comment(raw)
        if vars(plan) != fields | dict(risk="low", decision_needed=False, question="", options=(), recommendation=""):
            return False
        checklist = [f"- [ ] {label}: {text}" for label, text in zip(CHECKLIST, fields.values())]
        before, _, after = raw.partition("```json")
        if [line for line in before.splitlines() if line] != ["Factory plan (v1)", *checklist]:
            return False
        _, end, footer = after.partition("\n```")
        # gh-aw appends its own provenance after the model's single plan block.
        lines = [line for line in footer.splitlines() if line.strip()]
        return bool(end and planner_footer(repo, issue["number"], lines))
    except (KeyError, TypeError, ValueError):
        return False


def planner_footer(repo, number, lines):
    from urllib.parse import quote

    if len(lines) != 4 or lines[1] != f"<!-- gh-aw-workflow-call-id: {repo}/factory-planner -->":
        return False
    metadata = re.fullmatch(r"<!-- gh-aw-execution: (\{[^\n<>]*\}) -->", lines[3])
    if not metadata:
        return False
    def unique(pairs):
        data = dict(pairs)
        if len(data) != len(pairs):
            raise ValueError("Duplicate planner metadata")
        return data
    data = json.loads(metadata[1], object_pairs_hook=unique)
    run = data.get("run_id")
    if not isinstance(run, str) or not re.fullmatch(r"[1-9][0-9]*", run):
        return False
    url = f"https://github.com/{repo}/actions/runs/{run}"
    if data != dict(version=1, repo_id=data.get("repo_id"), repository=repo, aw_workflow_id="factory-planner",
                    run_id=run, run_attempt="1", run_url=url, publishing_job=data.get("publishing_job")):
        return False
    job = data["publishing_job"]
    if not (re.fullmatch(r"[1-9][0-9]*", data["repo_id"]) and job == {
            "key": "safe_outputs", "check_run_id": job["check_run_id"]}
            and re.fullmatch(r"[1-9][0-9]*", job["check_run_id"])):
        return False
    model = r"[a-z0-9.-]{1,64}"
    slug = quote(repo, safe="")
    history = f"https://github.com/search?q=repo%3A{slug}+%22gh-aw-workflow-call-id%3A+{slug}%2Ffactory-planner%22&type=issues"
    prefix = f"> Generated by [Factory Planner]({url}) for #{number} · copilot · "
    metric = r"(?: · [⌖⊞\\~ 0-9.,KMB]+(?: AIC)?)*"
    link = f" · [history]({history})"
    generated = re.fullmatch(re.escape(prefix) + f"({model})" + metric + re.escape(link), lines[0])
    return bool(generated and lines[2] == f"<!-- gh-aw-agentic-workflow: Factory Planner, engine: copilot, "
                f"model: {generated[1]}, id: {run}, workflow_id: factory-planner, run: {url} -->")


def exact_change(day, changes):
    if len(changes) != 1:
        return False
    c = changes[0]
    if not (c["path"] == FILE and c["status"] == "M" and c["old_mode"] == c["new_mode"] == "100644"
            and c["new"] == content(day) and re.fullmatch(r"Synthetic factory canary: \d{4}-\d\d-\d\d\n", c["old"])):
        return False
    return date.fromisoformat(c["old"].split()[-1]) < day


def verified_inputs(repo, issue, comments):
    plans = [c for c in comments if c["user"]["id"] == 41898282 and "Factory plan (v1)" in c["body"]]
    inputs = [c for c in comments if c["user"]["id"] == 41898282 and "<!-- factory-input:v" in c["body"]]
    return (len(plans) == len(inputs) == 1 and exact_plan(repo, issue, plans[0])
            and inputs[0]["body"] == "<!-- factory-input:v2:%s:%s -->" % revision(issue)
            and inputs[0]["issue_url"] == issue["url"] and inputs[0]["created_at"] == inputs[0]["updated_at"]
            and inputs[0]["id"] > plans[0]["id"] and inputs[0]["created_at"] >= plans[0]["created_at"])
