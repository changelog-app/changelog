"""Local factory health dashboard: one self-contained HTML page. Never committed, never published by CI.

    uv run --with plotly==7.2.0 python3 -m scripts.factory.flow_dashboard [--out PATH] [--cache DIR] [--no-fetch]
        [--serve [PORT]]

Reads with the local `gh` login into an incremental cache, then renders. Definitions live in `flow.py`. `--serve` shows
the page on 127.0.0.1 with a Refresh button; the file on disk has none."""

import argparse
import contextlib
from datetime import datetime, timedelta, timezone
import fcntl
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import secrets
import threading
import time
import traceback

from . import flow, flow_credits, flow_fetch

REPO = "changelog-app/changelog"
START = datetime(2026, 12, 11, tzinfo=timezone.utc)
# Before one controller (3e0a0f89, 2026-12-13 11:57Z) the factory dispatched its own workflows with the owner's token.
COUNTED_FROM = datetime(2026, 12, 14, tzinfo=timezone.utc)
ROOT = Path(__file__).resolve().parents[2]
MARKERS = ROOT / ".github/factory/changes.json"
# Up to #717 factory PRs were listed in that file by hand; later ones are taken from their titles.
MARKED_FROM = datetime(2026, 12, 25, 14, 11, tzinfo=timezone.utc)
CACHE = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "changelog-flow"
OUT = Path.home() / "Library/Application Support/changelog-flow/dashboard.html"
PORT = 8421
# Opening the page with data older than STALE refreshes it, but not within RETRY of the last try: a failure stays readable.
STALE, RETRY = 3600, 600


def load_cache(cache):
    """Snapshot from the cache alone (no network)."""
    cache = Path(cache)
    def read(name):
        return json.loads((cache / name).read_text())
    items = {int(k): v for k, v in read("items.json").items()}
    runs = {}
    for name in ("runs-all.json", "runs-ci.yml.json", "runs-agent-qa.yml.json"):
        if (cache / name).exists():
            runs.update({int(k): v for k, v in read(name).items()})
    def folder(sub, pick=lambda v: v):
        return {int(p.stem): pick(json.loads(p.read_text())) for p in (cache / sub).glob("*.json")}
    # Jobs kept while their run was going have no end; once it is over they are only right after the next read.
    jobs = {rid: v["jobs"] for rid, v in folder("jobs").items()
            if not v.get("open") or runs.get(rid, {}).get("status") != "completed"}
    # Older cache files: attempts as bare rows, annotations as message lists (classified on read).
    return {"items": items, "events": folder("timeline", lambda v: v["events"]), "runs": runs, "jobs": jobs,
            "annotations": folder("annotations", lambda v: v["cause"] if isinstance(v, dict) else flow.cause(v)),
            "attempts": folder("attempts", lambda v: v["rows"] if isinstance(v, dict) else v)}


def through(cache):
    """When the cache last read GitHub (items stamp is taken five minutes early)."""
    stamp = json.loads((Path(cache) / "meta.json").read_text()).get("items")
    return flow.ts(stamp) + timedelta(minutes=5) if stamp else None


def day(when):
    return when.astimezone(timezone.utc).date()


def days(now):
    out, d = [], START.date()
    while d <= now.date():
        out.append(d)
        d += timedelta(days=1)
    return out


def model(snap, now):
    """Plain numbers for every chart; render() only draws them."""
    f = flow.Flow(snap, now)
    ideas = [f.record(n) for n, item in snap["items"].items() if item["idea"] and not flow.canary(item)]
    ideas.sort(key=lambda r: r["filed"])
    shipped = [r for r in ideas if r["stage"] == "Shipped" and r["merged"]]
    segs = {r["n"]: f.segments(r["n"]) for r in ideas}
    factory_prs = [f.record(n) for n, item in snap["items"].items()
                   if item["pr"] and f.kind(n) == "Off-factory PR" and item.get("merged")]
    incidents = flow.Incidents(snap, f, flow.interventions(snap), now)
    # Completed CI runs whose jobs the cache never read, and bot holds older than four hours on open items.
    missing = sum(1 for r in snap["runs"].values() if r["path"] == flow.CI and r["status"] == "completed"
                  and r["id"] not in snap["jobs"] and flow.ts(r["created"]) >= COUNTED_FROM)
    held = lambda n: flow.BOT_HOLDS - ({"factory:parked"} if f.in_hand(n) else set())
    stalls = sum(1 for n, item in snap["items"].items() if item["state"] == "open" and any(
        b == now and now - a > timedelta(hours=4)
        for a, b, _ in flow.label_spans(snap["events"].get(n, []), held(n), now)))
    return {"now": now, "days": days(now), "ideas": ideas, "shipped": shipped, "segments": segs,
            "factory_prs": factory_prs, "counted_from": COUNTED_FROM,
            "actions": [r for r in incidents.rows if r["at"] >= COUNTED_FROM],
            "incidents": [i for i in incidents.list if i["start"] >= COUNTED_FROM],
            "missing": missing, "stalls": stalls, "mac": flow.mac_jobs(snap),
            "red": flow.red_causes(snap), "rounds": [r for n in snap["items"] if snap["items"][n]["pr"]
                                                     and f.kind(n) != "Dependabot" for r in f.rounds(n)],
            "asks": ask_spans(snap, now), "steps": [(r, f.step(r["n"])) for r in ideas if r["open"]],
            "stuck": any(i["state"] == "open" and set(flow.STUCK) & set(i["labels"]) for i in snap["items"].values())}


