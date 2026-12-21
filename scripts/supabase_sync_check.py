"""Aggregate practice sync counts for a time window, for the public job summary (supabase-sync-check.yml).

Owner request (coordinator 2026-12-21): confirm a two-device practice sync trial without agent credentials. Prints
counts only: practice log events written, push_jobs of practice logs by state, gateway requests to widget-summary,
push and realtime by outcome. Fixed SQL maps raw values to fixed labels inside the query; every row is checked against
LABELS and integer counts, else that block reads "unavailable". Never prints rows, IDs, payloads or HTTP bodies.

Env: SUPABASE_ACCESS_TOKEN, SUPABASE_PROJECT_ID; HOURS (default 2), SINCE and UNTIL (UTC `YYYY-MM-DDTHH:MM[:SS][Z]`).
"""

from datetime import datetime, timedelta, timezone
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.supabase.com/v1/projects/"
STAMP = "%Y-%m-%dT%H:%M:%SZ"
MAX_WINDOW = timedelta(hours=24)  # Logs endpoint limit.
# Run 50760725285: both calls 403 from Actions with urllib's default agent; the Ruby deploy proof gets through.
AGENT = "changelog-supabase-sync-check/1"
EDGE_BLOCK = -2  # Cloudflare refused the client (error 1010), not the token.

# Practice logs only: real-log volume would expose a real family's activity in a public log.
DB_SQL = """
select 'events' as metric, 'written' as label, count(*)::int as n
  from public.events e join public.logs l on l.id = e.log_id
  where l.practice and e.created_at >= '{since}'::timestamptz and e.created_at < '{until}'::timestamptz
union all
select 'push_jobs', case when j.state in ('pending', 'done', 'dropped') then j.state else 'other' end, count(*)::int
  from public.push_jobs j join public.logs l on l.id = j.log_id
  where l.practice and j.created_at >= '{since}'::timestamptz and j.created_at < '{until}'::timestamptz
  group by 2
"""
# Gateway (API) logs, ClickHouse dialect. Not separable by practice log: totals across all clients.
LOGS_SQL = """
select multiIf(path like '/functions/v1/widget-summary%', 'widget-summary',
               path = '/functions/v1/push' or path like '/functions/v1/push/%', 'push', 'realtime') as route,
       multiIf(status >= 500, '5xx', status >= 400, '4xx', 'ok') as result,
       count() as requests
from (select log_attributes['request.path'] as path,
             toInt32OrZero(log_attributes['response.status_code']) as status
      from logs where source = 'edge_logs')
where path like '/functions/v1/widget-summary%' or path = '/functions/v1/push' or path like '/functions/v1/push/%'
   or path like '/realtime/v1/%'
group by route, result
"""
LABELS = {
    ("metric", "label", "n"): {"events": {"written"}, "push_jobs": {"pending", "done", "dropped", "other"}},
    ("route", "result", "requests"): {"widget-summary": {"ok", "4xx", "5xx"}, "push": {"ok", "4xx", "5xx"},
                                      "realtime": {"ok", "4xx", "5xx"}},
}


def window(env, now):
    """(since, until) from HOURS/SINCE/UNTIL; ValueError on anything else."""
    def stamp(name):
        text = env.get(name, "").strip()
        if not text:
            return None
        match = re.fullmatch(r"(\d{4}-\d{2}-\d{2})T(\d{2}:\d{2})(:\d{2})?Z?", text)
        if not match:
            raise ValueError(f"{name}: use UTC YYYY-MM-DDTHH:MM")
        return datetime.fromisoformat(f"{match[1]}T{match[2]}{match[3] or ':00'}+00:00")
    hours = env.get("HOURS", "").strip() or "2"
    if not re.fullmatch(r"\d{1,2}(\.\d{1,2})?", hours) or not 0 < float(hours) <= 24:
        raise ValueError("HOURS: a number up to 24")
    until = stamp("UNTIL") or now.replace(microsecond=0)
    since = stamp("SINCE") or until - timedelta(hours=float(hours))
    if not timedelta(0) < until - since <= MAX_WINDOW or until > now + timedelta(minutes=5):
        raise ValueError("window: start before end, at most 24 h, not in the future")
    return since, until


