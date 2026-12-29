"""One idea from filing to merge, for the local dashboard: five chapters next to a typical idea from before the time savers.
Read when the owner picks it, never for all ideas. Same spans as every other chart (`Flow.segments`); a Mac build is split
further by its job steps and saved files. `story` and `typical` hold the numbers, `html` draws them."""

from datetime import timedelta
import html as text

from . import flow, flow_front
from .flow import ts

# Ideas merged in the week before this pull request are "before": since then a Mac build tests far less.
CHANGE, WEEK = 794, timedelta(days=7)
PLAN, LINE, BUILD, MAC, TEST, YOU = flow_front.GROUPS
CHAPTERS = (("Plan", "What to change gets written down, and drawn if a screen changes."),
            ("Wait for its turn", "Other work goes first."),
            ("Build", "Copilot writes the change. On a Mac, it also tries it out."),
            ("Test and fix", "Every new version gets tested, on a Mac with a simulated iPhone."),
            ("Merge", "The change becomes part of the app."))
# Part of the model: (name, color group, kind, chapter, what happens there), in the order an idea takes them.
STEPS = {
    "Plan wait": ("Waiting for a plan", LINE, "wait", 0, "The idea is in line to be planned."),
    "Planning": ("Writing the plan", PLAN, "work", 0, "An AI reads the idea and the app and writes down what to change."),
    "Design": ("Drawing the screens", PLAN, "work", 0, "An AI draws the new screen in a few versions, and one gets picked."),
    "Owner wait": ("Waiting for you", YOU, "wait", 0, "There is a question only you can answer."),
    "Blocked": ("Waiting for another idea", LINE, "wait", 1, "Another idea, or this one's own drawings, must be finished first."),
    "On hold": ("On hold", LINE, "wait", 1, "It was set aside on purpose."),
    "Seat wait": ("Waiting for a slot", LINE, "wait", 1, "The plan is ready, and other ideas are being built first."),
    "Mac wait": ("Waiting for a Mac", MAC, "wait", 2, "Few Macs are free. After 15 minutes without one, the wait starts over."),
    "Setup": ("Setting up the Mac", BUILD, "work", 2, "A fresh Mac loads the code and its tools."),
    "Trial": ("First tests", TEST, "test", 2, "The app's existing tests run once, to check that this Mac works."),
    "Copilot coding": ("Writing the code", BUILD, "work", 2, "Copilot writes the change, or repairs what a test or the review "
                       "found."),
    "Compile": ("Building the app", BUILD, "work", 2, "The code is turned into an app that can run."),
    "Try": ("Trying it out", TEST, "test", 2, "Copilot opens the new screens on a simulated iPhone and looks at them."),
    "Unit": ("Small tests", TEST, "test", 2, "Hundreds of short tests of the app's calculations and saved data."),
    "Round": ("Last test round", TEST, "test", 2, "All tests for these screens run once more, still on this Mac."),
    "Handover": ("Handing it over", BUILD, "work", 2, "The change is searched for private data and sent on."),
    "Quick checks": ("Quick checks", TEST, "test", 3, "Code style, calculations and privacy. No iPhone needed."),
    "Gate wait": ("Waiting to test", LINE, "wait", 3, "Tests hold off while the code is still changing."),
    "iPhone tests": ("iPhone tests", TEST, "test", 3, "The app opens on a simulated iPhone, gets tapped through and photographed."),
    "Review": ("Review", BUILD, "work", 3, "A second AI reads the change and looks for mistakes."),
    "Fix rounds": ("Waiting for a fix", BUILD, "wait", 3, "The last tests failed or got no Mac. Either nobody has started on it, or "
                   "it's being fixed by hand."),
    "Other": ("Between steps", BUILD, "wait", 3, "Nothing was recorded here, so the idea was probably waiting."),
    "Merge queue": ("Merging", LINE, "wait", 4, "A last quick check together with everything else."),
}
KINDS = (("work", "working"), ("test", "testing"), ("wait", "waiting"))
COMMANDS = {"build": "Compile", "look": "Try", "ui": "Try", "unit": "Unit", "lint": "Unit", "round": "Round"}


def hours(a, b):
    return (b - a).total_seconds() / 3600


