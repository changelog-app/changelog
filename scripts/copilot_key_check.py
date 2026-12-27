"""Shows what COPILOT_GITHUB_TOKEN can do besides Copilot requests (Mac builder pilot, ADR 0026). Fails unless that is nothing.

Every write below is invalid on purpose: 403 means the key may not do it, any other answer that it might, and nothing is
created either way. Prints one yes or no per permission, never the key, a name or a response.
"""

import json
import os
import sys
import urllib.error
import urllib.request

API = "https://api.github.com"
ZERO = "0" * 40


def call(key, method, path, body=None):
    request = urllib.request.Request(API + path, method=method, data=None if body is None else json.dumps(body).encode(), headers={
        "Authorization": "Bearer " + key, "Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"})
    try:
        with urllib.request.urlopen(request, timeout=30) as answer:
            return answer.status, dict(answer.headers), json.loads(answer.read() or "null")
    except urllib.error.HTTPError as error:
        return error.code, dict(error.headers), None


def repository(name):
    root = f"/repos/{name}"
    return {
        "write code": ("POST", f"{root}/git/refs", {"ref": "refs/heads/key-check", "sha": ZERO}),
        "write issues": ("POST", f"{root}/issues", {}),
        "write pull requests": ("POST", f"{root}/pulls", {}),
        "start workflows": ("POST", f"{root}/actions/workflows/key-check-none.yml/dispatches", {}),
        "write deployments": ("POST", f"{root}/deployments", {}),
        "write commit statuses": ("POST", f"{root}/statuses/{ZERO}", {}),
        "read secrets' names": ("GET", f"{root}/actions/secrets", None),
        "read variables": ("GET", f"{root}/actions/variables", None),
        "read webhooks": ("GET", f"{root}/hooks", None),
        "read security alerts": ("GET", f"{root}/dependabot/alerts", None),
    }


ACCOUNT = {
    "write gists": ("POST", "/gists", {}), "read email addresses": ("GET", "/user/emails", None),
    "read SSH keys": ("GET", "/user/keys", None), "read GPG keys": ("GET", "/user/gpg_keys", None),
    "read blocked users": ("GET", "/user/blocks", None), "write SSH keys": ("POST", "/user/keys", {}),
}


def main():
    key, bad = os.environ["COPILOT_GITHUB_TOKEN"], []

    def say(what, granted):
        print(f"{what}: {'YES' if granted else 'no'}")
        if granted:
            bad.append(what)

    status, headers, _ = call(key, "GET", "/user")
    say("not a fine-grained key", not key.startswith("github_pat_"))
    say("not a working key", status != 200)
    say("classic scopes", bool({k.lower(): v for k, v in headers.items()}.get("x-oauth-scopes")))
    status, _, private = call(key, "GET", "/user/repos?visibility=private&per_page=1")
    say("see private repositories", status == 200 and private != [])
    status, _, own = call(key, "GET", "/user/repos?affiliation=owner&visibility=public&per_page=1")
    targets = [("this repository", os.environ["GH_REPO"])]
    if status == 200 and own:
        targets.append(("the owner's own repository", own[0]["full_name"]))
    probes = [(what, probe) for what, probe in ACCOUNT.items()]
    probes += [(f"{what} in {label}", probe) for label, name in targets for what, probe in repository(name).items()]
    for what, probe in probes:
        status, _, _ = call(key, *probe)
        say(f"{what} ({status})", status not in (401, 403))
    if bad:
        sys.exit(f"::error::The Copilot key can do more than Copilot requests, or an answer was unclear: {len(bad)}. No Mac starts.")
    print("The key can use Copilot and nothing else.")


if __name__ == "__main__":
    main()