def ask_spans(snap, now):
    """(item, asked, answered, still open). A closed item's ask ends at its close even if the label stayed."""
    out = []
    for n, events in snap["events"].items():
        item = snap["items"].get(n)
        if not item:
            continue
        for a, b in flow.spans(events, "labeled", {"unlabeled"}, now, label=flow.ASK):
            if b == now and item["state"] == "closed":
                b = max(a, flow.ts(item["closed"]))
            out.append((n, a, b, b == now))
    return out


def refresh(out, cache, fetch=True):
    """Read GitHub (or only the cache) and replace the page. One at a time per cache, across processes."""
    source = flow_fetch.Source(REPO, cache=cache)
    with open(Path(cache) / "lock", "a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        now = datetime.now(timezone.utc).replace(microsecond=0)
        if fetch:
            snap = flow_fetch.snapshot(source, START, now)
        else:
            snap = load_cache(cache)
            now = min(now, through(cache) or now).replace(microsecond=0)
        markers = flow.markers(snap["items"], json.loads(MARKERS.read_text()), MARKED_FROM)
        out.parent.mkdir(parents=True, exist_ok=True)
        tmp = out.with_suffix(".tmp")
        from .flow_page import render
        tmp.write_text(render(model(snap, now) | {"credits": flow_credits.read(source, now, fetch)}, markers))
        os.replace(tmp, out)


def reason(error):
    """One plain sentence for the page."""
    text = str(error)
    if isinstance(error, flow_fetch.GitHubOperationError):
        if "HTTP 401" in text:
            return "GitHub did not accept the login; run gh auth login once, then try again."
        if "HTTP 403" in text or "HTTP 429" in text:
            return "GitHub's request limit is used up; try again in an hour."
        if "network error" in text or "timed out" in text:
            return "GitHub could not be reached; check the internet connection and the gh login."
        return "GitHub answered with an error; try again in a few minutes."
    if isinstance(error, FileNotFoundError) and error.filename in ("gh", b"gh"):
        return "The gh command is missing on this Mac."
    return "Something in the dashboard code failed; the server log has the details."


class Refresher:
    """Runs one refresh at a time in the background and remembers how the last one ended."""

    def __init__(self, work):
        self.work, self.lock = work, threading.Lock()
        self.since = self.took = self.error = None
        self.ended = 0

    def start(self):
        with self.lock:
            if self.since is not None:
                return False
            self.since = time.monotonic()
        threading.Thread(target=self.run, daemon=True).start()
        return True

    def run(self):
        error = None
        try:
            self.work()
        except Exception as caught:
            error = reason(caught)
            traceback.print_exc()
        with self.lock:
            self.took, self.error, self.since = round(time.monotonic() - self.since), error, None
            self.ended = time.time()

    def status(self):
        with self.lock:
            return {"running": self.since is not None, "took": self.took, "error": self.error,
                    "seconds": round(time.monotonic() - self.since) if self.since is not None else None}


def server(out, refresher, port=PORT):
    """The page plus Refresh, for this machine only. Foreign Host (DNS rebinding) or Origin (other sites) is refused."""
    from .flow_page import EMPTY, with_refresh
    token = secrets.token_urlsafe(32)

    class Handler(BaseHTTPRequestHandler):
        def names(self):
            return [f"{name}:{self.server.server_port}" for name in ("127.0.0.1", "localhost")]

        def answer(self, code, body, kind="application/json"):
            body = (body if isinstance(body, str) else json.dumps(body)).encode()
            self.send_response(code)
            for key, value in (("Content-Type", f"{kind}; charset=utf-8"), ("Content-Length", len(body)),
                               ("Cache-Control", "no-store"), ("X-Frame-Options", "DENY"),
                               ("X-Content-Type-Options", "nosniff")):
                self.send_header(key, str(value))
            self.end_headers()
            self.wfile.write(body)

        def state(self):
            written, now = out.stat().st_mtime_ns if out.exists() else 0, time.time()
            return refresher.status() | {"page": str(written), "stale": now - written / 1e9 > STALE
                                         and now - refresher.ended > RETRY}

        def do_GET(self):
            if self.headers.get("Host") not in self.names():
                return self.answer(403, {})
            if self.path == "/status":
                return self.answer(200, self.state())
            if self.path != "/":
                return self.answer(404, {})
            state = self.state()
            page = out.read_text() if out.exists() else EMPTY
            self.answer(200, with_refresh(page, token, state["page"]), "text/html")

        def do_POST(self):
            trusted = (self.headers.get("Host") in self.names()
                       and self.headers.get("Origin") in [f"http://{name}" for name in self.names()]
                       and hmac.compare_digest(self.headers.get("X-Refresh-Token", "").encode(), token.encode()))
            if not trusted:
                return self.answer(403, {})
            if self.path != "/refresh":
                return self.answer(404, {})
            refresher.start()
            self.answer(202, self.state())

        def log_message(self, *args):
            pass

    return ThreadingHTTPServer(("127.0.0.1", port), Handler)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=OUT)
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument("--no-fetch", action="store_true", help="render from the cache only")
    parser.add_argument("--serve", type=int, nargs="?", const=PORT, metavar="PORT",
                        help=f"show the page with a Refresh button on 127.0.0.1 (default port {PORT})")
    args = parser.parse_args(argv)
    if args.serve is None:
        refresh(args.out, args.cache, fetch=not args.no_fetch)
        print(args.out)
        return
    work = Refresher(lambda: refresh(args.out, args.cache, fetch=not args.no_fetch))
    with server(args.out, work, args.serve) as local:
        print(f"http://127.0.0.1:{local.server_port}/", flush=True)
        with contextlib.suppress(KeyboardInterrupt):
            local.serve_forever()


if __name__ == "__main__":
    main()
