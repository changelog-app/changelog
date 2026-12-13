"""Meter explicit API attempts separately from opaque gh commands in one sweep process."""

from datetime import datetime, timezone
from email.utils import parsedate_to_datetime
from http.client import HTTPException, parse_headers
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit


def request_headers(page):
    status = re.fullmatch(rb"HTTP/[\d.]+ (\d{3})(?: [^\r\n]*)?\r?\n", page.readline())
    if not status:
        raise RuntimeError("no HTTP response")
    return int(status[1]), parse_headers(page)


def retry_delay(status, headers, page, attempt, now):
    if status not in {403, 429, 500, 502, 503, 504}:
        return None
    waits = [2 ** attempt]
    limited = status == 429
    if "Retry-After" in headers:
        raw = headers["Retry-After"]
        waits.append(int(raw) if raw.isdigit() else (parsedate_to_datetime(raw) - now).total_seconds())
        limited = True
    if headers.get("X-RateLimit-Remaining") == "0":
        waits.append(int(headers["X-RateLimit-Reset"]) - now.timestamp() + 1)
        limited = True
    if status in {403, 429}:
        message = page.read(8192).lower()
        if status == 429 or b"secondary rate limit" in message or b"abuse detection" in message:
            if len(waits) == 1:
                waits.append(60 * 2 ** attempt)
            limited = True
        if not limited:
            return None
    return max(waits)


def next_page(path, link):
    result = None
    for entry in re.split(r",\s*(?=<)", link) if link else ():
        match = re.fullmatch(r'\s*<([^>]+)>;\s*rel="([^"]+)"\s*', entry)
        if not match:
            raise RuntimeError("invalid GitHub pagination link")
        if match[2] == "next":
            # Retain the original endpoint. Only GitHub's cursor/query may change.
            target = urlsplit(match[1])
            if result or target.scheme != "https" or target.netloc != "api.github.com" or not target.query:
                raise RuntimeError("invalid GitHub pagination link")
            result = path.partition("?")[0] + "?" + target.query
    return result


class Transport:
    def __init__(self):
        self.api_calls = self.gh_operations = 0
        self.blocked = False
        self.wait_budget = 300

    def output(self):
        if target := os.environ.get("GITHUB_OUTPUT"):
            with open(target, "a", encoding="utf-8") as file:
                file.write(f"api_calls={self.api_calls}\ngh_operations={self.gh_operations}\n")

    def _invoke(self, command, **kwargs):
        if self.blocked:
            raise RuntimeError("GitHub rate limit not cleared")
        if command[1] == "api":
            self.api_calls += 1
        else:
            self.gh_operations += 1
        env = os.environ.copy()
        env.pop("GH_DEBUG", None)
        try:
            return subprocess.run(command, env=env, timeout=90, **kwargs)
        except subprocess.TimeoutExpired:
            # TimeoutExpired includes argv, which can contain write payloads.
            raise RuntimeError("GitHub request timed out") from None

    def _read(self, path, options, decode):
        for attempt in range(4):
            with tempfile.TemporaryFile(dir=os.environ.get("RUNNER_TEMP") or ".") as page:
                result = self._invoke(["gh", "api", "--include", path, *options],
                                      stdout=page, stderr=subprocess.PIPE)
                page.seek(0)
                try:
                    status, headers = request_headers(page)
                except (HTTPException, RuntimeError):
                    self._check_limit(result.stderr)
                    raise RuntimeError("no complete HTTP response") from None
                if 200 <= status < 300 and not result.returncode:
                    return headers, decode(page)
                limited = (status in {403, 429} or "Retry-After" in headers
                           or headers.get("X-RateLimit-Remaining") == "0")
                try:
                    now = parsedate_to_datetime(headers["Date"]) if headers.get("Date") else datetime.now(timezone.utc)
                    # gh can send its secondary-limit diagnosis to stderr (e.g. --jq).
                    diagnostic = io.BytesIO(page.read(4096) + b"\n" + result.stderr[:4095])
                    delay = retry_delay(status, headers, diagnostic, attempt, now)
                except (TypeError, ValueError, KeyError, OverflowError):
                    self.blocked = limited
                    raise RuntimeError("invalid GitHub retry headers") from None
            if delay is None or attempt == 3 or delay > self.wait_budget:
                self.blocked = limited and delay is not None
                raise RuntimeError(f"GitHub HTTP {status}")
            self.wait_budget -= delay
            time.sleep(delay)

    def read(self, path, options=()):
        _, body = self._read(path, options, lambda page: page.read().decode())
        return body

    def pages(self, path):
        seen = set()
        while path:
            if path in seen:
                raise RuntimeError("repeated GitHub pagination link")
            seen.add(path)
            headers, body = self._read(path, (), json.load)
            yield body
            path = next_page(path, headers.get("Link", ""))

    def command(self, command, **kwargs):
        """One opaque CLI operation or one API mutation; never replay either."""
        if command[0] != "gh" or "--paginate" in command:
            raise ValueError("expected a single gh operation")
        try:
            result = self._invoke(command, **kwargs)
        except subprocess.CalledProcessError as err:
            self._check_limit(err.stderr)
            raise RuntimeError("GitHub operation failed") from None
        if result.returncode:
            self._check_limit(result.stderr)
        return result

    def _check_limit(self, stderr):
        if isinstance(stderr, bytes):
            stderr = stderr.decode(errors="replace")
        if isinstance(stderr, str) and re.search(
            r"\bHTTP 429\b|secondary rate limit|API rate limit exceeded|abuse detection", stderr, re.I
        ):
            self.blocked = True


transport = Transport()


def reporting_budget():
    # Optional reporting never waits on or competes with essential work.
    try:
        result = subprocess.run(["gh", "api", "rate_limit"], stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, check=True, timeout=30)
        core = json.loads(result.stdout)["resources"]["core"]
        limit, remaining = core["limit"], core["remaining"]
        return (type(limit) is int and type(remaining) is int and limit > 0
                and 0 <= remaining <= limit and 5 * remaining >= limit)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        return False


if __name__ == "__main__" and sys.argv[1:] == ["--reporting-budget"]:
    reporting = reporting_budget()
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as output:
        print(f"reporting={str(reporting).lower()}", file=output)
    if not reporting:
        print("Deferring optional reporting: REST budget below 20% or unavailable.")
