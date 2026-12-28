"""HTML for the local factory health dashboard: Bands look (flat, warm, light and dark), numbers first, then charts.

Plotly is imported here only, so ci-core never needs it. Data comes from `flow_dashboard.model`."""

from collections import Counter, defaultdict
from datetime import datetime, timedelta, timezone
import html
import json
import math
import statistics

from . import flow, flow_credits, flow_front, flow_idea

# Pebble/Bands tokens (docs/design/pebble-tokens.json `color`): page, band, raised, text, separator, accent.
THEME = {
    "light": {"bg": "#F6EBD9", "band": "#EEDFC6", "raised": "#FFF8EC", "text": "#2E2418", "muted": "#62513C",
              "line": "#E0CEAF", "accent": "#643B0D", "good": "#3F6E5A", "bad": "#9A4C1C",
              "link": "rgba(136,115,88,0.22)"},
    "dark": {"bg": "#1A150F", "band": "#120E09", "raised": "#272018", "text": "#F5EADB", "muted": "#C2B29C",
             "line": "#362D22", "accent": "#F2B565", "good": "#8DBB9C", "bad": "#E8875B",
             "link": "rgba(194,178,156,0.16)"},
}
# Warm mid-tones that read on both backgrounds.
SEGMENT_COLORS = {"Merge queue": "#6E5A8A", "Owner wait": "#A0526D", "Design": "#E0A04A", "Fix rounds": "#9A4C1C",
                  "Copilot coding": "#5B7C8D", "CI running": "#3F6E5A", "Review": "#87A1AE", "Mac wait": "#7A4A1E", "Gate wait": "#9DB4A0",
                  "Seat wait": "#D9B26A", "Blocked": "#8F8574", "On hold": "#A08FA8", "Planning": "#B8A58A", "TestFlight": "#7A8B5A",
                  "Other": "#D8CBB6"}
CLASS_COLORS = {"recovery": "#9A4C1C", "unknown": "#B8A58A", "owner": "#5B7C8D", "relay": "#6E5A8A",
                "delivery": "#7A8B5A", "automation": "rgba(136,115,88,0.35)"}
CAUSE_ORDER = ("Off-factory fix", "Stall or hold", "Hands-on commits", "Red CI or stuck Copilot", "CI re-run",
               "Manual wake")
INCIDENT_COLORS = dict(zip(CAUSE_ORDER, ("#9A4C1C", "#A0526D", "#7A4A1E", "#5B7C8D", "#6E5A8A", "#887358")))
REPO_URL = "https://github.com/changelog-app/changelog"
SERIES = ["#9A4C1C", "#5B7C8D", "#E0A04A", "#3F6E5A", "#A0526D", "#887358", "#6E5A8A", "#7A8B5A", "#C98A3D"]
MARK = "rgba(136,115,88,0.6)"
MARK_LINE = "rgba(136,115,88,0.28)"
# Fixed per name so a category keeps its color across days and charts.
MAC_COLORS = {"PR shards": "#9A4C1C", "Merge queue": "#5B7C8D", "Full suite": "#E0A04A", "TestFlight": "#7A8B5A",
              "QA tour": "#A0526D", "CodeQL build": "#6E5A8A", "Agent QA": "#3F6E5A", "Mac builder": "#C98A3D",
              "Other": "#887358"}
CAUSE_COLORS = {"Test failed": "#A0526D", "Build or test failed": "#9A4C1C", "ci-core": "#887358",
                "No runner or shard cancelled": "#5B7C8D", "Other shard failed": "#E0A04A",
                "Shard failed, no detail": "#B8A58A", "Timed out": "#6E5A8A", "Other": "#D8CBB6",
                "Unknown": "rgba(136,115,88,0.35)"}
FONT = "PebbleRounded, ui-rounded, 'SF Pro Rounded', -apple-system, BlinkMacSystemFont, sans-serif"


def day(when):
    return when.astimezone(timezone.utc).date()


def per_day(rows, key, value=lambda r: 1):
    out = Counter()
    for r in rows:
        if key(r):
            out[day(key(r))] += value(r)
    return out


def pct(values, q):
    values = sorted(v for v in values if v is not None)
    if not values:
        return None
    return values[min(len(values) - 1, max(0, math.ceil(q * len(values)) - 1))]


def fmt_h(h):
    if h is None:
        return "–"
    return f"{h:.1f} h" if h < 48 else f"{h / 24:.1f} d"


def esc(text):
    return html.escape(str(text))


