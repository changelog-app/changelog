"""Verify Copilot model access without inference, redirects or raw diagnostics."""

import http.client
import json
import os
import sys


def copilot():
    token = os.environ["COPILOT_GITHUB_TOKEN"]
    if not token:
        return "failed"
    connection = http.client.HTTPSConnection("api.business.githubcopilot.com", timeout=15)
    try:
        connection.request("GET", "/models", headers={"Authorization": "token " + token,
                                                     "User-Agent": "factory-capability", "Accept": "application/json"})
        response = connection.getresponse()
        if response.status != 200:
            return "failed"
        raw = response.read(2**20 + 1)
        if len(raw) > 2**20:
            return "failed"
        models = json.loads(raw)["data"]
        return "healthy" if isinstance(models, list) and any(
            isinstance(m, dict) and isinstance(m.get("id"), str) and m["id"] for m in models
        ) else "failed"
    finally:
        connection.close()


def main(args):
    if args != ["copilot"]:
        return 2
    try:
        result = copilot()
    except (OSError, http.client.HTTPException, ValueError, KeyError, TypeError):
        result = "failed"
    print("status=" + result)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
