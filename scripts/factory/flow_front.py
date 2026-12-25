"""First screen of the local dashboard: what ships, where the time goes, what is happening now. The rest is under "All
charts". `answers` holds the numbers, `html` draws them with `flow_page.Page`.

Shipped = the merge of the last PR for an idea. Days are the reader's local days. Rolling windows end when the data was
read, so the last number is never half a day."""

from datetime import timedelta
import html as text

# Plain groups over `flow.SEGMENTS`, in stacking order.
GROUPS = {"Planning and design": ("Planning", "Design"),
          "Waiting in line": ("Blocked", "On hold", "Seat wait", "Gate wait", "Merge queue"),
          "Building and fixing": ("Copilot coding", "Fix rounds", "Other"),
          "Waiting for a Mac": ("Mac wait",),
          "Tests running": ("CI running",),
          "Waiting for you": ("Owner wait",)}
COLORS = dict(zip(GROUPS, ("#E0A04A", "#8A74AB", "#5B8CA3", "#A8693A", "#5E9479", "#C06A86")))
LINE = {"Blocked by another idea": ("Blocked",), "On hold": ("On hold",), "Waiting for a slot": ("Seat wait",),
        "Waiting to test or merge": ("Gate wait", "Merge queue")}
DAY, WEEK = timedelta(days=1), timedelta(days=7)
BARS, LIMIT = 10, 8


def esc(value):
    return text.escape(str(value))


def merged(m, start, end):
    return [r for r in m["shipped"] if start < r["merged"] <= end]


def spent(m, rows, groups=GROUPS):
    """Average hours per idea by group."""
    of, out = {seg: group for group, segs in groups.items() for seg in segs}, dict.fromkeys(groups, 0.0)
    for r in rows:
        for a, b, seg in m["segments"][r["n"]]:
            if seg in of:
                out[of[seg]] += (b - a).total_seconds() / 3600 / len(rows)
    return out


def view(m, points, now_window, against):
    """One switch position: bars from `points` [(label, start, end)], the last window's numbers and the one before."""
    now = m["now"]
    current, before = merged(m, now - now_window, now), merged(m, now - 2 * now_window, now - now_window)
    per_day = now_window / DAY
    return {"x": [label for label, _, _ in points],
            "ships": [len(merged(m, a, b)) for _, a, b in points],
            # No average before seven days of data exist.
            "week": [len(merged(m, b - WEEK, b)) / 7 if (b - WEEK).date() >= m["days"][0] else None for _, _, b in points],
            "time": [spent(m, merged(m, a, b)) for _, a, b in points],
            "pace": (len(current) / per_day, len(before) / per_day), "spent": (spent(m, current), spent(m, before)),
            "line": (spent(m, current, LINE), spent(m, before, LINE)),
            "ideas": (len(current), len(before)), "against": against}


def answers(m, tz=None):
    now = m["now"]
    midnight = now.astimezone(tz).replace(hour=0, minute=0, second=0, microsecond=0)
    days = [midnight - timedelta(days=i) for i in range(BARS - 1, -1, -1)]
    hours = [now - timedelta(hours=i) for i in range(48, -1, -1)]
    last, usual = len(merged(m, now - DAY, now)), len(merged(m, now - DAY - WEEK, now - DAY)) / 7
    rescues = [sum(1 for i in m["incidents"] if a < i["start"] <= a + DAY) for a in (now - DAY, now - 2 * DAY)]
    steps = sorted(((r, *s) for r, s in m["steps"] if isinstance(s, tuple)), key=lambda s: s[2])
    # Zero or fewer rescues isn't good news while reads are missing, something is stuck or nothing ships.
    doubts = [why for why, bad in (("something has been stuck for over 4 hours", m["stalls"]),
                                   ("nothing shipped", not last)) if bad]
    return {"last": last, "usual": usual, "rescues": rescues, "steps": steps, "doubts": doubts, "missing": m["missing"],
            "line": sum(s == "line" for _, s in m["steps"]), "hold": sum(s == "hold" for _, s in m["steps"]),
            "days": view(m, [(d.date().isoformat(), d, min(d + DAY, now)) for d in days], WEEK, "the week before"),
            "hours": view(m, [(h.astimezone(tz).strftime("%Y-%m-%dT%H:%M"), h - DAY, h) for h in hours], DAY,
                          "the day before")}


def number(value):
    value = round(value, 1)
    return f"{value:.0f}" if value >= 10 or value == int(value) else f"{value:.1f}"


