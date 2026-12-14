"""Issue head-bound checks from main. PR trees and blobs are data, never a checkout."""

import base64
from datetime import datetime, timedelta, timezone
import hashlib
import json
import os
import re
import subprocess
import sys
from urllib.error import HTTPError
from urllib.request import HTTPRedirectHandler, Request, build_opener
from .owner_identity import is_owner, owner_id
from .trusted_reasons import CHECK_REASONS, INVARIANTS, PASS, PRIVACY, REASON_CODES, REVIEW, SCOPE


CHECKS = (INVARIANTS, SCOPE, PRIVACY, REVIEW)
LIMIT = 2 * 1024 * 1024
ENVIRONMENTS = frozenset(("factory", "factory-assign", "factory-write", "factory-checks"))


class EvaluationError(ValueError):
    def __init__(self, code):
        self.code = code if code in REASON_CODES else "evaluation_incomplete"
        super().__init__(self.code)


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def api(method, path, body=None, *, credential="GH_TOKEN", repository=True):
    headers = {"Accept": "application/vnd.github+json", "Content-Type": "application/json",
               "User-Agent": "changelog-trusted-checks", "Authorization": "Bearer " + os.environ[credential]}
    if repository:
        path = f"repos/{os.environ['GITHUB_REPOSITORY']}/{path}"
    request = Request(
        f"https://api.github.com/{path}", method=method,
        data=json.dumps(body).encode() if body is not None else None,
        headers=headers,
    )
    try:
        with build_opener(NoRedirect()).open(request, timeout=30) as response:
            raw = response.read(4 * LIMIT + 1)
            if len(raw) > 4 * LIMIT:
                raise ValueError("Oversized API response")
            return json.loads(raw) if raw else None
    except HTTPError as error:
        with error:
            if error.code == 429 or (error.code == 403 and (
                error.headers.get("X-RateLimit-Remaining") == "0" or "Retry-After" in error.headers
                or b"secondary rate limit" in error.read(8192).lower()
            )):
                raise EvaluationError("rate_limited") from None
        raise


def sha(value):
    if not isinstance(value, str) or not re.fullmatch("[0-9a-f]{40}", value):
        raise ValueError("Invalid object ID")
    return value


def tree(commit):
    obj = api("GET", f"git/commits/{sha(commit)}")
    tree_id = sha(obj["tree"]["sha"])
    result = api("GET", f"git/trees/{tree_id}?recursive=1")
    if obj["sha"] != commit or result["sha"] != tree_id or result["truncated"] is not False:
        raise ValueError("Incomplete tree")
    files = {}
    for entry in result["tree"]:
        if entry["type"] == "tree":
            continue
        path = entry["path"]
        if path in files:
            raise ValueError("Ambiguous tree")
        files[path] = (entry["type"], entry["mode"], sha(entry["sha"]), entry.get("size"))
    return files


def changes_between(base, head):
    try:
        before, after = tree(base), tree(head)
    except EvaluationError:
        raise
    except Exception:
        raise EvaluationError("tree_incomplete") from None
    paths = sorted(p for p in before.keys() | after.keys() if before.get(p) != after.get(p))
    if not 0 < len(paths) <= 200:
        raise EvaluationError("change_count")
    budget = LIMIT

    def text(entry):
        nonlocal budget
        if entry is None:
            return None
        kind, mode, oid, size = entry
        if kind != "blob" or mode not in {"100644", "100755"} or type(size) is not int or not 0 <= size <= budget:
            raise EvaluationError("change_unsupported")
        budget -= size
        try:
            blob = api("GET", f"git/blobs/{oid}")
            if blob["encoding"] != "base64" or blob["size"] != size or blob["sha"] != oid:
                raise ValueError
            data = base64.b64decode(blob["content"].replace("\n", ""), validate=True)
            digest = hashlib.sha1(f"blob {size}\0".encode() + data, usedforsecurity=False).hexdigest()
            if len(data) != size or b"\0" in data or digest != oid:
                raise ValueError
            return data.decode("utf-8")
        except EvaluationError:
            raise
        except Exception:
            raise EvaluationError("blob_invalid") from None

    return [{"path": p, "status": "D" if p not in after else "A" if p not in before else "M",
             "old_mode": before[p][1] if p in before else None, "new_mode": after[p][1] if p in after else None,
             "old": text(before.get(p)), "new": text(after.get(p))} for p in paths]