class Page:
    """Collects chart blocks; the first chart carries plotly.js inline (self-contained file)."""

    def __init__(self, m, markers):
        import plotly.graph_objects as go
        import plotly.io as pio
        self.go, self.pio, self.m = go, pio, m
        self.dates = m["days"]
        self.x = [d.isoformat() for d in self.dates]
        lo = datetime.combine(self.dates[0], datetime.min.time(), timezone.utc)
        self.markers = [mk for mk in markers if lo <= flow.ts(mk["at"]) <= m["now"]]
        self.first = True

    def figure(self):
        return self.go.Figure()

    def mark(self, fig):
        """Factory changes, one faint line and hover glyph per day listing that day's changes (no chart text)."""
        if not self.markers:
            return
        by = defaultdict(list)
        for mk in self.markers:
            by[day(flow.ts(mk["at"]))].append(mk)
        at = [datetime.combine(d, datetime.min.time(), timezone.utc) + timedelta(hours=12) for d in by]
        for x in at:
            fig.add_shape(type="line", x0=x, x1=x, yref="paper", y0=0, y1=1, layer="below",
                          line={"color": MARK_LINE, "width": 1, "dash": "dot"})
        # The hover box holds ten lines; the full list is at the end of the page.
        text = ["<br>".join([f"{flow.ts(mk['at']):%b %-d %H:%M} · {esc(mk['label'])}" + (f" (#{mk['pr']})" if mk.get("pr")
                             else "") for mk in rows[:10]] + ([f"and {len(rows) - 10} more"] if len(rows) > 10 else []))
                for rows in by.values()]
        fig.add_scatter(x=at, y=[1] * len(at), yaxis="y9", mode="markers", text=text, showlegend=False,
                        marker={"symbol": "triangle-down", "size": 9, "color": MARK}, cliponaxis=False,
                        hovertemplate="%{text}<extra>Factory changes</extra>")
        fig.update_layout(yaxis9={"overlaying": "y", "range": [0, 1.02], "visible": False, "fixedrange": True})

    def partial(self, fig):
        """Today is not over: shade it so a short bar doesn't read as improvement."""
        today = datetime.combine(self.dates[-1], datetime.min.time(), timezone.utc)
        fig.add_vrect(x0=today - timedelta(hours=12), x1=today + timedelta(hours=12), layer="below", line_width=0,
                      fillcolor="rgba(136,115,88,0.12)", annotation_text="today so far", annotation_position="top left",
                      annotation_font={"size": 10})

    def chart(self, fig, height=300, markers=True, legend=True, daily=True):
        if markers:
            self.mark(fig)
        if markers and daily:
            self.partial(fig)
        fig.update_layout(
            height=height, margin={"l": 44, "r": 16, "t": 28 if legend else 8, "b": 28},
            paper_bgcolor="rgba(0,0,0,0)", plot_bgcolor="rgba(0,0,0,0)", barmode=fig.layout.barmode or "stack",
            bargap=0.25, font={"family": FONT, "size": 12, "color": THEME["light"]["muted"]},
            showlegend=legend, legend={"orientation": "h", "x": 0, "y": 1.02, "yanchor": "bottom", "font": {"size": 11},
                                       "bgcolor": "rgba(0,0,0,0)"},
            hoverlabel={"bgcolor": THEME["light"]["raised"], "bordercolor": THEME["light"]["line"],
                        "font": {"family": FONT, "color": THEME["light"]["text"]}},
            xaxis={"showgrid": False, "zeroline": False, "linecolor": THEME["light"]["line"], "ticks": ""},
            yaxis={"gridcolor": THEME["light"]["line"], "zeroline": False, "rangemode": "tozero"})
        if (fig.layout.to_plotly_json().get("yaxis2") or {}).get("overlaying"):
            fig.update_layout(yaxis2={"showgrid": False, "zeroline": False, "rangemode": "tozero"})
        out = self.pio.to_html(fig, include_plotlyjs=self.first, full_html=False,
                               config={"displaylogo": False, "displayModeBar": False, "responsive": True})
        self.first = False
        return out


def sparkline(values, color="var(--accent)"):
    values = [v if v is not None else 0 for v in values]
    if not values or max(values) == min(values) == 0:
        return '<svg class="spark" viewBox="0 0 120 32"></svg>'
    lo, hi = min(values), max(values)
    pts = " ".join(f"{120 * i / max(1, len(values) - 1):.1f},{30 - 28 * (v - lo) / ((hi - lo) or 1):.1f}"
                   for i, v in enumerate(values))
    return (f'<svg class="spark" viewBox="0 0 120 32" preserveAspectRatio="none"><polyline points="{pts}" '
            f'fill="none" stroke="{color}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/></svg>')