def headline(a):
    last, usual = a["last"], a["usual"]
    pace = "About the usual pace" if abs(last - usual) < max(1, usual / 10) else "Faster" if last > usual else "Slower"
    out = f"{pace}: {last} idea{'' if last == 1 else 's'} shipped in the last 24 hours, {number(usual)} a day the week before."
    time = a["days"]["spent"][0]
    if any(time.values()):
        group = max(time, key=time.get)
        out += (f" In the last 7 days most time went to {group[0].lower() + group[1:]}: {number(time[group])} of "
                f"{number(sum(time.values()))} hours per idea.")
    return out


def trend(now, before, lower_is_better, tail=""):
    """Arrow and the earlier value; within a tenth is flat."""
    flat = abs(now - before) <= before / 10
    arrow, tone = ("→", "") if flat else ("↑" if now > before else "↓", "good" if (now < before) == lower_is_better else "bad")
    return f'<span class="delta {tone}">{arrow} from {number(before)}{esc(tail)}</span>'


def rescues(a):
    """The one extra number. Never green while `doubts` or missing reads say otherwise."""
    now, before = a["rescues"]
    change = trend(now, before, True, " the day before")
    if a["doubts"] or a["missing"]:
        change = change.replace("delta good", "delta")
        if a["doubts"] and (now == 0 or now < before):
            change += f' <span class="delta bad">but {" and ".join(a["doubts"])}</span>'
    unread = ('<p class="delta bad">Some test runs could not be read, so the numbers here may be too low.</p>'
              if a["missing"] else "")
    return f"<div><p>Manual rescues in the last 24 hours: <b>{now}</b>, goal 0 {change}</p>{unread}</div>"