def verified_environments():
    names = set()
    for name in sorted(ENVIRONMENTS):
        path = f"environments/{name}"
        policy = api("GET", path)["deployment_branch_policy"]
        rules = api("GET", path + "/deployment-branch-policies")
        if (policy and policy["protected_branches"] is False and policy["custom_branch_policies"] is True
                and rules["total_count"] == 1
                and [(p["name"], p["type"]) for p in rules["branch_policies"]] == [("main", "branch")]):
            names.add(name)
    return names


def candidate(run):
    from .smoke_identity import recovery_pull

    head = sha(run["head_sha"])
    repo = os.environ["GITHUB_REPOSITORY"]
    if (run["event"] != "pull_request" or run["path"] != ".github/workflows/ci.yml"
            or run["head_repository"]["full_name"] != repo):
        return None
    # Check runs belong to a commit, not a PR. Never issue one for an ambiguous head.
    pulls = api("GET", f"commits/{head}/pulls?per_page=100")
    if len(pulls) >= 100:
        raise ValueError("Ambiguous head")
    current = [p for p in pulls if p["state"] == "open" and p["head"]["sha"] == head
               and p["base"]["ref"] == "main"]
    if len(current) != 1:
        return None
    number = current[0]["number"]
    if type(number) is not int or number < 1:
        raise ValueError("Invalid PR")
    pr = api("GET", f"pulls/{number}")
    if (pr["number"] != number or pr["state"] != "open" or pr["base"]["ref"] != "main"
            or pr["head"]["sha"] != head or pr["head"]["repo"]["full_name"] != repo
            or pr["base"]["repo"]["full_name"] != repo):
        return None
    allowed = json.loads(os.environ["FACTORY_ALLOWED_AUTHORS"])
    if not isinstance(allowed, list) or not all(isinstance(s, str) and s for s in allowed):
        raise ValueError("Invalid author configuration")
    author = pr["user"]
    if author["login"] not in allowed and not recovery_pull(pr) and not (
        author["type"] == "Bot" and author["id"] in (198982749, 49699333)
    ):
        return None
    return pr


def identity(pr):
    return (pr["number"], sha(pr["base"]["sha"]), sha(pr["head"]["sha"]))


def metadata(pr):
    fields = [pr["title"], pr["body"], pr["user"]["id"], pr["head"]["ref"]]
    return hashlib.sha256(json.dumps(fields).encode()).hexdigest()


def approved_paths(issue, comments, number, now):
    from .planner import parse_comment

    labels = {label["name"] for label in issue["labels"]}
    if (issue["state"] != "open" or "pull_request" in issue or "plan:posted" not in labels
            or labels & {"factory:halt", "factory:rejected", "factory:parked", "needs:decision"}):
        return None
    plans = [c for c in comments if c["user"]["id"] == 41898282 and c["body"].startswith("Factory plan (v1)")]
    matching = [c for c in comments if is_owner(c["user"])]
    if not matching:
        return None
    expected_id = owner_id(lambda login: api("GET", f"users/{login}", repository=False))
    owner = [c for c in matching if c["user"]["id"] == expected_id]
    approvals = [c for c in owner if c["body"].startswith(f"/approve-scope #{number} ")]
    if len(plans) != 1 or len(approvals) != 1 or any(c["body"].strip() == "/reject" for c in owner):
        return None
    plan, approval = plans[0], approvals[0]
    if any(c["created_at"] != c["updated_at"] or c["issue_url"] != issue["url"] for c in (plan, approval)):
        return None
    parse_comment(plan["body"])
    hashes = [hashlib.sha256(issue[k].encode()).hexdigest() for k in ("title", "body")]
    marker = "<!-- factory-input:v2:" + ":".join(hashes) + " -->"
    if sum(c["user"]["id"] == 41898282 and c["issue_url"] == issue["url"] and c["body"] == marker
           and c["created_at"] == c["updated_at"] for c in comments) != 1:
        return None
    line, _, paths = approval["body"].partition("\n")
    if line != f"/approve-scope #{number} {plan['id']}":
        return None
    date = datetime.fromisoformat(approval["created_at"].replace("Z", "+00:00"))
    if plan["created_at"] > approval["created_at"] or not date <= now < date + timedelta(days=7):
        return None
    return {"paths": json.loads(paths)}


