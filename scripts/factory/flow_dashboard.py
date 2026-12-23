"""Local factory health dashboard: one self-contained HTML page. Never committed, never published by CI.

    uv run --with plotly python3 -m scripts.factory.flow_dashboard [--out PATH] [--cache DIR] [--no-fetch]

Reads with the local `gh` login into an incremental cache, then renders. Definitions live in `flow.py`."""

import argparse
from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
import html
import json
import math
import os
from pathlib import Path
import re
import statistics

from . import flow, flow_fetch

REPO = "changelog-app/changelog"
START = datetime(2026, 12, 11, tzinfo=timezone.utc)
# Before one controller (3e0a0f89, 2026-12-13 11:57Z) the factory dispatched its own workflows with the owner's token.
COUNTED_FROM = datetime(2026, 12, 14, tzinfo=timezone.utc)
ROOT = Path(__file__).resolve().parents[2]
MARKERS = ROOT / ".github/factory/changes.json"
CACHE = Path(os.environ.get("XDG_CACHE_HOME") or Path.home() / ".cache") / "changelog-flow"
OUT = Path.home() / "Library/Application Support/changelog-flow/dashboard.html"
SEGMENT_COLORS = {"Merge queue": "#8e44ad", "Owner wait": "#e84393", "Design": "#f39c12", "Fix rounds": "#c0392b",
                  "Copilot coding": "#2980b9", "CI running": "#16a085", "Mac wait": "#8d5524", "Gate wait": "#81ecec",
                  "Seat wait": "#f1c40f", "Planning": "#95a5a6", "TestFlight": "#27ae60", "Other": "#dfe6e9"}
CANARY = re.compile(r"\bcanary\b", re.I)
CODE_COLORS = {"a": "#e67e22", "b": "#2980b9", "c": "#8e44ad", "d": "#16a085", "e": "#c0392b", "f": "#7f8c8d"}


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
    return {"items": items, "events": folder("timeline", lambda v: v["events"]), "runs": runs,
            "jobs": folder("jobs", lambda v: v["jobs"]), "annotations": folder("annotations"),
            "attempts": folder("attempts")}


def day(when):
    return when.astimezone(timezone.utc).date()


def days(now):
    out, d = [], START.date()
    while d <= now.date():
        out.append(d)
        d += timedelta(days=1)
    return out


def pct(values, q):
    values = sorted(v for v in values if v is not None)
    if not values:
        return None
    return values[min(len(values) - 1, max(0, math.ceil(q * len(values)) - 1))]