def delta(now_value, before, lower_is_better=True, unit=""):
    if now_value is None or not before:
        return '<span class="delta">no earlier week to compare</span>'
    change = (now_value - before) / before
    better = (change < 0) == lower_is_better
    arrow = "↓" if change < 0 else "↑" if change > 0 else "→"
    tone = "flat" if abs(change) < 0.05 else "good" if better else "bad"
    return f'<span class="delta {tone}">{arrow} {abs(change):.0%} vs week before{unit}</span>'


def tile(value, label, foot, spark=""):
    return (f'<div class="tile"><div class="label">{esc(label)}</div><div class="value">{esc(value)}</div>'
            f"{spark}<div class=\"foot\">{foot}</div></div>")


def window(now, days=7, back=0):
    """The `days` complete UTC days before today, `back` windows earlier: one definition for tiles and charts."""
    end = datetime.combine(now.date(), datetime.min.time(), timezone.utc) - timedelta(days=days * back)
    return end - timedelta(days=days), end


def tiles(m):
    now, dates = m["now"], m["days"]
    (a, b), (pa, pb) = window(now), window(now, back=1)
    incidents, actions, shipped = m["incidents"], m["actions"], m["shipped"]
    def within(rows, key, lo, hi):
        return [r for r in rows if lo <= key(r) < hi]
    inc, inc_prior = within(incidents, lambda i: i["start"], a, b), within(incidents, lambda i: i["start"], pa, pb)
    full = pa >= m["counted_from"]
    ships = within(shipped, lambda r: r["merged"], a, b)
    ships_prior = within(shipped, lambda r: r["merged"], pa, pb)
    complete = [d for d in dates if d < b.date()][-14:]
    daily = per_day(incidents, lambda i: i["start"])
    sdaily = per_day(shipped, lambda r: r["merged"])
    leads = defaultdict(list)
    for r in shipped:
        leads[day(r["merged"])].append(r["lead_h"])
    med = statistics.median([r["lead_h"] for r in ships]) if ships else None
    med_prior = statistics.median([r["lead_h"] for r in ships_prior]) if ships_prior else None
    upload = [flow.hours(r["merged"], r["testflight"]) for r in ships if r["testflight"]]
    # A zero is only green with complete reads, no aging stall and something shipped.
    reasons = [why for why, bad in (("reads missing", m["missing"]), ("aging stalls", m["stalls"]),
                                    ("nothing shipped", not ships)) if bad]
    status = ('<span class="delta bad">not green: ' + ", ".join(reasons) + "</span>") if reasons and not inc else (
        '<span class="goal">goal 0</span>')
    unknown = within([r for r in actions if r["cls"] == "unknown"], lambda r: r["at"], a, b)
    owner = within([r for r in actions if r["cls"] in ("owner", "relay")], lambda r: r["at"], a, b)
    out = [
        tile(len(inc), "Recovery incidents, 7 days",
             (delta(len(inc), len(inc_prior)) if full else '<span class="delta">counting since Dec 14</span>') + status,
             sparkline([daily.get(d, 0) for d in complete])),
        tile(len(unknown), "Actions to check", '<span class="delta">no evidence either way, 7 days</span>'),
        tile(len(owner), "Owner input, 7 days", f'<span class="delta">{sum(1 for r in owner if r["cls"] == "relay")} '
             f'relayed</span><span class="goal"><a href="{REPO_URL}/issues?q=is%3Aopen+label%3Aneeds%3Adecision">open '
             f'asks</a></span>'),
        tile(f"{len(ships) / 7:.1f}", "Ideas shipped per day", delta(len(ships), len(ships_prior), lower_is_better=False),
             sparkline([sdaily.get(d, 0) for d in complete])),
        tile(fmt_h(med), "Median filed → merged", (delta(med, med_prior) if med else "") +
             f'<span class="goal">merge → TestFlight {fmt_h(statistics.median(upload)) if upload else "–"}</span>',
             sparkline([statistics.median(leads[d]) if leads.get(d) else None for d in complete])),
    ]
    return '<div class="tiles">' + "".join(out) + "</div>"


def band(title, note=""):
    return f'<h2 class="band">{esc(title)}</h2>' + (f'<p class="note">{esc(note)}</p>' if note else "")


def block(title, body, wide=False):
    return f'<figure class="{"wide" if wide else ""}"><figcaption>{esc(title)}</figcaption>{body}</figure>'


def grid(*blocks):
    return '<div class="grid">' + "".join(blocks) + "</div>"


