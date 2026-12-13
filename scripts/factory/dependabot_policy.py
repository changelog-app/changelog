"""Confirm the CI metadata hint against signed Dependabot commits before writes."""

import json
import os
import re
import subprocess
from pathlib import Path

from .owner_identity import owner_id, owner_login


BOT, COPILOT = 41898282, 198982749
READY, MAJOR, DECIDE = "factory:dependabot-ready", "factory:major-pending", "needs:decision"
HOLDS = {"factory:halt", "factory:parked", "factory:rejected", "blocked", "factory:blocked"}


def classify(commit, sha):
    verification = commit["commit"]["verification"]
    if (commit["sha"] != sha or (commit["author"] or {}).get("id") != 49699333
            or (commit["committer"] or {}).get("id") not in {49699333, 19864447}
            or verification["verified"] is not True or verification["reason"] != "valid"):
        raise ValueError("Unverified Dependabot commit")
    message = commit["commit"]["message"]
    blocks = re.findall(r"^---\n(.+?)^\.\.\.$", message, re.M | re.S)
    if len(blocks) != 1:
        raise ValueError("Missing or ambiguous signed metadata")
    updates = json.loads(subprocess.check_output(
        ["ruby", "-ryaml", "-rjson", "-e", 'puts JSON.generate(YAML.safe_load(STDIN.read).fetch("updated-dependencies"))'],
        input=blocks[0], text=True, stderr=subprocess.DEVNULL))
    if not isinstance(updates, list) or not updates:
        raise ValueError("Missing dependency metadata")
    tier = "routine"
    for update in updates:
        name, kind = update["dependency-name"], update.get("update-type")
        if not kind:
            versions = re.findall(rf"^(?:Updates|Bumps) `{re.escape(name)}` from v?(\d+(?:\.\d+)*) to v?(\d+(?:\.\d+)*)\.?$",
                                  message, re.M)
            if len(versions) == 1 and versions[0][0] != versions[0][1]:
                old, new = versions[0]
                kind = "version-update:semver-" + ("major" if old.split(".")[0] != new.split(".")[0] else "minor")
        if not name or kind not in {f"version-update:semver-{s}" for s in ("major", "minor", "patch")}:
            raise ValueError("Unknown version transition")
        if kind.endswith("-major"):
            tier = "firebase" if "firebase" in name.lower() or tier == "firebase" else "major"
    return tier


def eligible(p, repo, n):
    return (p["state"] == "open" and not p["draft"] and p["number"] == n and p["commits"] == 1
            and p["user"]["id"] == 49699333 and p["user"]["login"] == "dependabot[bot]"
            and p["base"]["ref"] == "main" and p["base"]["repo"]["full_name"] == repo
            and (p["head"]["repo"] or {}).get("full_name") == repo and p["head"]["ref"].startswith("dependabot/")
            and re.fullmatch("[a-f0-9]{40}", p["head"]["sha"]) and not HOLDS & {l["name"] for l in p["labels"]})


