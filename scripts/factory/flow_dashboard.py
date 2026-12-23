"""Local factory health dashboard: one self-contained HTML page. Never committed, never published by CI.

    uv run --with plotly==7.2.0 python3 -m scripts.factory.flow_dashboard [--out PATH] [--cache DIR] [--no-fetch]

Reads with the local `gh` login into an incremental cache, then renders. Definitions live in `flow.py`."""

import argparse
from datetime import datetime, timedelta, timezone
import json
import os
from pathlib import Path

from . import flow, flow_fetch

REPO = "changelog-app/changelog"
START = datetime(2026, 12, 11, tzinfo=timezone.utc)
# Before one controller (3e0a0f89, 2026-12-13 11:57Z) the factory dispatched its own workflows with the owner's token.
COUNTED_FROM = datetime(2026, 12, 14, tzinfo=timezone.utc)
ROOT = Path(__file__).resolve().parents[2]
MARKERS = ROOT / ".github/factory/changes.json"
CACHE = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "changelog-flow"
OUT = Path.home() / "Library/Application Support/changelog-flow/dashboard.html"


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
    # Older cache files: attempts as bare rows, annotations as message lists (classified on read).
    return {"items": items, "events": folder("timeline", lambda v: v["events"]), "runs": runs,
            "jobs": folder("jobs", lambda v: v["jobs"]),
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
    stalls = sum(1 for n, item in snap["items"].items() if item["state"] == "open" and any(
        b == now and now - a > timedelta(hours=4)
        for a, b, _ in flow.label_spans(snap["events"].get(n, []), flow.BOT_HOLDS, now)))
    return {"now": now, "days": days(now), "ideas": ideas, "shipped": shipped, "segments": segs,
            "factory_prs": factory_prs, "counted_from": COUNTED_FROM,
            "actions": [r for r in incidents.rows if r["at"] >= COUNTED_FROM],
            "incidents": [i for i in incidents.list if i["start"] >= COUNTED_FROM],
            "missing": missing, "stalls": stalls, "mac": flow.mac_jobs(snap),
            "red": flow.red_causes(snap), "rounds": [r for n in snap["items"] if snap["items"][n]["pr"]
                                                     and f.kind(n) != "Dependabot" for r in f.rounds(n)],
            "asks": ask_spans(snap, now)}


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


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=OUT)
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument("--no-fetch", action="store_true", help="render from the cache only")
    args = parser.parse_args(argv)
    now = datetime.now(timezone.utc).replace(microsecond=0)
    if args.no_fetch:
        snap = load_cache(args.cache)
        now = min(now, through(args.cache) or now).replace(microsecond=0)
    else:
        source = flow_fetch.Source(REPO, cache=args.cache)
        snap = flow_fetch.snapshot(source, START, now)
    markers = json.loads(MARKERS.read_text())
    args.out.parent.mkdir(parents=True, exist_ok=True)
    tmp = args.out.with_suffix(".tmp")
    from .flow_page import render
    tmp.write_text(render(model(snap, now), markers))
    os.replace(tmp, args.out)
    print(args.out)


if __name__ == "__main__":
    main()