def interventions(p):
    m, x, dates = p.m, p.x, p.dates
    counted = m["counted_from"].date()
    blank = lambda d, v: v if d >= counted else None
    fig = p.figure()
    for cause in CAUSE_ORDER:
        c = per_day([i for i in m["incidents"] if i["cause"] == cause], lambda i: i["start"])
        fig.add_bar(x=x, y=[blank(d, c.get(d, 0)) for d in dates], name=cause, marker_color=INCIDENT_COLORS[cause])
    total = per_day(m["incidents"], lambda i: i["start"])
    ships = per_day(m["shipped"], lambda r: r["merged"])
    roll = lambda c, d: sum(c.get(d - timedelta(days=i), 0) for i in range(1, 8))
    fig.add_scatter(x=x, y=[roll(total, d) / roll(ships, d) if roll(ships, d) and d - timedelta(days=7) >= counted
                            else None for d in dates], name="Per shipped idea (previous 7 days)", yaxis="y2",
                    mode="lines", line={"color": THEME["light"]["accent"], "width": 2.5}, meta="accent")
    fig.update_layout(yaxis2={"overlaying": "y", "side": "right", "tickformat": ".2f"})
    rows = "".join(
        f'<li><span class="dot" style="background:{INCIDENT_COLORS[i["cause"]]}"></span><time>{i["start"]:%b %-d %H:%M}'
        f'</time><span>{esc(i["cause"])} · {len(i["actions"])} action{"s" if len(i["actions"]) > 1 else ""} · '
        f'{"recovered " + format(i["recovered"], "%b %-d %H:%M") if i["recovered"] else "open"}</span>'
        f'<a href="{esc(i["actions"][0]["url"])}">{esc("#" + str(i["key"]) if isinstance(i["key"], int) else "run")}</a></li>'
        for i in reversed(m["incidents"][-12:]))
    classes = p.figure()
    for cls, label in flow.CLASSES.items():
        c = per_day([r for r in m["actions"] if r["cls"] == cls], lambda r: r["at"])
        classes.add_bar(x=x, y=[blank(d, c.get(d, 0)) for d in dates], name=label, marker_color=CLASS_COLORS[cls])
    log = "".join(
        f'<li><span class="dot" style="background:{CLASS_COLORS[r["cls"]]}"></span><time>{r["at"]:%b %-d %H:%M}</time>'
        f'<span>{esc(r["what"])} <em>{esc(flow.CLASSES[r["cls"]].lower())}</em></span>'
        f'<a href="{esc(r["url"])}">{esc("#" + str(r["n"]) if r["n"] else "run")}</a></li>'
        for r in reversed([r for r in m["actions"] if r["cls"] != "automation"][-16:]))
    return (band("Recovery incidents", "One incident per item and failure, from the first manual action until a green "
                 "round, merge or close. Owner answers are input, not incidents.")
            + grid(block("Incidents per day by cause", p.chart(fig, 320), wide=True),
                   block("Latest incidents", f'<ul class="recent">{rows}</ul>', wide=True),
                   block("Every action as the owner's login, by class", p.chart(classes, 260), wide=True),
                   block("Latest actions", f'<details><summary>Show the action log</summary><ul class="recent">{log}'
                         "</ul></details>", wide=True)))


def throughput(p):
    m, x, dates = p.m, p.x, p.dates
    ships = per_day(m["shipped"], lambda r: r["merged"])
    factory = per_day(m["factory_prs"], lambda r: r["merged"])
    fig = p.figure()
    fig.add_bar(x=x, y=[ships.get(d, 0) for d in dates], name="Ideas shipped", marker_color=SERIES[0])
    fig.add_bar(x=x, y=[factory.get(d, 0) for d in dates], name="Off-factory PRs", marker_color="rgba(136,115,88,0.45)")
    fig.update_layout(barmode="group")
    filed = per_day(m["ideas"], lambda r: r["filed"])
    cum = lambda c: [sum(c.get(d2, 0) for d2 in dates if d2 <= d) for d in dates]
    flow_fig = p.figure()
    flow_fig.add_scatter(x=x, y=cum(filed), name="Filed", mode="lines", line={"color": SERIES[1], "width": 2.5})
    flow_fig.add_scatter(x=x, y=cum(ships), name="Shipped", mode="lines", line={"color": SERIES[0], "width": 2.5},
                         fill="tonexty", fillcolor="rgba(91,124,141,0.12)")
    return band("Throughput") + grid(block("Shipped per day", p.chart(fig)),
                                     block("Ideas filed and shipped, running total", p.chart(flow_fig)))