def at_work(jobs, now):
    """[(job, its steps, start, end, (start, end) of the agent or None)] of the jobs of a Mac build that got a machine."""
    out = []
    for job in jobs:
        if job["runner"] and job["started"]:
            end = ts(job["completed"]) or now
            # A step still running, or on a Mac that was lost, has no end of its own.
            steps = [(name, ts(a), ts(b) or end) for name, a, b in job.get("steps", []) if a]
            agent = [s for s in steps if s[0].startswith("Agent")]
            out.append((job, steps, ts(job["started"]), end, (agent[0][1], agent[-1][2]) if agent else None))
    return out


def build_parts(jobs, log, now):
    """[(start, end, step)] of one Mac build. Without `log` (`flow_fetch.build_log`) its tests count as writing."""
    out = []
    for job, steps, begin, end, agent in at_work(jobs, now):
        if not agent:
            out.append((begin, end, "Handover" if job["name"] == "push" else "Setup"))
            continue
        first, last = agent
        windows = {"Setup": [(begin, first)], "Handover": [(last, end)],
                   "Trial": [(a, b) for name, a, b in steps if "before the agent starts" in name]}
        for name, a, b in log or []:
            if name in COMMANDS:
                windows.setdefault(COMMANDS[name], []).append((max(ts(a), first), min(ts(b), last)))
        out += flow.sweep(windows, begin, end, ("Trial", "Setup", "Handover", "Round", "Try", "Unit", "Compile", "Copilot coding"))
    return out


def builds(f, runs, logs):
    """{run id: [(start, end, step)]} of the Mac builds that got as far as the agent."""
    out = {r["id"]: build_parts(flow.physical(f.jobs.get(r["id"], [])), logs.get(r["id"]), f.now) for r in runs}
    return {rid: parts for rid, parts in out.items() if any(step == "Copilot coding" for _, _, step in parts)}


def unread(f, made, logs):
    """A finished build of `builds`, or an earlier try of it, without saved steps: its tests count as writing."""
    return any(agent and not any(ts(a) < agent[1] and ts(b) > agent[0] for _, a, b in logs.get(rid) or [])
               for rid in made if f.runs[rid]["status"] == "completed"
               for *_, agent in at_work(flow.physical(f.jobs.get(rid, [])), f.now))


def rounds(f, prs):
    """[([(start, end, step)], how it ended)] per test round that asked for a Mac, oldest first."""
    out = []
    for run in (r for p in prs for r in f.ci_runs.get(p, []) if r["event"] == "pull_request"):
        rows = flow.physical(f.jobs.get(run["id"], []))
        for attempt, _, conclusion in flow.attempts_of(f.snap, run):
            macs = [j for j in rows if j["attempt"] == attempt and flow.is_mac(j)]
            windows = {"Mac wait": [], "iPhone tests": []}
            for job in macs:
                f.job_windows(windows, job, "iPhone tests")
            spans_ = flow.merged_spans(s for own in windows.values() for s in own)
            if spans_:
                none = any(not j["runner"] and j["conclusion"] == "cancelled" for j in macs)
                # Not a job stopped only because the other one had failed.
                failed = any(j["runner"] and j["conclusion"] == "failure"
                             and f.snap["annotations"].get(j["id"]) != "Other shard failed" for j in macs)
                out.append((flow.sweep(windows, spans_[0][0], spans_[-1][1], tuple(windows)),
                            "passed" if conclusion == "success" else "stopped" if conclusion == "cancelled" else
                            "running" if conclusion is None else "no Mac" if none and not failed else "failed"))
    return sorted(out, key=lambda r: r[0][0][0])


