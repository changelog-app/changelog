"""Shows what COPILOT_GITHUB_TOKEN can do besides Copilot requests (Mac builder pilot, ADR 0026). Fails unless that is nothing.

Only GitHub's explicit "this token may not" counts as no. Throttling, a disabled feature, a missing page, a failed list: all
count as YES. Every write below is invalid on purpose, so nothing is created. Prints permission names and statuses, never the
key, a name or a response.

One probe per permission GitHub documents for keys of a personal account, the only owner a Copilot key can have; such a key
can't hold organization permissions. Read is part of write, so a read probe covers both; what anyone may read gets a write
probe. Not tested, because GitHub answers "not found" with or without the permission: environments, starting or stopping an
existing codespace, discussions, merge queues. Nor the other Copilot and model permissions, which spend the same credits.

A key can be limited to chosen repositories, so every public one its owner has is probed. The list is the public one: it
doesn't depend on what the key may see.
"""

import json
import os
import sys
import urllib.error
import urllib.request

API = "https://api.github.com"
ZERO = "0" * 40
REFUSAL = "Resource not accessible by personal access token"


def call(key, method, path, body=None):
    request = urllib.request.Request(API + path, method=method, data=None if body is None else json.dumps(body).encode(), headers={
        "Authorization": "Bearer " + key, "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"})
    try:
        with urllib.request.urlopen(request, timeout=30) as answer:
            return answer.status, dict(answer.headers), json.loads(answer.read() or "null")
    except urllib.error.HTTPError as error:
        try:
            return error.code, dict(error.headers), json.loads(error.read())
        except ValueError:
            return error.code, dict(error.headers), None


def refused(status, answer):
    return status == 403 and isinstance(answer, dict) and answer.get("message") == REFUSAL


def repository(name):
    root = f"/repos/{name}"
    return {
        "write actions": ("POST", f"{root}/actions/workflows/key-check-none.yml/dispatches", {}),
        "write attestations": ("POST", f"{root}/attestations", {}),
        "write code": ("POST", f"{root}/git/refs", {"ref": "refs/heads/key-check", "sha": ZERO}),
        "write commit statuses": ("POST", f"{root}/statuses/{ZERO}", {}),
        "write deployments": ("POST", f"{root}/deployments", {}),
        "write issues": ("POST", f"{root}/issues", {}),
        "write pages": ("POST", f"{root}/pages/deployments", {}),
        "write pull requests": ("POST", f"{root}/pulls", {}),
        "write security advisories": ("POST", f"{root}/security-advisories", {}),
        "administration": ("GET", f"{root}/actions/permissions", None),
        "agent secrets": ("GET", f"{root}/agents/secrets", None),
        "agent variables": ("GET", f"{root}/agents/variables", None),
        "code quality": ("GET", f"{root}/code-quality/findings", None),
        "code scanning": ("GET", f"{root}/code-scanning/alerts", None),
        "codespaces": ("GET", f"{root}/codespaces", None),
        "codespaces machines": ("GET", f"{root}/codespaces/machines", None),
        "codespaces secrets": ("GET", f"{root}/codespaces/secrets", None),
        "Copilot agent settings": ("GET", f"{root}/copilot/cloud-agent/configuration", None),
        "Dependabot alerts": ("GET", f"{root}/dependabot/alerts", None),
        "Dependabot secrets": ("GET", f"{root}/dependabot/secrets", None),
        "repository invitations": ("GET", f"{root}/invitations", None),
        "secret scanning": ("GET", f"{root}/secret-scanning/alerts", None),
        "secrets": ("GET", f"{root}/actions/secrets", None),
        "variables": ("GET", f"{root}/actions/variables", None),
        "webhooks": ("GET", f"{root}/hooks", None),
    }


def account(login):
    return {
        "create repositories": ("POST", "/user/repos", {}),
        "write gists": ("POST", "/gists", {}),
        "write profile": ("POST", "/user/social_accounts", {}),
        "blocked users": ("GET", "/user/blocks", None),
        "codespaces user secrets": ("GET", "/user/codespaces/secrets", None),
        "email addresses": ("GET", "/user/emails", None),
        "followers": ("GET", "/user/followers", None),
        "GPG keys": ("GET", "/user/gpg_keys", None),
        "interaction limits": ("GET", "/user/interaction-limits", None),
        "issue fields": ("GET", "/user/issue-fields", None),
        "issue types": ("GET", "/user/issue-types", None),
        "plan": ("GET", f"/users/{login}/settings/billing/usage", None),
        "SSH keys": ("GET", "/user/keys", None),
        "SSH signing keys": ("GET", "/user/ssh_signing_keys", None),
        "starring": ("GET", "/user/starred", None),
        "watching": ("GET", "/user/subscriptions", None),
    }


def public_repositories(key, login):
    """(status, names) from every page. One failed page fails the list."""
    names, page = [], 1
    while True:
        status, _, found = call(key, "GET", f"/users/{login}/repos?type=owner&per_page=100&page={page}")
        if status != 200 or not isinstance(found, list):
            return status, None
        names += [repo["full_name"] for repo in found]
        if len(found) < 100:
            return status, names
        page += 1


def main():
    key, bad = os.environ["COPILOT_GITHUB_TOKEN"], []

    def say(what, granted):
        print(f"{what}: {'YES' if granted else 'no'}")
        if granted:
            bad.append(what)

    status, headers, user = call(key, "GET", "/user")
    say("not a fine-grained key", not key.startswith("github_pat_"))
    say(f"not a working key ({status})", status != 200)
    say("classic scopes", "x-oauth-scopes" in {k.lower() for k, v in headers.items() if v})
    status, _, private = call(key, "GET", "/user/repos?visibility=private&per_page=1")
    say(f"see private repositories ({status})", status != 200 or private != [])
    login = (user or {}).get("login")
    status, own = public_repositories(key, login)
    say(f"no list of the owner's public repositories ({status})", not own)
    probes = list(account(login).items())
    for label, name in [("this repository", os.environ["GH_REPO"])] + [
            (f"the owner's public repository {n} of {len(own)}", name) for n, name in enumerate(own or [], 1)]:
        probes += [(f"{what} in {label}", probe) for what, probe in repository(name).items()]
    for what, probe in probes:
        status, _, answer = call(key, *probe)
        say(f"{what} ({status})", not refused(status, answer))
    if bad:
        sys.exit(f"::error::The Copilot key can do more than Copilot requests, or an answer was unclear: {len(bad)}. No Mac starts.")
    print("The key has none of the permissions above. Not tested: environments, starting or stopping an existing codespace, "
          "discussions, merge queues.")


if __name__ == "__main__":
    main()