def lead_time(p):
    m, x, dates = p.m, p.x, p.dates
    window = lambda d: [r for r in m["shipped"] if d - timedelta(days=2) <= day(r["merged"]) <= d]
    fig = p.figure()
    fig.add_scatter(x=x, y=[pct([r["lead_h"] for r in window(d)], .5) for d in dates], name="Median",
                    mode="lines+markers", line={"color": SERIES[0], "width": 2.5})
    fig.add_scatter(x=x, y=[pct([r["lead_h"] for r in window(d)], .9) for d in dates], name="Slowest tenth",
                    mode="lines", line={"color": SERIES[0], "width": 1.5, "dash": "dot"})
    stages = [("Filed → planned", "filed", "planned"), ("Planned → build", "planned", "build_started"),
              ("Build → PR", "build_started", "pr_opened"), ("PR → merged", "pr_opened", "merged"),
              ("Merged → TestFlight", "merged", "testflight")]
    per = p.figure()
    for (name, a, b), color in zip(stages, SERIES[1:]):
        per.add_scatter(x=x, y=[pct([flow.hours(r[a], r[b]) for r in window(d)], .5) for d in dates], name=name,
                        mode="lines", line={"color": color, "width": 2})
    return band("Lead time", "Hours per shipped idea, 3-day window by merge day.") + grid(
        block("Filed to merged", p.chart(fig)), block("Median per stage", p.chart(per)))


def time_goes(p):
    m, x, dates = p.m, p.x, p.dates
    ships = per_day(m["shipped"], lambda r: r["merged"])
    totals = defaultdict(lambda: defaultdict(float))
    for r in m["shipped"]:
        for a, b, seg in m["segments"][r["n"]]:
            totals[day(r["merged"])][seg] += (b - a).total_seconds() / 3600
    fig = p.figure()
    for seg in flow.SEGMENTS:
        fig.add_bar(x=x, y=[round(totals[d][seg] / max(1, ships.get(d, 0)), 2) for d in dates], name=seg,
                    marker_color=SEGMENT_COLORS[seg])
    since = m["now"] - timedelta(days=14)
    active = [r for r in m["ideas"] if (r["merged"] or m["now"]) >= since and r["stage"] != "Shelved"]
    # Open ideas first, then the newest shipped, at most 60 rows.
    rows = sorted(active, key=lambda r: (not r["open"], -r["filed"].timestamp()))[:60]
    gantt = p.figure()
    shown = set()
    for r in rows:
        label = f"#{r['n']} {r['title'][:34]}"
        for a, b, seg in m["segments"][r["n"]]:
            if b < since or b - a < timedelta(minutes=1):  # A pixel is about 20 minutes here.
                continue
            a = max(a, since)
            gantt.add_bar(y=[label], x=[(b - a).total_seconds() * 1000], base=[a.isoformat()], orientation="h",
                          marker_color=SEGMENT_COLORS[seg], name=seg, legendgroup=seg, showlegend=seg not in shown,
                          hovertemplate=f"{esc(label)}<br>{seg}: {fmt_h((b - a).total_seconds() / 3600)}<extra></extra>")
            shown.add(seg)
    gantt.update_layout(barmode="overlay", xaxis={"type": "date"}, yaxis={"autorange": "reversed", "tickfont": {"size": 10}})
    timeline = p.chart(gantt, max(420, 15 * len(rows) + 80), daily=False)
    return band("Where time goes", "Filing to merge. Each moment counts once, for the first active segment: "
                + " › ".join(flow.SEGMENTS) + ". Upload to TestFlight is in Lead time.") + grid(
        block("Average hours per shipped idea, by merge day", p.chart(fig, 340), wide=True),
        block(f"Ideas active in the last 14 days ({len(rows)} of {len(active)}, open first)",
              f"<details><summary>Show the timeline</summary>{timeline}</details>", wide=True))


def sankey(p):
    links = Counter()
    for r in p.m["ideas"]:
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
    tone = {"Merged": SERIES[3], "Shelved": SERIES[5], "2+ red rounds": SERIES[0], "1 red round": SERIES[2],
            "Green first time": SERIES[7], "Design": SERIES[2]}
    fig = p.go.Figure(p.go.Sankey(
        node={"label": names, "pad": 18, "thickness": 14, "line": {"width": 0},
              "color": [tone.get(n, SERIES[1]) for n in names]},
        link={"source": [names.index(a) for a, _ in links], "target": [names.index(b) for _, b in links],
              "value": list(links.values()), "color": "rgba(136,115,88,0.22)"}))
    return band("Flow", "Every idea since the start, left to right.") + grid(
        block("Idea flow", "<details><summary>Show the flow</summary>"
              + p.chart(fig, 380, markers=False, legend=False) + "</details>", wide=True))