def copilot_canary(pr, source):
    copilot = 198982749
    expected_owner = owner_id(lambda login: api("GET", f"users/{login}", repository=False))

    def owner(user):
        return is_owner(user) and user["type"] == "User" and user["id"] == expected_owner

    def assignees(users):
        return (any(u["id"] == copilot for u in users) and
                all(u["id"] == copilot or owner(u) for u in users))

    author = pr["user"]
    if not (assignees(source["assignees"]) and (author["type"] == "Bot" and author["id"] == copilot
            or owner(author) and assignees(pr["assignees"]))):
        return False
    # CI can finish before Copilot; queue admission independently requires a completed session.
    events = api("GET", f"issues/{pr['number']}/timeline?per_page=100")
    work = [e for e in events if e["event"].startswith("copilot_work_")]
    return (len(events) < 100 and bool(work) and all(e["performed_via_github_app"]["id"] == 1143301 and
            e["event"] == ("copilot_work_started" if i % 2 == 0 else "copilot_work_finished")
            for i, e in enumerate(work)))


def approved_plan(pr, changes=None):
    from . import canary
    # Use GitHub's linkage, never a partial match in PR prose or a head file.
    repo = os.environ["GITHUB_REPOSITORY"]
    owner, name = repo.split("/")
    query = """query($owner:String!,$name:String!,$number:Int!) {
      repository(owner:$owner,name:$name) {
        pullRequest(number:$number) {
          closingIssuesReferences(first:2) {totalCount nodes {number lastEditedAt repository {nameWithOwner}}}
        }
      }
    }"""
    data = api("POST", "graphql", {"query": query, "variables": {"owner": owner, "name": name, "number": pr["number"]}},
               repository=False)
    if data.get("errors"):
        if any(e.get("type") == "RATE_LIMITED" for e in data["errors"]):
            raise EvaluationError("rate_limited")
        raise EvaluationError("plan_unverified")
    refs = data["data"]["repository"]["pullRequest"]["closingIssuesReferences"]
    if refs["totalCount"] != 1 or len(refs["nodes"]) != 1 or refs["nodes"][0]["repository"]["nameWithOwner"] != repo:
        return None
    issue = refs["nodes"][0]["number"]
    if type(issue) is not int or issue < 1:
        raise ValueError("Invalid issue")
    resource = api("GET", f"issues/{issue}")
    comments = api("GET", f"issues/{issue}/comments?per_page=100")
    if len(comments) >= 100 or resource["comments"] != len(comments):
        raise EvaluationError("plan_unverified")
    if (changes is not None and canary.trusted_issue(repo, resource)
            and resource["number"] == issue and resource["state"] == "open" and refs["nodes"][0]["lastEditedAt"] is None
            and {l["name"] for l in resource["labels"]} == {canary.LABEL, "plan:posted"}
            and canary.verified_inputs(repo, resource, comments)
            and not any(is_owner(c["user"]) and c["body"].strip() == "/reject" for c in comments)
            and canary.exact_change(canary.issue_day(resource), changes)
            and copilot_canary(pr, resource)
            and canary.creation_verified(repo, resource, lambda p: api("GET", p, repository=False), completed=True)):
        return {"paths": [canary.FILE]}
    # Deviations need the same PR-specific owner approval as ordinary work.
    return approved_paths(resource, comments, pr["number"], datetime.now(timezone.utc))


