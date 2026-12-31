"""Redact Supabase CLI output before the public deploy log shows it.

Copies stdin to stdout with the deploy values (raw and URL-encoded), key/JWT shapes and URL
credentials replaced by ***. The workflow adds ::add-mask:: in bash first.

--failed-step: the last 20 lines. If a migration ran: only its error code and statement number.
"""

import os
import re
import sys
import urllib.parse

NAMES = ("SUPABASE_ACCESS_TOKEN", "SUPABASE_DB_PASSWORD", "SUPABASE_PROJECT_ID")
SHAPES = re.compile(r"\bsb[a-z]{0,2}_[A-Za-z0-9_-]{8,}|\beyJ[\w-]{8,}\.[\w-]+\.[\w-]*")
CREDENTIALS = re.compile(r"(?<=://)[^/\s@]+@")


def values(env):
    raw = {env.get(name, "") for name in NAMES}
    return sorted((raw | {urllib.parse.quote(value, safe="") for value in raw}) - {""}, key=len, reverse=True)


def redact(text, secrets):
    for secret in secrets:
        text = text.replace(secret, "***")
    return SHAPES.sub("***", CREDENTIALS.sub("***@", text))


def failed_step(lines):
    text = "".join(lines)
    if "Applying migration " not in text:
        return lines[-20:]
    code = re.search(r"\(SQLSTATE ([0-9A-Z]{5})\)", text)
    statement = re.search(r"At statement: (\d+)", text)
    return [f"SQLSTATE {code[1] if code else 'unknown'}, statement {statement[1] if statement else 'unknown'}\n"]


def main(env=os.environ, arguments=sys.argv[1:]):
    secrets = values(env)
    for line in failed_step(sys.stdin.readlines()) if arguments == ["--failed-step"] else sys.stdin:
        sys.stdout.write(redact(line, secrets))


if __name__ == "__main__":
    main()