def story(f, n, logs):
    """One idea: `road` = [(start, end, step, chapter)] in the order it happened, `sums` = hours by (chapter, step)."""
    rec, inside = f.record(n), sorted(p for run in f.builds.get(n, []) for p in build_parts(
        flow.physical(f.jobs.get(run["id"], [])), logs.get(run["id"]), f.now))
    road = []
    for a, b, part in f.segments(n, parts=True):
        for c, d, step in inside if part == "Mac build" else []:
            c, d = max(a, c), min(b, d)  # Each moment once, also when two builds ran at a time.
            if c < d:
                road += [(a, c, "Copilot coding")] * (a < c) + [(c, d, step)]
                a = d
        if a < b:
            road.append((a, b, "Copilot coding" if part == "Mac build" else part))
    # Building ends with Copilot's first finished session, or when the change arrives ready as a pull request.
    built = min(((not flow.built_idea(f.items[p].get("head")) and flow.first(f.events.get(p, []), "copilot_work_finished"))
                 or ts(f.items[p]["created"]) for p in rec["prs"]), default=None)
    sums, told, made = {}, [], builds(f, f.builds.get(n, []), logs)
    for a, b, step in flow.joined(road):
        chapter = STEPS[step][3]
        if built and a >= built:
            chapter = max(chapter, 3)
        elif step in ("Other", "Quick checks", "Review"):
            chapter = 2
        sums[chapter, step] = sums.get((chapter, step), 0) + hours(a, b)
        told.append((a, b, step, chapter))
    told = told or [(rec["filed"], rec["filed"], "Plan wait", 0)]  # Filed after the data was read.
    return {"n": n, "title": rec["title"], "url": rec["url"], "open": rec["open"], "start": told[0][0], "end": told[-1][1],
            "road": told, "sums": sums, "builds": list(made.values()), "rounds": rounds(f, rec["prs"]),
            "building": any(f.runs[rid]["status"] != "completed" for rid in made),
            "unread": unread(f, made, logs), "mac": (f.mac_minutes(n), sum(map(f.mac_minutes, rec["prs"]))),
            "by_hand": any(f.kind(p) == "Off-factory PR" for p in rec["prs"])}


def mean(rows):
    """Average hours by key over dicts."""
    return {key: sum(r.get(key, 0) for r in rows) / len(rows) for key in {k for r in rows for k in r}}


def lengths(parts):
    out = {}
    for a, b, step in parts:
        out[step] = out.get(step, 0) + hours(a, b)
    return out


def before(f):
    """End of "before": the merge of CHANGE, or now while it is open."""
    return min(ts(f.items.get(CHANGE, {}).get("merged")) or f.now, f.now)


def old_builds(f):
    """Mac builds from before CHANGE, replays included."""
    return [r for r in f.runs.values() if r["path"] == flow.BUILDER and r["status"] == "completed"
            and ts(r["created"]) < before(f)]