def lasted(delta):
    minutes = max(0, int(delta.total_seconds() // 60))
    if minutes < 60:
        return f"{minutes} min"
    return f"{minutes // 60} h" if minutes < 48 * 60 else f"{minutes // 1440} days"


def key(v):
    """Legend with numbers; the line row opens to what the wait was for."""
    row = lambda name, dot, now, before: (f'<span class="dot" style="background:{dot}"></span><span>{name}</span>'
                                          f"<b>{number(now)} h</b>{trend(now, before, True)}")
    out = ""
    for group, color in COLORS.items():
        cells = row(group, color, v["spent"][0][group], v["spent"][1][group])
        if group == "Waiting in line":
            parts = "".join(f"<li>{row(g, 'none', v['line'][0][g], v['line'][1][g])}</li>" for g in LINE)
            hint = ", ".join(f"{g.lower()} {number(v['line'][0][g])} h" for g in LINE)
            cells = f'<details><summary title="{esc(hint)}">{cells}</summary><ul>{parts}</ul></details>'
        out += f"<li>{cells}</li>"
    return f'<ul class="key">{out}</ul>'


def charts(p, name, v):
    """Throughput and time for one switch position."""
    accent = {"color": "#643B0D", "width": 2.5}
    ships = p.figure()
    today = name == "days"
    ships.add_bar(x=v["x"], y=v["ships"], marker_color=["#9A4C1C"] * (len(v["x"]) - today) + ["rgba(154,76,28,0.45)"] * today,
                  hovertemplate="%{x}: %{y} shipped<extra></extra>")
    # Today is not over: the average line ends yesterday.
    ships.add_scatter(x=v["x"][:-1] if today else v["x"], y=v["week"][:-1] if today else v["week"], mode="lines", line=accent,
                      meta="accent", hovertemplate="7-day average: %{y:.1f}<extra></extra>")
    time = p.figure()
    for group, color in COLORS.items():
        time.add_bar(x=v["x"], y=[round(t[group], 2) for t in v["time"]], marker_color=color,
                     hovertemplate=f"{group}: %{{y:.1f}} h<extra></extra>")
    axis = {"tickformat": "%b %-d"} if today else {"tickformat": "%-I %p\n%b %-d", "nticks": 6}
    for fig in (ships, time):
        fig.update_xaxes(**axis)
        fig.update_traces(marker_line_width=0, selector={"type": "bar"})
    draw = lambda fig: p.chart(fig, 208, markers=False, legend=False, daily=False)
    pace, before = v["pace"]
    total = [sum(s.values()) for s in v["spent"]]
    period = "last 7 days" if today else "last 24 hours"
    unit, note = (" a day", "Per day, line = 7-day average") if today else ("", "Rolling 24 hours, line = 7-day average")
    return (f'<div class="pair" data-view="{name}"{"" if today else " hidden"}>'
            f'<figure><figcaption>Ideas shipped, {period}</figcaption><p class="big">{number(pace)}{unit} '
            f'{trend(pace, before, False, " " + v["against"])}</p>{draw(ships)}<p class="small">{note}</p></figure>'
            f'<figure><figcaption>Where the time goes, hours per shipped idea, {period}</figcaption>'
            f'<p class="big">{number(total[0])} h {trend(total[0], total[1], True, " h " + v["against"])}</p>'
            f'<div class="split"><div>{draw(time)}</div>{key(v)}</div></figure></div>')


def right_now(a, now):
    """Open ideas at work, longest in their step first, at most LIMIT; the rest as counts."""
    rows = "".join(f'<li><a href="{esc(r["url"])}">#{r["n"]}</a><span class="title">{esc(r["title"])}</span>'
                   f'<span>{esc(step)}</span><b>{lasted(now - since)}</b></li>' for r, step, since in a["steps"][:LIMIT])
    more = [f"{len(a['steps']) - LIMIT} more being worked on"] if len(a["steps"]) > LIMIT else []
    more += [f"{a[k]} {words}" for k, words in (("line", "waiting in line"), ("hold", "on hold")) if a[k]]
    return (f'<h2>Right now <span>{esc(", ".join(more))}</span></h2>'
            f'<ul class="now">{rows or "<li>Nothing is being worked on.</li>"}</ul>')


def html(p):
    a = answers(p.m)
    return (f'<p class="answer">{esc(headline(a))}</p><div class="bar">{rescues(a)}'
            '<div class="switch" role="group" aria-label="Chart period"><button type="button" value="days" '
            'aria-pressed="true">Days</button><button type="button" value="hours" aria-pressed="false">Hours</button></div>'
            f'</div>{charts(p, "days", a["days"])}{charts(p, "hours", a["hours"])}{right_now(a, p.m["now"])}')


CSS = """
.answer{font-size:21px;line-height:28px;font-weight:600;margin:14px 0 10px}
.bar{display:flex;justify-content:space-between;align-items:center}.bar p{margin:0}
.bar .delta,.big .delta,.key .delta{display:inline;font-weight:400}
.switch{display:flex;background:var(--band);border-radius:18px;padding:3px}
.switch button{font:inherit;font-size:14px;border:0;border-radius:15px;min-height:30px;padding:0 16px;background:none;
color:var(--muted);cursor:pointer}
.switch button[aria-pressed=true]{background:var(--accent);color:var(--bg);font-weight:600}
.pair{display:grid;grid-template-columns:5fr 7fr;gap:32px;margin-top:10px}.pair[hidden]{display:none}
.big{font-size:26px;line-height:32px;font-weight:700;color:var(--accent);margin:0}.big .delta{font-size:14px}
.small{color:var(--muted);font-size:12px;margin:0}
.split{display:grid;grid-template-columns:minmax(0,1fr) 284px;gap:12px}
.key,.key ul{list-style:none;margin:8px 0 0;padding:0;font-size:13px}.key ul{margin:0;color:var(--muted)}
.key li:not(:has(details)),.key summary{display:grid;grid-template-columns:10px 1fr auto 74px;gap:8px;align-items:center;
padding:5px 0}.key ul li:not(:has(details)){padding:1px 0}
.key summary{margin:0;color:inherit;font-weight:400}.key summary span:nth-of-type(2)::after{content:' ▸';color:var(--accent)}
.key details[open] summary span:nth-of-type(2)::after{content:' ▾'}
.key .delta{font-size:12px}
main h2{font-size:15px;margin:12px 0 2px}main h2 span{color:var(--muted);font-weight:400;font-size:13px;margin-left:8px}
.now{list-style:none;margin:0;padding:0;font-size:14px}
.now li{display:grid;grid-template-columns:48px minmax(0,1fr) 260px 64px;gap:12px;padding:3px 0;border-top:1px solid var(--line)}
.now a{color:var(--accent);font-weight:600;text-decoration:none}.now b{text-align:right}
.now .title{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.all{margin-top:12px}.all>summary{font-size:15px;margin:0}
@media (max-width:980px){.pair,.split{grid-template-columns:1fr}.now li{grid-template-columns:48px 1fr 64px}
.now li span:nth-of-type(2){grid-column:2}}
"""
SCRIPT = """
<script>
(function(){
  function pick(view){
    document.querySelectorAll('[data-view]').forEach(function(e){ e.hidden = e.dataset.view !== view; });
    document.querySelectorAll('.switch button').forEach(function(b){ b.setAttribute('aria-pressed', b.value === view); });
    document.querySelectorAll('[data-view]:not([hidden]) .js-plotly-plot').forEach(function(g){ Plotly.Plots.resize(g); });
    try { localStorage.setItem('flow-view', view); } catch (e) {}
  }
  document.querySelectorAll('.switch button').forEach(function(b){
    b.addEventListener('click', function(){ pick(b.value); }); });
  window.addEventListener('load', function(){
    let view = null;
    try { view = localStorage.getItem('flow-view'); } catch (e) {}
    if (view === 'hours') pick(view);
  });
})();
</script>
"""