def counts(rows, keys):
    """{(name, label): n} when every row is exactly an allowlisted label with a whole count, else None."""
    allowed, out = LABELS[keys], {}
    if not isinstance(rows, list):
        return None
    for row in rows:
        if not isinstance(row, dict) or set(row) != set(keys):
            return None
        name, label, n = (row[k] for k in keys)
        if isinstance(n, str) and n.isdigit():
            n = int(n)
        if label not in allowed.get(name, ()) or type(n) is not int or n < 0 or (name, label) in out:
            return None
        out[(name, label)] = n
    return out


def call(request):
    """Parsed JSON, or the HTTP status as an int. Bodies and errors never print: they can echo SQL or credentials."""
    try:
        with urllib.request.urlopen(request, timeout=60) as response:
            return json.load(response)
    except urllib.error.HTTPError as error:
        try:
            page = error.read(4096)
        except (OSError, ValueError):
            page = b""
        return EDGE_BLOCK if error.code == 403 and b"error code: 1010" in page else error.code
    except (OSError, ValueError):
        return 0


def database(ref, token, since, until):
    query = DB_SQL.format(since=since.strftime(STAMP), until=until.strftime(STAMP))
    body = json.dumps({"query": query, "read_only": True}).encode()
    return call(urllib.request.Request(f"{API}{ref}/database/query", data=body, method="POST", headers={
        "Authorization": f"Bearer {token}", "Content-Type": "application/json", "User-Agent": AGENT}))


def gateway(ref, token, since, until):
    query = urllib.parse.urlencode({"sql": LOGS_SQL, "iso_timestamp_start": since.strftime(STAMP),
                                    "iso_timestamp_end": until.strftime(STAMP)})
    reply = call(urllib.request.Request(f"{API}{ref}/analytics/endpoints/logs?{query}",
                                        headers={"Authorization": f"Bearer {token}", "User-Agent": AGENT}))
    if isinstance(reply, dict):
        return -1 if reply.get("error") else reply.get("result")
    return reply


def reason(reply):
    """Why a block is unavailable, from fixed words only."""
    if isinstance(reply, int) and not isinstance(reply, bool):
        fixed = {0: "no response", -1: "query error", EDGE_BLOCK: "HTTP 403, edge blocked client"}
        return fixed.get(reply, f"HTTP {reply}")
    return "unexpected rows"


def report(since, until, db, logs):
    """Markdown with fixed rows; returns (lines, ok)."""
    lines = ["## Supabase sync check", "", f"Window (UTC): {since.strftime(STAMP)} to {until.strftime(STAMP)}", ""]
    ok = True
    found = counts(db, ("metric", "label", "n"))
    lines += ["Practice logs only.", "", "| Practice log | Count |", "|---|---:|"]
    if found is None:
        ok = False
        lines.append(f"| unavailable ({reason(db)}) | - |")
    else:
        lines.append(f"| events written | {found.get(('events', 'written'), 0)} |")
        lines += [f"| push_jobs {state} | {found.get(('push_jobs', state), 0)} |"
                  for state in ("pending", "done", "dropped", "other")]
    found = counts(logs, ("route", "result", "requests"))
    lines += ["", "Gateway requests, all clients.", "", "| Route | ok | 4xx | 5xx |", "|---|---:|---:|---:|"]
    if found is None:
        ok = False
        lines.append(f"| unavailable ({reason(logs)}) | - | - | - |")
    else:
        lines += [f"| {route} | " + " | ".join(str(found.get((route, r), 0)) for r in ("ok", "4xx", "5xx")) + " |"
                  for route in ("widget-summary", "push", "realtime")]
    return lines, ok


def main(env=os.environ, now=None, out=sys.stdout):
    ref, token = env.get("SUPABASE_PROJECT_ID", ""), env.get("SUPABASE_ACCESS_TOKEN", "")
    if not re.fullmatch(r"[a-z]{20}", ref) or not token:
        out.write("Supabase sync check: missing or invalid Supabase settings.\n")
        return 1
    try:
        since, until = window(env, now or datetime.now(timezone.utc))
    except ValueError as error:
        out.write(f"Supabase sync check: {error}.\n")
        return 1
    lines, ok = report(since, until, database(ref, token, since, until), gateway(ref, token, since, until))
    out.write("\n".join(lines) + "\n")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