def evaluate_run(run):
    from .trusted_policy import evaluate

    pr = candidate(run)
    if pr is None:
        return None
    number, base, head = identity(pr)
    try:
        if any(label["name"] == "factory:halt" for label in pr["labels"]):
            raise EvaluationError("policy_halted")
        changes = changes_between(base, head)
        env_error = None
        try:
            environments = verified_environments()
            if environments != ENVIRONMENTS:
                env_error = "env_unverified"
        except Exception as error:
            environments = set()
            env_error = error.code if isinstance(error, EvaluationError) else "env_unverified"
        plan_error = None
        try:
            plan = approved_plan(pr, changes)
        except Exception as error:
            plan = None
            plan_error = error.code if isinstance(error, EvaluationError) else "plan_unverified"
        # Overlay the PR diff on protected main; the validator checks workflow preimages.
        trusted_base = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True, stderr=subprocess.DEVNULL).strip()
        policy_pr = pr | {"base": pr["base"] | {"sha": trusted_base}, "trusted_environments": environments}
        reasons = evaluate(policy_pr, changes, plan, os.environ.get("FACTORY_PRIVACY_DENYLIST"))
        if env_error:
            reasons[INVARIANTS] = env_error
        if plan_error:
            reasons[SCOPE] = plan_error
        reasons[REVIEW] = PASS
    except EvaluationError as error:
        reasons = dict.fromkeys(CHECKS, error.code)
    except Exception:
        reasons = dict.fromkeys(CHECKS, "evaluation_incomplete")
    results = {name: code == PASS for name, code in reasons.items()}
    return {"number": number, "base": base, "head": head, "metadata": metadata(pr), "results": results,
            "reasons": reasons}


def publish(run, report):
    if os.environ.get("FACTORY_CHECKS_APP_ID") != "6187041":
        raise ValueError("Unexpected checks issuer")
    pr = candidate(run)
    if (not pr or identity(pr) != (report["number"], report["base"], report["head"])
            or metadata(pr) != report["metadata"]):
        raise ValueError("PR advanced")
    results, reasons = report["results"], report["reasons"]
    if (set(results) != set(CHECKS) or set(reasons) != set(CHECKS)
            or any(type(results[n]) is not bool or not isinstance(reasons[n], str)
                   or (reasons[n] != PASS and reasons[n] not in CHECK_REASONS[n])
                   or results[n] != (reasons[n] == PASS) for n in CHECKS)):
        raise ValueError("Incomplete evaluation")
    halted = any(label["name"] == "factory:halt" for label in pr["labels"])
    # A partial rerun must not replace the previous failure before publishing its new failure.
    for name in sorted(CHECKS, key=results.__getitem__):
        api("POST", "check-runs", {
            "name": name, "head_sha": report["head"], "status": "completed",
            "external_id": f"factory:v1:{pr['number']}:{report['base']}:{report['head']}",
            "conclusion": "success" if results[name] and not halted else "failure",
            "output": {
                "title": ("Factory halt observed" if halted or reasons[name] == "policy_halted" else
                          "Check passed" if results[name] else
                          "Warn during rollout; block after three consecutive passing PRs"),
                "summary": "policy_halted" if halted else reasons[name],
            },
        }, credential="APP_TOKEN")


if __name__ == "__main__":
    try:
        if os.environ["GITHUB_REF"] != "refs/heads/main":
            raise ValueError("Unexpected branch")
        with open(os.environ["GITHUB_EVENT_PATH"]) as event:
            run = json.load(event)["workflow_run"]
        if sys.argv[1:] == ["evaluate"]:
            report = evaluate_run(run)
            if report:
                with open(os.environ["GITHUB_OUTPUT"], "a") as out:
                    print("report=" + json.dumps(report, separators=(",", ":")), file=out)
        elif sys.argv[1:] == ["publish"]:
            publish(run, json.loads(os.environ["REPORT"]))
        else:
            raise ValueError("Unexpected operation")
    except EvaluationError as error:
        sys.exit(error.code)
    except Exception:
        sys.exit("evaluation_incomplete")