def ci_health(p):
    m, x, dates = p.m, p.x, p.dates
    fig = p.figure()
    for cat in sorted({r["category"] for r in m["mac"]}, key=lambda c: list(MAC_COLORS).index(c)):
        color = MAC_COLORS[cat]
        c = per_day([r for r in m["mac"] if r["category"] == cat], lambda r: r["at"], lambda r: r["minutes"])
        fig.add_bar(x=x, y=[round(c.get(d, 0)) for d in dates], name=cat, marker_color=color)
    waits = defaultdict(list)
    for r in m["mac"]:
        if r["wait"] is not None:
            waits[day(r["at"])].append(r["wait"])
    starved, jobs = per_day([r for r in m["mac"] if r["starved"]], lambda r: r["at"]), per_day(m["mac"], lambda r: r["at"])
    queue = p.figure()
    queue.add_bar(x=x, y=[100 * starved.get(d, 0) / jobs[d] if jobs.get(d) else None for d in dates],
                  name="No runner (% of Mac jobs)", yaxis="y2", marker_color="rgba(154,76,28,0.28)")
    queue.add_scatter(x=x, y=[pct(waits[d], .5) for d in dates], name="Wait, median (min)", mode="lines+markers",
                      line={"color": SERIES[1], "width": 2.5})
    queue.add_scatter(x=x, y=[pct(waits[d], .9) for d in dates], name="Wait, slowest tenth (min)", mode="lines",
                      line={"color": SERIES[1], "width": 1.5, "dash": "dot"})
    queue.update_layout(yaxis2={"overlaying": "y", "side": "right", "ticksuffix": "%", "tickformat": ".0f"})
    red = p.figure()
    for cause in sorted({c for _, c in m["red"]}, key=lambda c: list(CAUSE_COLORS).index(c)):
        color = CAUSE_COLORS[cause]
        c = per_day([r for r in m["red"] if r[1] == cause], lambda r: r[0])
        red.add_bar(x=x, y=[c.get(d, 0) for d in dates], name=cause, marker_color=color)
    allr = per_day(m["rounds"], lambda r: r[1])
    redr = per_day([r for r in m["rounds"] if r[2] == "red"], lambda r: r[1])
    red.add_scatter(x=x, y=[100 * redr.get(d, 0) / allr[d] if allr.get(d) else None for d in dates],
                    name="Red share", yaxis="y2", mode="lines", line={"color": THEME["light"]["accent"], "width": 2.5}, meta="accent")
    red.update_layout(yaxis2={"overlaying": "y", "side": "right", "range": [0, 100], "ticksuffix": "%"})
    return band("CI health", "Mac jobs on xcode and macos runners; causes from check-run annotations.") + grid(
        block("Mac minutes per day", p.chart(fig)), block("Mac queue", p.chart(queue)),
        block("Red PR rounds by cause", p.chart(red), wide=True))


def owner_load(p):
    m, x, dates = p.m, p.x, p.dates
    asks = per_day(m["asks"], lambda s: s[1])
    waited = defaultdict(list)
    for _, a, b, open_ in m["asks"]:
        if not open_:
            waited[day(b)].append((b - a).total_seconds() / 3600)
    fig = p.figure()
    fig.add_bar(x=x, y=[asks.get(d, 0) for d in dates], name="Asks opened", marker_color=SERIES[4])
    fig.add_scatter(x=x, y=[pct(waited[d], .5) for d in dates], name="Median hours to answer", yaxis="y2",
                    mode="lines+markers", line={"color": THEME["light"]["accent"], "width": 2.5}, meta="accent")
    fig.update_layout(yaxis2={"overlaying": "y", "side": "right", "tickformat": ".1f", "ticksuffix": " h"})
    return band("Owner load", "Asks the factory put to the owner (needs:decision) and how long they waited.") + grid(
        block("Asks per day", p.chart(fig), wide=True))