def model(snap, now):
    """Plain numbers for every chart; render() only draws them."""
    f = flow.Flow(snap, now)
    # Factory canaries were test ideas, not app work.
    ideas = [f.record(n) for n, item in snap["items"].items() if item["idea"] and not CANARY.search(item["title"])]
    ideas.sort(key=lambda r: r["filed"])
    shipped = [r for r in ideas if r["stage"] == "Shipped" and r["merged"]]
    segs = {r["n"]: f.segments(r["n"]) for r in ideas}
    factory_prs = [f.record(n) for n, item in snap["items"].items()
                   if item["pr"] and f.kind(n) == "Factory PR" and item.get("merged")]
    return {"now": now, "days": days(now), "ideas": ideas, "shipped": shipped, "segments": segs,
            "factory_prs": factory_prs,
            "interventions": [r for r in flow.interventions(snap) if r["at"] >= COUNTED_FROM], "mac": flow.mac_jobs(snap),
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


def per_day(rows, key, value=lambda r: 1):
    out = Counter()
    for r in rows:
        if key(r):
            out[day(key(r))] += value(r)
    return out


def rolling(counter, dates, width=7):
    return [sum(counter.get(d - timedelta(days=i), 0) for i in range(width)) for d in dates]


def render(m, markers):
    import plotly.graph_objects as go
    import plotly.io as pio

    dates, now = m["days"], m["now"]
    x = [d.isoformat() for d in dates]
    first = [True]

    lo = datetime.combine(dates[0], datetime.min.time(), timezone.utc)
    shown_markers = [(i + 1, mk) for i, mk in enumerate(markers) if lo <= flow.ts(mk["at"]) <= now]

    def mark(fig):
        for k, mk in shown_markers:
            at = flow.ts(mk["at"])
            fig.add_shape(type="line", x0=at, x1=at, yref="paper", y0=0, y1=1,
                          line={"color": "#aaa", "width": 1, "dash": "dot"})
            fig.add_annotation(x=at, yref="paper", y=1.02 + (k % 2) * 0.05, text=str(k), showarrow=False,
                               font={"size": 9, "color": "#666"}, hovertext=mk["label"])
        return fig

    def show(fig, height=340, markers_on=True):
        if markers_on:
            mark(fig)
        fig.update_layout(template="plotly_white", height=height, margin={"l": 50, "r": 20, "t": 30, "b": 40},
                          legend={"orientation": "h", "y": -0.18}, barmode=fig.layout.barmode or "stack",
                          font={"family": "-apple-system, BlinkMacSystemFont, sans-serif", "size": 12})
        out = pio.to_html(fig, include_plotlyjs=first[0], full_html=False, config={"displaylogo": False})
        first[0] = False
        return out

    parts = [marker_list(shown_markers)]

    # Interventions
    rows = m["interventions"]
    week = now - timedelta(days=7)
    shipped_week = sum(1 for r in m["shipped"] if r["merged"] >= week)
    recent = [r for r in rows if r["at"] >= week]
    kpis = [("Interventions, last 24 h", sum(1 for r in rows if r["at"] >= now - timedelta(days=1)), "goal 0"),
            ("Interventions, last 7 days", len(recent), f"{len(recent) / shipped_week:.1f} per shipped idea"
             if shipped_week else "no ideas shipped"),
            ("Ideas shipped, last 7 days", shipped_week, ""),
            ("Median lead time, last 7 days", fmt_h(statistics.median([r["lead_h"] for r in m["shipped"]
                                                                        if r["merged"] >= week]) if shipped_week else None),
             "filed to merged"),
            ("Open asks", sum(1 for s in m["asks"] if s[3]), "needs:decision now")]
    parts.append(kpi_html(kpis))
    fig = go.Figure()
    for code, name in flow.INTERVENTIONS.items():
        counts = per_day([r for r in rows if r["code"] == code], lambda r: r["at"])
        fig.add_bar(x=x, y=[counts.get(d, 0) for d in dates], name=name, marker_color=CODE_COLORS[code])
    fig.update_layout(title="Interventions per day by kind (goal 0)")
    parts.append(section("Interventions", "Every human-identity action on the factory. Everyone acts as one login, "
                         "so they're counted by kind. Factory writes made with the owner's token carry a marker and "
                         "are left out. Counted from Dec 14: before that the factory started its own workflows as the "
                         "owner.", show(fig)))
    total = per_day(rows, lambda r: r["at"])
    ships = per_day(m["shipped"], lambda r: r["merged"])
    fig = go.Figure()
    fig.add_scatter(x=x, y=[(a / b if b else None) for a, b in zip(rolling(total, dates), rolling(ships, dates))],
                    name="Interventions per shipped idea (7-day)", mode="lines+markers")
    fig.update_layout(title="Interventions per shipped idea, 7-day window")
    parts.append(show(fig, 280))
    parts.append(table_html(["When (UTC)", "Kind", "What", "Item"],
                            [(r["at"].strftime("%m-%d %H:%M"), flow.INTERVENTIONS[r["code"]], r["what"],
                              link(r["url"], f"#{r['n']}" if r["n"] else "run")) for r in reversed(rows[-20:])],
                            "Latest 20"))

    # Throughput
    fig = go.Figure()
    fig.add_bar(x=x, y=[ships.get(d, 0) for d in dates], name="Ideas shipped")
    fp = per_day(m["factory_prs"], lambda r: r["merged"])
    fig.add_bar(x=x, y=[fp.get(d, 0) for d in dates], name="Factory PRs merged (not app work)", marker_color="#bbb")
    fig.update_layout(title="Shipped per day", barmode="group")
    a = show(fig)
    filed = per_day(m["ideas"], lambda r: r["filed"])
    fig = go.Figure()
    cum = lambda c: [sum(c.get(d2, 0) for d2 in dates if d2 <= d) for d in dates]
    fig.add_scatter(x=x, y=cum(filed), name="Filed", mode="lines")
    fig.add_scatter(x=x, y=cum(ships), name="Shipped", mode="lines")
    wip = [f_ - s for f_, s in zip(cum(filed), cum(ships))]
    fig.add_scatter(x=x, y=wip, name="Not shipped (open or shelved)", mode="lines", line={"dash": "dot"})
    fig.update_layout(title="Ideas filed vs shipped, cumulative")
    parts.append(section("Throughput", "Ideas only; factory and infra PRs are shown separately.", a + show(fig)))

    # Lead time
    stages = [("Filed to planned", "filed", "planned"), ("Planned to build", "planned", "build_started"),
              ("Build to PR", "build_started", "pr_opened"), ("PR to merged", "pr_opened", "merged"),
              ("Merged to TestFlight", "merged", "testflight")]
    fig = go.Figure()
    window = lambda d: [r for r in m["shipped"] if d - timedelta(days=2) <= day(r["merged"]) <= d]
    fig.add_scatter(x=x, y=[pct([r["lead_h"] for r in window(d)], .5) for d in dates], name="Median", mode="lines+markers")
    fig.add_scatter(x=x, y=[pct([r["lead_h"] for r in window(d)], .9) for d in dates], name="p90", mode="lines",
                    line={"dash": "dash"})
    fig.update_layout(title="Lead time, filed to merged (hours, 3-day window by merge day)")
    a = show(fig)
    fig = go.Figure()
    for name, s, e in stages:
        fig.add_scatter(x=x, y=[pct([flow.hours(r[s], r[e]) for r in window(d)], .5) for d in dates], name=name,
                        mode="lines+markers")
    fig.update_layout(title="Median hours per stage (3-day window by merge day)")
    parts.append(section("Lead time", "Per shipped idea. p90 is the slowest tenth.", a + show(fig)))

    # Where time goes
    totals = defaultdict(lambda: defaultdict(float))
    for r in m["shipped"]:
        for a_, b_, seg in m["segments"][r["n"]]:
            totals[day(r["merged"])][seg] += (b_ - a_).total_seconds() / 3600
    fig = go.Figure()
    for seg in flow.SEGMENTS:
        fig.add_bar(x=x, y=[round(totals[d][seg] / max(1, ships.get(d, 0)), 2) for d in dates], name=seg,
                    marker_color=SEGMENT_COLORS[seg])
    fig.update_layout(title="Average hours per shipped idea by segment (by merge day)")
    parts.append(section("Where time goes", "Each moment counts once, for the first segment active then, in this "
                         "order: " + ", ".join(flow.SEGMENTS) + ".", show(fig, 380)))

    # Flow
    parts.append(section("Flow", "Every idea since the start, left to right.", show(sankey(go, m["ideas"]), 420, False)))

    # Gantt
    since = now - timedelta(days=14)
    recent_ideas = [r for r in m["ideas"] if (r["merged"] or now) >= since and r["stage"] != "Shelved"][-60:]
    fig = go.Figure()
    shown = set()
    for i, r in enumerate(recent_ideas):
        label = f"#{r['n']} {r['title'][:38]}"
        for a_, b_, seg in m["segments"][r["n"]]:
            if b_ < since:
                continue
            a_ = max(a_, since)
            fig.add_bar(y=[label], x=[(b_ - a_).total_seconds() * 1000], base=[a_.isoformat()], orientation="h",
                        name=seg, marker_color=SEGMENT_COLORS[seg], legendgroup=seg, showlegend=seg not in shown,
                        hovertemplate=f"{html.escape(label)}<br>{seg}: {fmt_h((b_ - a_).total_seconds() / 3600)}<extra></extra>")
            shown.add(seg)
    fig.update_layout(title="Ideas, last 14 days", barmode="overlay", xaxis={"type": "date"},
                      yaxis={"autorange": "reversed", "tickfont": {"size": 9}})
    parts.append(section("Timeline", "One row per idea active in the last 14 days, colored by segment.",
                         show(fig, max(400, 16 * len(recent_ideas) + 120))))

    # CI health
    fig = go.Figure()
    cats = sorted({r["category"] for r in m["mac"]})
    for cat in cats:
        c = per_day([r for r in m["mac"] if r["category"] == cat], lambda r: r["at"], lambda r: r["minutes"])
        fig.add_bar(x=x, y=[round(c.get(d, 0)) for d in dates], name=cat)
    fig.update_layout(title="Mac minutes per day by use")
    a = show(fig)
    waits = defaultdict(list)
    for r in m["mac"]:
        if r["wait"] is not None:
            waits[day(r["at"])].append(r["wait"])
    starved = per_day([r for r in m["mac"] if r["starved"]], lambda r: r["at"])
    jobs_day = per_day(m["mac"], lambda r: r["at"])
    fig = go.Figure()
    fig.add_scatter(x=x, y=[pct(waits[d], .5) for d in dates], name="Mac queue wait p50 (min)", mode="lines+markers")
    fig.add_scatter(x=x, y=[pct(waits[d], .9) for d in dates], name="p90 (min)", mode="lines", line={"dash": "dash"})
    fig.add_bar(x=x, y=[100 * starved.get(d, 0) / jobs_day[d] if jobs_day.get(d) else None for d in dates],
                name="Never got a runner (% of Mac jobs)", yaxis="y2", marker_color="#e74c3c", opacity=.4)
    fig.update_layout(title="Mac queue", yaxis={"title": "minutes", "rangemode": "tozero"},
                      yaxis2={"title": "% of Mac jobs", "overlaying": "y", "side": "right", "showgrid": False, "tickformat": ".0f",
                              "rangemode": "tozero"})
    b = show(fig)
    fig = go.Figure()
    for cause in sorted({c for _, c in m["red"]}):
        c = per_day([r for r in m["red"] if r[1] == cause], lambda r: r[0])
        fig.add_bar(x=x, y=[c.get(d, 0) for d in dates], name=cause)
    allr = per_day(m["rounds"], lambda r: r[1])
    redr = per_day([r for r in m["rounds"] if r[2] == "red"], lambda r: r[1])
    fig.add_scatter(x=x, y=[100 * redr.get(d, 0) / allr[d] if allr.get(d) else None for d in dates],
                    name="Red share of PR rounds (%)", yaxis="y2", mode="lines+markers", line={"color": "#333"})
    fig.update_layout(title="Red PR CI rounds by cause", yaxis={"title": "red rounds"},
                      yaxis2={"title": "% red", "overlaying": "y", "side": "right", "showgrid": False, "range": [0, 100]})
    parts.append(section("CI health", "Mac jobs on xcode and macos runners. Causes come from check-run annotations.",
                         a + b + show(fig)))

    # Owner load
    asks = per_day(m["asks"], lambda s: s[1])
    waited = defaultdict(list)
    for n, a_, b_, open_ in m["asks"]:
        if not open_:
            waited[day(b_)].append((b_ - a_).total_seconds() / 3600)
    fig = go.Figure()
    fig.add_bar(x=x, y=[asks.get(d, 0) for d in dates], name="Asks opened (needs:decision)")
    fig.add_scatter(x=x, y=[pct(waited[d], .5) for d in dates], name="Median hours to answer", yaxis="y2",
                    mode="lines+markers")
    fig.update_layout(title="Owner asks", yaxis={"title": "asks"},
                      yaxis2={"title": "hours", "overlaying": "y", "side": "right", "showgrid": False, "rangemode": "tozero",
                              "tickformat": ".1f"})
    parts.append(section("Owner load", "Asks the factory put to the owner and how long they waited.", show(fig)))
    return page(now, parts)


def sankey(go, ideas):
    links = Counter()
    for r in ideas:
        path = ["Filed", "Design" if r["design_approved"] or r["stage"] == "Design" else "No design"]
        shelved = r["stage"] == "Shelved"
        if not r["planned"]:
            path.append("Shelved" if shelved else "Not planned yet")
        else:
            path.append("Planned")
            if not r["pr_opened"]:
                path.append("Shelved" if shelved else "Waiting to build")
            else:
                path += ["Built", "Green first time" if r["red"] == 0 else "1 red round" if r["red"] == 1
                         else "2+ red rounds"]
                path.append("Merged" if r["merged"] else "Shelved" if shelved else "In flight")
        for a, b in zip(path, path[1:]):
            links[(a, b)] += 1
    names = list(dict.fromkeys(n for pair in links for n in pair))
    fig = go.Figure(go.Sankey(node={"label": names, "pad": 18}, link={
        "source": [names.index(a) for a, _ in links], "target": [names.index(b) for _, b in links],
        "value": list(links.values())}))
    fig.update_layout(title="Idea flow")
    return fig


def marker_list(shown):
    items = "".join(f"<li><b>{k}</b> {flow.ts(mk['at']):%b %-d %H:%M} {html.escape(mk['label'])}"
                    + (f" (#{int(mk['pr'])})" if mk.get("pr") else "") + "</li>" for k, mk in shown)
    return f'<details class="markers" open><summary>Factory changes (numbered dotted lines)</summary><ol>{items}</ol></details>'


def fmt_h(h):
    if h is None:
        return "–"
    return f"{h:.1f} h" if h < 48 else f"{h / 24:.1f} d"


def link(url, text):
    return f'<a href="{html.escape(url)}">{html.escape(text)}</a>'


def kpi_html(kpis):
    cells = "".join(f'<div class="kpi"><div class="v">{html.escape(str(v))}</div><div class="l">{html.escape(l)}</div>'
                    f'<div class="s">{html.escape(s)}</div></div>' for l, v, s in kpis)
    return f'<div class="kpis">{cells}</div>'


def table_html(head, rows, caption):
    body = "".join("<tr>" + "".join(f"<td>{c if str(c).startswith('<a ') else html.escape(str(c))}</td>" for c in r)
                   + "</tr>" for r in rows)
    return (f"<table><caption>{html.escape(caption)}</caption><tr>"
            + "".join(f"<th>{html.escape(h)}</th>" for h in head) + f"</tr>{body}</table>")


def section(title, note, body):
    return f'<section><h2>{html.escape(title)}</h2><p class="note">{html.escape(note)}</p>{body}</section>'


def page(now, parts):
    style = """body{font:14px -apple-system,BlinkMacSystemFont,sans-serif;margin:24px auto;max-width:1200px;color:#222}
h1{font-size:22px;margin:0}h2{font-size:18px;margin:32px 0 4px}.note{color:#666;margin:0 0 8px}
.kpis{display:flex;gap:12px;flex-wrap:wrap;margin:16px 0}.kpi{border:1px solid #ddd;border-radius:8px;padding:10px 14px;min-width:160px}
.kpi .v{font-size:26px;font-weight:600}.kpi .l{color:#444}.kpi .s{color:#888;font-size:12px}
table{border-collapse:collapse;width:100%;font-size:13px}caption{text-align:left;font-weight:600;padding:6px 0}
td,th{border-bottom:1px solid #eee;padding:4px 6px;text-align:left}.markers{color:#555;font-size:13px}
.markers ol{list-style:none;padding-left:0;columns:2}.markers b{display:inline-block;width:22px}footer{color:#777;font-size:12px;margin-top:32px}"""
    return (f"<!doctype html><html><head><meta charset='utf-8'><title>Factory health</title><style>{style}</style>"
            f"</head><body><h1>Factory health</h1><p class='note'>Updated {now:%Y-%m-%d %H:%M} UTC. Days are UTC. "
            "Numbered dotted lines mark factory changes.</p>" + "".join(parts) +
            "<footer>Definitions are in scripts/factory/flow.py. Lead time runs from filing to merge. A round is a "
            "PR CI attempt that ended green or red. Mac minutes count jobs on xcode and macos runners.</footer>"
            "</body></html>")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", type=Path, default=OUT)
    parser.add_argument("--cache", type=Path, default=CACHE)
    parser.add_argument("--no-fetch", action="store_true", help="render from the cache only")
    args = parser.parse_args(argv)
    now = datetime.now(timezone.utc).replace(microsecond=0)
    if args.no_fetch:
        snap = load_cache(args.cache)
    else:
        source = flow_fetch.Source(REPO, cache=args.cache)
        snap = flow_fetch.snapshot(source, START, now)
    markers = json.loads(MARKERS.read_text())
    args.out.parent.mkdir(parents=True, exist_ok=True)
    tmp = args.out.with_suffix(".tmp")
    tmp.write_text(render(model(snap, now), markers))
    os.replace(tmp, args.out)
    print(args.out)


if __name__ == "__main__":
    main()
