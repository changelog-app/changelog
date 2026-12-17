"""Owner 2026-12-17: always latest. Each model family moves to its newest GA model the factory token can call.

Reads the Copilot models list with the factory's Copilot token, probes candidates with one tiny request, and prints
the family pins to change. A pin whose model stops answering falls back to the newest one that still answers.
"""
import hashlib
import json
import os
import re
import subprocess
import sys
import urllib.error
import urllib.request

API = "https://api.githubcopilot.com"
STATUS = 147
WORKFLOWS = ("planner", "review", "diagnose", "qa-judge")
# The only files a model bump PR may touch (admission checks the same set).
FILES = {".github/factory/models.yml", *(f".github/workflows/factory-{w}.{ext}" for w in WORKFLOWS for ext in ("md", "lock.yml"))}
# Same families as scripts/factory/models.rb; versions compare numerically (6.3 > 6.2 > 6).
FAMILIES = {
    "opus": re.compile(r"claude-opus-(\d+(?:\.\d+)*)"),
    "sonnet": re.compile(r"claude-sonnet-(\d+(?:\.\d+)*)"),
    "astra": re.compile(r"gpt-(\d+(?:\.\d+)*)-astra"),
    "sol": re.compile(r"gpt-(\d+(?:\.\d+)*)-sol"),
}


ENDPOINT = {"opus": "/chat/completions", "sonnet": "/chat/completions", "astra": "/responses", "sol": "/responses"}


class Transient(RuntimeError):
    """Rate limit, server error or network failure: decide nothing this run."""


def request(path, token, payload=None):
    data = None if payload is None else json.dumps(payload).encode()
    req = urllib.request.Request(f"{API}{path}", data=data, method="GET" if data is None else "POST", headers={
        "Authorization": f"Bearer {token}", "Copilot-Integration-Id": "copilot-developer-cli",
        "Content-Type": "application/json", "Accept": "application/json", "User-Agent": "changelog-factory-models"})
    try:
        with urllib.request.urlopen(req, timeout=60) as response:
            return response.status, response.read()
    except urllib.error.HTTPError as error:
        if error.code == 429 or error.code >= 500:
            raise Transient(f"HTTP {error.code}") from None
        return error.code, b""
    except (urllib.error.URLError, TimeoutError) as error:
        raise Transient(type(error).__name__) from None


def version(family, model_id):
    match = FAMILIES[family].fullmatch(model_id)
    return tuple(int(part) for part in match.group(1).split(".")) if match else None


def candidates(models, family):
    """GA, picker-listed models of one family, newest first. Preview, internal, experimental and fast variants
    are out: `fullmatch` drops suffixes such as -fast."""
    found = [m for m in models if not m.get("preview") and m.get("model_picker_enabled")
             and m.get("vendor") != "Experimental" and version(family, m.get("id", ""))]
    return sorted(found, key=lambda m: version(family, m["id"]), reverse=True)


def answers(model, token):
    """One tiny request on an endpoint the model lists. False only on a definite refusal (4xx)."""
    endpoints = model.get("supported_endpoints") or []
    if "/chat/completions" in endpoints:
        status, _ = request("/chat/completions", token, {
            "model": model["id"], "messages": [{"role": "user", "content": "Reply OK."}], "max_tokens": 5})
    elif "/responses" in endpoints:
        status, _ = request("/responses", token, {"model": model["id"], "input": "Reply OK.", "max_output_tokens": 16})
    else:
        return False
    return status == 200


def resolve(models, current, probe):
    """Family -> new pin. Upgrade to the newest newer model that answers. Otherwise keep the pin while it answers;
    when it definitely refuses, fall back to the newest older model that answers (the guard)."""
    changes = {}
    for family, pin in current.items():
        listed = candidates(models, family)
        newer = (m["id"] for m in listed if version(family, m["id"]) > version(family, pin) and probe(m))
        older = (m["id"] for m in listed if version(family, m["id"]) < version(family, pin) and probe(m))
        pinned = next((m for m in models if m.get("id") == pin), {"id": pin, "supported_endpoints": [ENDPOINT[family]]})
        choice = next(newer, None) or (None if probe(pinned) else next(older, None))
        if choice:
            changes[family] = choice
    return changes


def gh(method, path, token, payload=None):
    result = subprocess.run(["gh", "api", "--method", method, path] + (["--input", "-"] if payload is not None else []),
                            env=os.environ | {"GH_TOKEN": token}, timeout=60, capture_output=True, text=True,
                            input=json.dumps(payload) if payload is not None else None)
    if result.returncode:
        raise RuntimeError(f"Model bump write failed: {method} {path.split('?')[0]}")
    return json.loads(result.stdout or "null")