CSS = """
@font-face{font-family:PebbleRounded;src:local('SF Pro Rounded'),local('.SF NS Rounded'),
url('file:///System/Library/Fonts/SFNSRounded.ttf'),url('/rounded.ttf')}
:root{--bg:%(bg)s;--band:%(band)s;--raised:%(raised)s;--text:%(text)s;--muted:%(muted)s;--line:%(line)s;
--accent:%(accent)s;--good:%(good)s;--bad:%(bad)s;color-scheme:light dark}
@media (prefers-color-scheme:dark){:root{--bg:%(dbg)s;--band:%(dband)s;--raised:%(draised)s;--text:%(dtext)s;
--muted:%(dmuted)s;--line:%(dline)s;--accent:%(daccent)s;--good:%(dgood)s;--bad:%(dbad)s}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--text);font:15px/1.45 %(font)s}
header,main,footer{max-width:1180px;margin:0 auto;padding:0 32px}
header{padding-top:40px;padding-bottom:8px}
h1{font-size:34px;line-height:41px;margin:0;font-weight:700}
.updated{color:var(--muted);margin:4px 0 0}
.tiles{display:grid;grid-template-columns:repeat(5,1fr);gap:16px;margin:24px 0 8px}
.tile{background:var(--band);border-radius:22px;padding:20px 20px 16px}
.tile .label{color:var(--muted);font-size:13px;font-weight:600}
.tile .value{font-size:44px;line-height:52px;font-weight:700;color:var(--accent);font-variant-numeric:tabular-nums}
.spark{display:block;width:100%%;height:32px;margin:4px 0 8px}
.delta{display:block;font-size:13px;color:var(--muted)}.delta.good{color:var(--good)}.delta.bad{color:var(--bad)}
.goal{display:block;font-size:13px;color:var(--muted)}
.band{margin:48px calc(50%% - 50vw) 8px;padding:12px calc(50vw - 50%% + 32px);background:var(--band);font-size:13px;letter-spacing:.06em;
text-transform:uppercase;color:var(--muted);font-weight:700}
.note{color:var(--muted);margin:0 0 16px;font-size:14px}
.grid{display:grid;grid-template-columns:1fr 1fr;gap:24px 32px}
figure{margin:0;min-width:0}figure.wide{grid-column:1/-1}
figcaption{font-weight:600;font-size:15px;margin:0 0 4px}
.recent{list-style:none;margin:0;padding:0;columns:2;column-gap:32px}
.recent li{display:flex;gap:12px;align-items:baseline;padding:6px 0;border-bottom:1px solid var(--line);
break-inside:avoid}
.recent time{color:var(--muted);font-size:13px;min-width:92px;font-variant-numeric:tabular-nums}
.recent span:not(.dot){flex:1}.recent a{color:var(--accent);text-decoration:none;font-weight:600}
.dot{width:10px;height:10px;border-radius:50%%;flex:none;align-self:center}
footer{color:var(--muted);font-size:13px;padding-top:24px;padding-bottom:48px}
details summary{cursor:pointer;font-weight:600;color:var(--accent);margin:4px 0 8px}
.recent em{font-style:normal;color:var(--muted);font-size:13px}.tile a{color:var(--accent)}
@media (max-width:980px){.tiles{grid-template-columns:repeat(2,1fr)}.grid{grid-template-columns:1fr}.recent{columns:1}}
"""

# Plotly draws with fixed colors; follow the system appearance by relaying the theme on load and on change.
SCRIPT = """
<script>
(function(){
  const T = %s;
  function apply(){
    const t = matchMedia('(prefers-color-scheme: dark)').matches ? T.dark : T.light;
    document.querySelectorAll('.js-plotly-plot').forEach(function(g){
      const u = {'font.color': t.muted, 'hoverlabel.bgcolor': t.raised, 'hoverlabel.bordercolor': t.line,
                 'hoverlabel.font.color': t.text, 'xaxis.linecolor': t.line, 'yaxis.gridcolor': t.line};
      Plotly.relayout(g, u);
      g.data.forEach(function(tr, i){
        if (tr.meta === 'accent') Plotly.restyle(g, {'line.color': t.accent}, [i]);
        if (tr.type === 'sankey') Plotly.restyle(g, {'link.color': t.link}, [i]);
      });
    });
  }
  window.addEventListener('load', apply);
  document.querySelectorAll('details').forEach(function(d){
    d.addEventListener('toggle', function(){ d.querySelectorAll('.js-plotly-plot').forEach(function(g){
      Plotly.Plots.resize(g); }); });
  });
  matchMedia('(prefers-color-scheme: dark)').addEventListener('change', apply);
  document.querySelectorAll('.updated time').forEach(function(t){
    t.textContent = new Date(t.dateTime).toLocaleString('en-US', {month: 'short', day: 'numeric', hour: 'numeric',
      minute: '2-digit', timeZoneName: 'short'});
  });
})();
</script>
"""