def plan(tier, sha, labels, comments, events, owner):
    """Return idempotent label/comment edits; never clear another actor's hold."""
    clean = [c for c in comments if c["created_at"] == c["updated_at"]]
    ready = f"<!-- factory-dependabot-ready:v2:{sha} -->"
    major = f"<!-- factory-dependabot-major:v1:{sha} -->"
    decision = f"<!-- factory-dependabot-decision:v1:{sha} -->"
    launch = f"<!-- factory-dependabot-launch:v1:{sha}:1 -->"

    def receipt(marker):
        hits = [c for c in clean if c["user"]["id"] == BOT and c["body"].splitlines()[-1:] == [marker]]
        if len(hits) > 1:
            raise ValueError("Ambiguous dependency receipt")
        return hits[0]["created_at"] if hits else None

    def own_hold(label, before):
        changes = [r for r in events if r["event"] in {"labeled", "unlabeled"} and r["label"]["name"] == label]
        last = max(changes, key=lambda e: e["id"], default={})
        return last.get("event") == "labeled" and last["actor"]["id"] == BOT and last["created_at"] < before

    edits = []
    when = receipt(major) if tier != "routine" else None
    if tier == "firebase":
        brief = receipt(decision)
        votes = [c for c in clean if brief and c["user"]["id"] == owner and c["created_at"] > brief
                 and (not when or c["created_at"] < when)
                 and c["body"] in {"/approve", "/decide A", "/decide B"}]
        vote = max(votes, key=lambda c: c["id"], default=None)
        if not vote or vote["body"] == "/decide B":
            if READY in labels:
                edits.append(("remove", READY))
            if DECIDE not in labels:
                edits.append(("add", DECIDE))
            if not brief:
                edits.append(("comment", f"@{owner_login()}, should we review this Firebase major upgrade? "
                              f"Reply `/decide A` to review or `/decide B` to defer.\n\n{decision}"))
            return edits
        if DECIDE in labels and not when:
            if not own_hold(DECIDE, vote["created_at"]):
                return []
            edits.append(("remove", DECIDE))
    elif DECIDE in labels:
        return []

    if tier != "routine":
        starts = [c["created_at"] for c in clean if when and c["created_at"] > when and c["user"]["id"] == owner
                  and c["body"].splitlines()[-1:] == [launch]]
        reviews = [c for c in clean if starts and c["created_at"] > max(starts)
                   and c["user"]["id"] == COPILOT and [line for line in c["body"].splitlines()
                   if not re.match(r"^\s*(>|$)", line)][-1:] == ["Factory major review complete."]]
        if not reviews:
            if READY in labels:
                edits.append(("remove", READY))
            if MAJOR not in labels:
                edits.append(("add", MAJOR))
            if not when:
                edits.append(("comment", major))
            return edits
        review = max(reviews, key=lambda c: c["id"])
        if tier == "firebase":
            marker = f"<!-- factory-dependabot-accept:v1:{sha}:{review['id']} -->"
            prompt = receipt(marker)
            choices = [c for c in clean if prompt and prompt > review["created_at"] and c["created_at"] > prompt
                       and c["user"]["id"] == owner and c["body"] in {f"/accept {sha}", f"/defer {sha}"}]
            choice = max(choices, key=lambda c: c["id"], default=None)
            if not choice or choice["body"] != f"/accept {sha}":
                if READY in labels:
                    edits.append(("remove", READY))
                if DECIDE not in labels:
                    edits.append(("add", DECIDE))
                if not prompt:
                    edits.append(("comment", f"@{owner_login()}, Copilot finished its review. Should we accept this "
                                  f"Firebase upgrade? Reply `/accept {sha}` or `/defer {sha}`.\n\n{marker}"))
                return edits
            if DECIDE in labels:
                if not own_hold(DECIDE, choice["created_at"]):
                    return []
                edits.append(("remove", DECIDE))
        if MAJOR in labels:
            if not own_hold(MAJOR, review["created_at"]):
                return edits
            edits.append(("remove", MAJOR))
    elif MAJOR in labels:
        return []
    if not receipt(ready):
        edits.append(("comment", ready))
    if READY not in labels:
        edits.append(("add", READY))
    return edits


def reconcile(api, repo, n, expected, write=subprocess.run):
    prefix = f"repos/{repo}/"
    def pull():
        return api(prefix + f"pulls/{n}")

    p = pull()
    if not eligible(p, repo, n):
        return
    sha = p["head"]["sha"]
    if expected and sha != expected:
        return
    runs = api(prefix + f"actions/workflows/ci.yml/runs?event=pull_request&head_sha={sha}&per_page=100")
    matching = [r for r in runs["workflow_runs"] if r["head_sha"] == sha and r["head_branch"] == p["head"]["ref"]
                and (r["head_repository"] or {}).get("full_name") == repo and r["path"] == ".github/workflows/ci.yml"]
    if not matching:
        return
    latest = max(matching, key=lambda r: r["id"])
    jobs = api(prefix + f"actions/runs/{int(latest['id'])}/attempts/{int(latest['run_attempt'])}/jobs?per_page=100")
    if [j["conclusion"] for j in jobs["jobs"] if j["name"] == "dependabot-metadata"] != ["success"]:
        return
    tier = classify(api(prefix + "commits/" + sha), sha)
    issue = prefix + f"issues/{n}"
    labels = {l["name"] for l in p["labels"]}
    edits = plan(tier, sha, labels,
                 api(issue + "/comments?per_page=100", True), api(issue + "/events?per_page=100", True),
                 owner_id(lambda login: api("users/" + login)))
    for action, value in edits:
        live = pull()
        if not eligible(live, repo, n) or live["head"]["sha"] != sha or {l["name"] for l in live["labels"]} != labels:
            return
        if action == "comment":
            args = ["comment", str(n), "--body", value]
        else:
            args = ["edit", str(n), "--" + action + "-label", value]
            (labels.add if action == "add" else labels.discard)(value)
        write(["gh", "issue", *args, "--repo", repo], check=True)


def main():
    repo = os.environ["GITHUB_REPOSITORY"]
    event = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())
    head = (event.get("workflow_run") or {}).get("head_sha")
    number = (event.get("issue") or {}).get("number")

    def api(route, pages=False):
        args = ["--paginate", "--slurp"] if pages else []
        data = json.loads(subprocess.check_output(["gh", "api", *args, route], text=True))
        return [r for page in data for r in page] if pages else data

    errors = []
    for row in api(f"repos/{repo}/pulls?state=open&base=main&per_page=100", True):
        n = row["number"]
        if row["user"]["id"] == 49699333 and (not head or row["head"]["sha"] == head) and (not number or n == number):
            try:
                reconcile(api, repo, n, head)
            except (RuntimeError, ValueError, TypeError, KeyError, subprocess.CalledProcessError):
                errors.append(str(n))
    if errors:
        raise SystemExit("Unverified dependency PRs: " + ", ".join(errors))


if __name__ == "__main__":
    main()