def propose(repo, base, current, changes, reverted, app_token, actions_token, run_url):
    """One App PR per change set, from the patched work tree. A closed PR for the same set is the owner's no."""
    root = f"repos/{repo}"
    names = subprocess.check_output(["git", "diff", "--name-only"], text=True).split()
    if not names or set(names) - FILES:
        raise SystemExit("Model bump touches files outside the model pins")
    branch = "factory/models-" + hashlib.sha256(json.dumps(changes, sort_keys=True).encode()).hexdigest()[:12]
    if gh("GET", f"{root}/pulls?state=all&head={repo.split('/')[0]}:{branch}&per_page=1", app_token):
        print(f"Already proposed: {branch}")
        return None
    tree = gh("POST", f"{root}/git/trees", app_token, {
        "base_tree": gh("GET", f"{root}/git/commits/{base}", app_token)["tree"]["sha"],
        "tree": [{"path": n, "mode": "100644", "type": "blob", "content": open(n, encoding="utf-8").read()} for n in names]})
    title = "chore(models): " + ", ".join(f"{f} {m}" for f, m in sorted(changes.items()))
    commit = gh("POST", f"{root}/git/commits", app_token, {"message": title, "tree": tree["sha"], "parents": [base]})
    gh("POST", f"{root}/git/refs", app_token, {"ref": f"refs/heads/{branch}", "sha": commit["sha"]})
    rows = "\n".join(f"| {f} | {current[f]} | {m} |" for f, m in sorted(changes.items()))
    why = ("Pin stopped answering the factory token; fell back to the newest model that answers."
           if reverted else "Newest GA model per family that answers the factory token.")
    number = gh("POST", f"{root}/pulls", app_token, {"title": title, "head": branch, "base": "main", "body": (
        f"Owner 2026-12-17: always latest. {why}\n\n| Family | Was | Now |\n|---|---|---|\n{rows}\n\n"
        f"`models.yml` + regenerated `.md` pins + `gh-aw compile` locks. Resolver run: {run_url}")})["number"]
    gh("POST", f"{root}/issues/{number}/comments", actions_token, {"body": f"<!-- factory-models-ready:v1:{commit['sha']} -->"})
    for family, (old, new) in sorted(reverted.items()):
        gh("POST", f"{root}/issues/{STATUS}/comments", actions_token, {
            "body": f"Model pin reverted: {family} {old} → {new} (stopped answering the factory token), PR #{number}."})
    return number


def main(argv):
    if argv == ["propose"]:
        current, changes = json.loads(os.environ["CURRENT"]), json.loads(os.environ["CHANGES"])
        reverted = {f: [current[f], m] for f, m in changes.items() if version(f, m) < version(f, current[f])}
        if not changes:
            return
        for family, model in changes.items():
            if family not in FAMILIES or not version(family, model):
                raise SystemExit("Invalid model change")
        number = propose(os.environ["GH_REPO"], os.environ["BASE"], current, changes, reverted, os.environ["APP_TOKEN"],
                         os.environ["GH_TOKEN"], os.environ["RUN_URL"])
        print(f"Model bump PR: {number}")
        return
    if argv != ["resolve"]:
        raise SystemExit("usage: model_resolver resolve|propose")
    token = os.environ["COPILOT_GITHUB_TOKEN"]
    current = json.loads(subprocess.check_output(
        ["ruby", "scripts/factory/models.rb", ".github/factory/models.yml", "--families"], text=True))
    status, body = request("/models", token)
    if status != 200:
        raise SystemExit(f"Copilot models list refused: HTTP {status}")
    models = json.loads(body)["data"]
    seen = {}

    def probe(model):
        if model["id"] not in seen:
            seen[model["id"]] = answers(model, token)
        return seen[model["id"]]

    try:
        changes = resolve(models, current, probe)
    except Transient as error:
        print(f"::warning::Model check skipped: {error}")
        changes = {}
    for family, pin in current.items():
        print(f"{family}: pinned {pin}, newest GA {next((m['id'] for m in candidates(models, family)), 'none')}"
              f"{f', change to {changes[family]}' if family in changes else ''}")
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"current={json.dumps(current, sort_keys=True)}", file=output)
        print(f"changes={json.dumps(changes, sort_keys=True)}", file=output)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