# Only the local server adds this, so the file on disk never shows a button that can't work.
REFRESH = """
<style>
.refresh{float:right;display:flex;align-items:center;gap:12px;max-width:60%%;color:var(--muted);font-size:14px}
.refresh button{font:inherit;font-weight:600;min-height:44px;padding:0 20px;border:0;border-radius:22px;flex:none;
background:var(--accent);color:var(--bg);cursor:pointer}
.refresh button:disabled{opacity:.6;cursor:default}
.refresh button:focus-visible{outline:3px solid var(--text);outline-offset:2px}
.refresh .bad{color:var(--bad);font-weight:600}
@media (max-width:980px){.refresh{float:none;max-width:none;margin-bottom:16px}}
</style>
<div class="refresh"><span role="status"></span><span aria-hidden="true"></span><button type="button">Refresh</button></div>
<script>
(function(){
  const token = %s, page = %s;
  const button = document.querySelector('.refresh button');
  const [note, clock] = document.querySelectorAll('.refresh span');
  let timer = 0;
  function say(text, bad){
    if (note.textContent !== text) note.textContent = text;
    note.className = bad ? 'bad' : ''; clock.textContent = '';
  }
  function busy(on){ button.disabled = on; button.textContent = on ? 'Refreshing…' : 'Refresh'; }
  function lost(){ busy(false); say('The dashboard server is not running; start it and try again.', true); }
  function show(s){
    clearTimeout(timer);
    busy(s.running);
    if (s.running) { say('Reading GitHub'); clock.textContent = s.seconds + ' s'; timer = setTimeout(check, 1000); }
    else if (s.page !== page) location.reload();
    else if (s.error) say('Refresh failed: ' + s.error, true);
    else say(s.took === null ? '' : 'Last refresh took ' + s.took + ' s');
  }
  function status(){ return fetch('/status').then(function(r){ return r.json(); }); }
  function check(){ status().then(show).catch(lost); }
  function start(){
    busy(true); say('Reading GitHub');
    fetch('/refresh', {method: 'POST', headers: {'X-Refresh-Token': token}}).then(function(r){
      if (r.ok) return r.json().then(show);
      busy(false); say('The dashboard server restarted; reload this page.', true);
    }).catch(lost);
  }
  // Opening or coming back to old data refreshes it.
  function open(){
    if (!document.hidden) status().then(function(s){ if (s.stale && !s.running) start(); else show(s); }).catch(lost);
  }
  button.addEventListener('click', start);
  document.addEventListener('visibilitychange', open);
  open();
})();
</script>
"""
IDEA = "<!-- one idea -->"
EMPTY = (f"<!doctype html><html><head><meta charset='utf-8'><title>Factory health</title><style>"
         f"{CSS % ({**THEME['light'], 'font': FONT} | {'d' + k: v for k, v in THEME['dark'].items()})}</style></head><body>"
         "<header><h1>Factory health</h1><p class='updated'>No data read yet.</p></header></body></html>")


def with_refresh(page, token, version, ideas=False):
    """The page as the local server shows it; `version` tells the script when a newer page is ready."""
    if ideas:
        section = f"<style>{flow_idea.CSS}</style>" + flow_idea.SECTION.replace("%s", json.dumps(token), 1)
        page = page.replace(IDEA, section, 1)
    return page.replace("<header>", "<header>" + REFRESH % (json.dumps(token), json.dumps(version)), 1)


def render(m, markers):
    p = Page(m, markers)
    # First on the page, so it carries the Plotly script.
    front = flow_front.html(p) + IDEA + flow_credits.html(p)
    sections = [interventions(p), throughput(p), lead_time(p), time_goes(p), sankey(p), ci_health(p), owner_load(p)]
    light, dark = THEME["light"], THEME["dark"]
    css = CSS % ({**light, "font": FONT} | {"d" + k: v for k, v in dark.items()})
    changes = "".join(f"<li>{flow.ts(mk['at']):%b %-d %H:%M} · {esc(mk['label'])}"
                      + (f" (#{int(mk['pr'])})" if mk.get("pr") else "") + "</li>" for mk in p.markers)
    return (
        "<!doctype html><html><head><meta charset='utf-8'><meta name='viewport' content='width=device-width'>"
        f"<title>Factory health</title><style>{css}{flow_front.CSS}{flow_credits.CSS}</style></head><body>"
        f"<header><h1>Factory health</h1><p class='updated'>Data read <time datetime='{m['now']:%Y-%m-%dT%H:%M:%SZ}'>"
        f"{m['now']:%b %-d, %H:%M} UTC</time></p></header><main>"
        + front + "<details class='all'><summary>All charts</summary><p class='note'>Last 7 complete UTC days · ▾ marks "
        "factory changes (hover it)</p>" + tiles(m) + "".join(sections)
        + "<footer><details><summary>How these are counted</summary><p>Definitions live in scripts/factory/flow.py. "
        "Lead time runs from filing to merge. A round is a PR CI attempt that ended green or red. Mac minutes count "
        "jobs on xcode and macos runners. Interventions count from Dec 14, when one controller replaced workflows "
        "that started each other as the owner.</p><p>Factory changes:</p><ul>" + changes
        + "</ul></details></footer></details></main>" + flow_front.SCRIPT + SCRIPT % json.dumps(THEME) + "</body></html>")