def typical(f, logs):
    """Average of the middle half, by total time, of the ideas merged in the week before CHANGE. The Mac builder's ideas
    stay out: its builds are averaged on their own."""
    end = before(f)
    rows = sorted((r for r in map(f.record, (n for n, i in f.items.items() if i["idea"] and not flow.canary(i)
                                             and not f.builds.get(n) and ts(i["created"]) < end))
                   if r["merged"] and end - WEEK <= r["merged"] < end), key=lambda r: r["lead_h"])
    middle = [story(f, r["n"], {}) for r in rows[len(rows) // 4:len(rows) - len(rows) // 4]]
    if not middle:
        return None
    all_rounds = [lengths(parts) for s in middle for parts, _ in s["rounds"]]
    old = builds(f, old_builds(f), logs)
    macs = [lengths(parts) for parts in old.values()]
    return {"sums": mean([s["sums"] for s in middle]), "count": len(rows), "from": end - WEEK, "to": end,
            "rounds": (len(all_rounds) / len(middle), mean(all_rounds)) if all_rounds else None,
            "builds": mean(macs) if macs else None, "mac_count": len(macs), "unread": unread(f, old, logs)}


# Drawing.

def esc(value):
    return text.escape(str(value))


def lasted(h):
    minutes = round(h * 60)
    if minutes < 60:
        return f"{minutes} min"
    return f"{round(h)}h" if minutes >= 600 else f"{minutes // 60}h {minutes % 60}min" if minutes % 60 else f"{minutes // 60}h"


def css(step):
    return ("wait " if STEPS[step][2] == "wait" else "") + "g" + str(list(flow_front.GROUPS).index(STEPS[step][1]))


def bar(parts, scale, named=0):
    """`parts` = [(hours, step, hint)] side by side, `scale` = hours of a full bar. Blocks of more than `named` hours show
    their step's name."""
    return "".join(f'<i class="{css(step)}" style="width:{100 * h / scale:.3f}%" title="{esc(hint or STEPS[step][0])}: {lasted(h)}">'
                   f'{STEPS[step][0] if named and h > named else ""}</i>' for h, step, hint in parts if h > 0)


def ordered(sums):
    return [(sums[step], step, "") for step in STEPS if step in sums]


def change(now, was, other, over):
    """Arrow and the earlier or the other idea's value; within a tenth is flat, like on the first screen. No arrow for an
    idea, or next to one, that isn't `over`: every young one would look fast."""
    if not over:
        return f'<span class="delta">{"#" + str(other["n"]) if other else "before"}: {lasted(was)}</span>'
    out = flow_front.trend(now, was, True, show=lasted)
    return out.replace(" from ", f' #{other["n"]}: ') if other else out


def total(sums, pick=lambda key: True):
    return sum(h for key, h in sums.items() if pick(key))


def clock(when):
    return f"{when.astimezone():%b %-d, %-I:%M %p}"


def road(mine, other, other_name):
    """Both ideas on one time scale, this one in the order things happened."""
    top = max(total(mine["sums"]), total(other["sums"])) or 1
    step = next(s for s in (1, 2, 5, 10, 20, 50, 100, 1000) if top / s <= 8)
    ticks = "".join(f'<span style="left:{100 * h / top:.2f}%">{h}h</span>' for h in range(0, int(top) + 1, step))
    def line(s):
        """The bar, and each chapter's number where it first starts."""
        rows = [(hours(a, b), part, f"{STEPS[part][0]}, {clock(a)}", i) for a, b, part, i in s["road"]] if "road" in s else [
            (s["sums"][i, part], part, "", i) for i in range(len(CHAPTERS)) for part in STEPS if (i, part) in s["sums"]]
        at, last, seen, out = 0, -9, set(), ""
        for h, _, _, i in rows:
            if i not in seen and h > 1 / 30:  # A minute between two labels is no chapter.
                seen.add(i)
                last = max(100 * at / top, last + 2.1)  # Two that start together stay readable.
                out += f'<i style="left:{last:.2f}%">{i + 1}</i>'
            at += h
        return f'<div class="stops">{out}</div>', bar([r[:3] for r in rows], top)
    (stops, bars), (old_stops, old_bars) = line(mine), line(other)
    return (f'<div class="road" aria-hidden="true"><p>This idea <b>{lasted(total(mine["sums"]))}</b><span>{clock(mine["start"])} to '
            f'{"now" if mine["open"] else clock(mine["end"])}</span></p>{stops}<div class="bars">{bars}</div>'
            f'<p>{other_name} <b>{lasted(total(other["sums"]))}</b></p>{old_stops}<div class="bars was">{old_bars}</div>'
            f'<div class="ticks">{ticks}</div></div>')


MARKS = {"passed": ("✓", "passed"), "failed": ("✕", "failed"), "no Mac": ("○", "didn't get a Mac in time"),
         "stopped": ("–", "stopped early"), "running": ("…", "still running")}


def beads(rows, scale, named=0, was=""):
    """One bead per build or round, as wide as it took."""
    return f'<div class="beads {was}">' + "".join(
        f'<div style="width:{100 * sum(h for h, _, _ in parts) / scale:.3f}%" title="{esc(hint)}"><div class="bars">'
        f'{bar(parts, sum(h for h, _, _ in parts), named)}</div><span>{mark}</span></div>' for parts, mark, hint in rows) + "</div>"


def close_up(title, mine, other, note, named=False):
    """Builds or rounds at their own scale, where minutes show."""
    if not mine:
        return ""
    scale = max(sum(h for parts, _, _ in rows for h, _, _ in parts) for rows in (mine, other or [])) * 1.04
    room = named and scale * .075
    return (f'<div class="close{" named" if named else ""}"><p>{title}</p><div aria-hidden="true">{beads(mine, scale, room)}'
            f'{beads(other, scale, room, "was") if other else ""}</div><p class="small">{note}</p></div>')


def count(n, word):
    return f"{n} {word}{'' if n == 1 else 's'}"


def mac_close_up(mine, other):
    parts = lambda s: [(ordered(lengths(b)), "", "") for b in s["builds"]] if "road" in s else (
        [(ordered(s["builds"]), "", "")] if s["builds"] else [])
    of, old = parts(mine), parts(other)
    minutes = lambda rows: lasted(sum(h for p, _, _ in rows for h, _, _ in p))
    then = f' Before, a build took {minutes(old)} on average.' if "road" not in other and old else \
        f' The other idea: {count(len(old), "build")}, {minutes(old)}.' if old else ""
    return close_up("On the Mac, up close", of, old, f"{count(len(of), 'build')}, {minutes(of)}.{then}", named=True)


def round_close_up(mine, other):
    parts = lambda s: [(ordered(lengths(p)), MARKS[end][0], f"This round {MARKS[end][1]}") for p, end in s["rounds"]]
    of, tally = parts(mine), [end for _, end in mine["rounds"]]
    each = lambda n, h: f"{count(n, 'round')}, {lasted(h / n)}{' each' if n > 1 else ''}"
    size = lambda rows: sum(h for p, _, _ in rows for h, _, _ in p)
    ends = ", ".join(f"{mark} {tally.count(end)} {words}" for end, (mark, words) in MARKS.items() if end in tally)
    if "road" in other:
        old = parts(other)
        then = f" The other idea: {each(len(old), size(old))}." if old else ""
    else:
        n, own = other["rounds"] or (0, {})
        old = [(ordered(own), "", "")] * round(n)
        then = f" Before: about {each(len(old), size(old))}." if old else ""
    return close_up("Test rounds, up close", of, old, f"{each(len(of), size(of))}: {ends}.{then}") if of else ""


def chapters(mine, other):
    pick = lambda i: lambda key: key[0] == i
    top = max(total(s["sums"], pick(i)) for s in (mine, other) for i in range(len(CHAPTERS))) * 1.14 or 1
    out = ""
    for i, (name, what) in enumerate(CHAPTERS):
        now, was = ({step: h for (c, step), h in s["sums"].items() if c == i} for s in (mine, other))
        rows = "".join(
            f'<li><i class="swatch {css(step)}"></i><span><b>{STEPS[step][0]}</b> {STEPS[step][4]}</span>'
            f'<b>{lasted(now[step]) if now.get(step, 0) * 60 >= .5 else "–"}</b>'
            f'<span>{lasted(was[step]) if was.get(step, 0) * 60 >= .5 else "–"}</span></li>'
            for step in STEPS if now.get(step, 0) * 60 >= 1 or was.get(step, 0) * 60 >= 5)
        extra = mac_close_up(mine, other) if i == 2 else round_close_up(mine, other) if i == 3 else ""
        out += (f'<section><h4><i>{i + 1}</i>{name}</h4><p class="what">{what}</p><div class="told">'
                f'<div class="pairs"><div class="bars">{bar(ordered(now), top)}<b>{lasted(sum(now.values()))}</b></div>'
                f'<div class="bars was">{bar(ordered(was), top)}<span>{lasted(sum(was.values()))}</span></div></div>'
                f'<ul>{rows}</ul>{extra}</div></section>')
    return out


def html(mine, base, other=None):
    """The picked idea next to `other`, or next to the typical idea `base`."""
    against = other or base
    if not against:
        return "<p>No idea was merged in the week before, so there is nothing to compare with yet.</p>"
    name = f'#{other["n"]} {esc(other["title"])}' if other else "Typical before"
    now, was = total(mine["sums"]), total(against["sums"])
    over = not mine["open"] and not (other and other["open"])
    kind = lambda sums, k: total(sums, lambda key: STEPS[key[1]][2] == k)
    numbers = "".join(
        f'<div><i class="swatch {tone}"></i><b>{lasted(kind(mine["sums"], k))}</b><span>{words}</span>'
        f'{change(kind(mine["sums"], k), kind(against["sums"], k), other, over)}</div>'
        for (k, words), tone in zip(KINDS, ("g2", "g4", "wait g1")))
    built, tested = mine["mac"]
    # The Project's "Mac minutes", in its unit.
    busy = f'<p class="small">Macs worked on this idea for {built + tested} min: {built} building it, {tested} testing it.</p>' if any(mine["mac"]) else ""
    notes = []
    if not other:
        notes.append(f'"Typical before" is the average of the middle half of the {count(base["count"], "idea")} merged from '
                     f'{base["from"].astimezone():%b %-d} to {base["to"].astimezone():%b %-d}.'
                     + (f' The Mac build before is the average of {count(base["mac_count"], "build")}.' if mine["builds"] and base["builds"] else ""))
    if mine["by_hand"]:
        notes.append("Part of this idea was built by hand. That work isn't recorded, so it shows as waiting.")
    if mine["building"] or other and other["building"]:
        notes.append("A Mac build is running. Until it ends, its tests count as writing.")
    if mine["unread"] or (other["unread"] if other else mine["builds"] and base["unread"]):
        notes.append("Some details of these Mac builds couldn't be read, so part of their tests counts as writing.")
    return (f'<h3><a href="{esc(mine["url"])}">#{mine["n"]}</a> {esc(mine["title"])}</h3>'
            f'<p class="big">{lasted(now)} <span>from idea to {"now, not merged yet" if mine["open"] else "merged"}</span> '
            f'{change(now, was, other, over)}</p><div class="kinds">{numbers}</div>{busy}{road(mine, against, name)}'
            f'<div class="heads" aria-hidden="true"><b>This idea</b><span>{"#" + str(other["n"]) if other else "Before"}</span></div>'
            f'{chapters(mine, against)}<p class="small">{" ".join(notes)}</p>')


CSS = "".join(f".idea .g{i}{{--c:{color}}}" for i, color in enumerate(flow_front.COLORS.values())) + """
.idea{margin-top:28px}.idea h2 span{margin-left:8px}
.idea .pick{display:flex;gap:12px 24px;align-items:center;flex-wrap:wrap;font-size:14px;color:var(--muted)}
.idea select{font:inherit;font-weight:600;color:var(--text);background:var(--band);border:0;border-radius:16px;min-height:44px;
padding:0 16px;max-width:430px;margin-left:8px}
.idea select:focus-visible{outline:3px solid var(--accent);outline-offset:2px}
.idea h3{font-size:22px;line-height:28px;margin:24px 0 6px}.idea h3 a{color:var(--accent);text-decoration:none}
.idea .big{font-size:34px;line-height:40px}.idea .story>.small{font-size:13px}
.idea .big span:not(.delta){font-size:16px;font-weight:600;color:var(--text)}
.idea .bars{display:flex;align-items:center;min-width:0}.idea .bars i,.idea .swatch{display:block;height:28px;background:var(--c)}
.idea .bars i:first-child{border-radius:9px 0 0 9px}.idea .bars i:nth-last-child(1 of i){border-radius:0 9px 9px 0}
.idea .bars i:only-of-type{border-radius:9px}
.idea i.wait{background:repeating-linear-gradient(135deg,var(--c) 0 2px,transparent 2px 7px),
color-mix(in srgb,var(--c) 26%,transparent)}
.idea .was i{height:12px;opacity:.62}.idea .was i:first-child{border-radius:5px 0 0 5px}
.idea .was i:nth-last-child(1 of i){border-radius:0 5px 5px 0}.idea .was i:only-of-type{border-radius:5px}
.idea .swatch{width:16px;height:16px;border-radius:5px;flex:none}
.idea .kinds{display:grid;grid-template-columns:repeat(3,auto) 1fr;gap:0 44px;margin:18px 0 4px}
.idea .kinds div{display:grid;grid-template-columns:16px auto;gap:0 10px;align-items:center}
.idea .kinds b{font-size:24px;line-height:30px}.idea .kinds span{grid-column:2;font-size:14px}.idea .kinds .delta{font-size:13px}
.idea .road{margin:18px 0 28px}.idea .road p{margin:12px 0 5px;font-size:14px}.idea .road p span{color:var(--muted);margin-left:12px}
.idea .stops{position:relative;height:18px}.idea .stops i{position:absolute;width:16px;height:16px;border-radius:8px;display:grid;
place-items:center;background:var(--accent);color:var(--bg);font-size:11px;font-weight:700;font-style:normal}
.idea .road .bars i{height:52px}.idea .road .was i{height:26px}
.idea .ticks{position:relative;height:18px;margin-top:5px;color:var(--muted);font-size:12px}.idea .ticks span{position:absolute}
.idea .ticks span+span{transform:translateX(-50%)}
.idea .heads,.idea li{display:grid;grid-template-columns:16px minmax(0,1fr) 84px 84px;gap:12px}
.idea .heads{font-size:13px;color:var(--muted);padding-bottom:4px}.idea .heads b{grid-column:3}.idea .heads>*{text-align:right}
.idea section{display:grid;grid-template-columns:232px minmax(0,1fr);grid-template-rows:auto 1fr;gap:4px 28px;padding:16px 0 18px;
border-top:1px solid var(--line);align-items:start}
.idea h4{font-size:18px;line-height:28px;margin:0;grid-column:1}.idea h4 i{display:inline-grid;place-items:center;width:28px;
height:28px;border-radius:14px;margin-right:10px;background:var(--accent);color:var(--bg);font-size:14px;font-style:normal}
.idea .what{margin:0 0 0 38px;grid-column:1;color:var(--muted);font-size:13px;line-height:18px}
.idea .told{grid-column:2;grid-row:1/span 2}.idea .pairs{display:grid;gap:5px}
.idea .pairs b,.idea .pairs span{margin-left:10px;white-space:nowrap}.idea .pairs b{font-size:17px}
.idea .pairs span{color:var(--muted);font-size:13px}
.idea ul{list-style:none;margin:12px 0 0;padding:0;font-size:14px}.idea li{padding:3px 0;color:var(--muted)}
.idea li b{color:var(--text)}.idea li>b,.idea li>span:last-child{text-align:right;white-space:nowrap}
.idea li .swatch{margin-top:2px}
.idea .close{background:var(--band);border-radius:16px;padding:12px 16px 14px;margin-top:14px}.idea .close p{margin:0;font-size:14px;
font-weight:600}.idea .close p.small{font-weight:400;font-size:13px;margin-top:6px}
.idea .beads{display:flex;gap:3px;margin-top:8px}.idea .beads .bars i{height:24px}.idea .beads.was .bars i{height:12px}
.idea .beads span{display:block;text-align:center;font-size:12px;line-height:16px;color:var(--muted)}
.idea .beads>div{min-width:0}.idea .named .beads .bars i{height:30px;box-shadow:inset -1px 0 var(--band);text-indent:6px;overflow:hidden;
white-space:nowrap;text-overflow:ellipsis;color:#1A150F;font-size:12px;font-weight:600;line-height:30px;font-style:normal}
.idea .named .beads.was .bars i{height:24px;line-height:24px;opacity:1;color:var(--text);
background:color-mix(in srgb,var(--c) 42%,var(--band))}
@media (max-width:980px){.idea section{grid-template-columns:1fr}.idea .told{grid-column:1;grid-row:auto}
.idea .kinds{grid-template-columns:repeat(3,1fr)}}
"""

# The local server puts this on the page; the file on disk can't read an idea on demand.
SECTION = """
<section class="idea" id="idea"><h2>One idea, from start to merged</h2>
<div class="pick"><label>Show<select><option value="">Pick an idea</option></select></label>
<label>next to<select disabled><option value="">a typical one from before</option></select></label><span role="status"></span></div>
<div class="story"></div></section>
<script>
(function(){
  const token = %s;
  const root = document.querySelector('.idea'), [pick, against] = root.querySelectorAll('select');
  const note = root.querySelector('[role=status]'), story = root.querySelector('.story');
  let asked = 0;
  function get(path){
    return fetch(path, {headers: {'X-Refresh-Token': token}}).then(function(r){
      return r.json().then(function(b){ if (r.ok) return b; throw b.error; }); });
  }
  function show(){
    const mine = ++asked;
    against.disabled = !pick.value;
    history.replaceState(null, '', pick.value ? '#idea=' + pick.value + (against.value && '&with=' + against.value) : ' ');
    if (!pick.value) { story.innerHTML = note.textContent = ''; return; }
    note.textContent = 'Reading #' + pick.value + '…';
    get('/idea?n=' + pick.value + (against.value && '&with=' + against.value)).then(function(b){
      if (mine === asked) { story.innerHTML = b.html; note.textContent = ''; }
    }).catch(function(why){
      if (mine === asked) note.textContent = typeof why === 'string' ? why : 'The dashboard server is not running.';
    });
  }
  get('/ideas').then(function(b){
    [pick, against].forEach(function(s){
      [['Not merged yet', true], ['Merged', false]].forEach(function(g){
        const group = document.createElement('optgroup');
        group.label = g[0];
        b.ideas.filter(function(i){ return i.open === g[1]; }).forEach(function(i){
          group.append(new Option('#' + i.n + ' ' + i.title, i.n)); });
        if (group.children.length) s.append(group);
      });
      s.addEventListener('change', show);
    });
    const link = new URLSearchParams(location.hash.slice(1));
    pick.value = link.get('idea') || ''; against.value = link.get('with') || '';
    if (pick.selectedIndex < 1) pick.selectedIndex = 0;
    if (against.selectedIndex < 1) against.selectedIndex = 0;
    if (pick.value) show();
  }).catch(function(){ note.textContent = 'The list of ideas could not be read.'; });
})();
</script>
"""
