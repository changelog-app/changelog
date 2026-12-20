interface ValueFields {
  side?: string | null;
  amountValue?: number | null;
  amountUnit?: string | null;
  durationSec?: number | null;
  milk?: string | null;
  diaper?: string;
  measurement?: unknown;
  text?: string;
}

interface Entry extends ValueFields {
  kind: string;
  at?: number;
  start?: number | null;
  end?: number | null;
}

// Decoded v2 wire values. All dates are Unix milliseconds, not APNs timestamps.
export interface SessionEvent extends ValueFields {
  id: string;
  type: string;
  at: number;
  by?: string | null;
  hlc?: readonly number[];
  start?: string;
  stop?: string;
  entry?: string;
  observed?: readonly string[];
  replacement?: Entry | null;
}

export interface ProjectedSession {
  id: string;
  kind: "nursing" | "pump";
  start: number;
  end: number | null;
  side: string | null;
  by: string | null;
  endedBy: string | null;
  clamped: boolean;
  reopen?: { id: string; previousEnd: number | null };
}

function clock(a: SessionEvent, b: SessionEvent): number {
  return (a.hlc?.[0] ?? a.at) - (b.hlc?.[0] ?? b.at) ||
    (a.hlc?.[1] ?? 0) - (b.hlc?.[1] ?? 0) ||
    (a.id < b.id ? -1 : a.id > b.id ? 1 : 0);
}

function time(a: SessionEvent, b: SessionEvent): number {
  return a.at - b.at || clock(a, b);
}

// Swift Date subtracts seconds relative to 2001-01-01. Undo compares that exact Double.
function referenceSeconds(unixMs: number): number {
  return unixMs / 1000 - 978_307_200;
}

function rootValue(e: SessionEvent): Entry | undefined {
  const amount = { amountValue: e.amountValue, amountUnit: e.amountUnit };
  switch (e.type) {
    case "nursingStart":
      return { kind: "nursing", start: e.at, end: null, side: e.side };
    case "pumpStart":
      return { kind: "pump", start: e.at, end: null };
    case "pump":
      return {
        kind: "pump",
        start: null,
        end: e.at,
        durationSec: e.durationSec,
        ...amount,
      };
    case "bottle":
      return { kind: e.type, at: e.at, milk: e.milk, ...amount };
    case "diaper":
      return { kind: e.type, at: e.at, diaper: e.diaper };
    case "growth":
      return { kind: e.type, at: e.at, measurement: e.measurement };
    case "note":
      return { kind: e.type, at: e.at, text: e.text?.trim() };
  }
}

interface Fold {
  value: Entry;
  hidden: boolean;
  stop?: SessionEvent;
  endedBy: string | null;
  clamped: boolean;
  reopen?: { event: SessionEvent; previousEnd: number | null };
}

function raw(root: SessionEvent, base: Entry, events: SessionEvent[]): Fold {
  const result: Fold = {
    value: base,
    hidden: false,
    endedBy: null,
    clamped: false,
  };
  const nursing = root.type === "nursingStart" && base.kind === "nursing";
  const pump = root.type === "pumpStart" && base.kind === "pump";
  if ((!nursing && !pump) || base.end != null || base.start == null) {
    return result;
  }
  const undone = new Set(
    events.filter((e) => e.type === "stopUndone").map((e) => e.stop),
  );
  const stop =
    events.filter((e) =>
      e.type === (nursing ? "nursingStop" : "pumpStop") && !undone.has(e.id)
    ).sort(time)[0];
  const start = base.start;
  const end = stop ? Math.max(start, stop.at) : null;
  result.stop = stop;
  result.endedBy = stop?.by ?? null;
  result.clamped = !!stop && stop.at < start;
  if (nursing) {
    if (!stop && undone.size) {
      // Replaying both stop and undo must still replace an already open channel.
      // Duplicate undos of one stop do not create multiple generations.
      const firstUndo = new Map<string, SessionEvent>();
      for (
        const e of events.filter((e) => e.type === "stopUndone").sort(clock)
      ) {
        if (e.stop && !firstUndo.has(e.stop)) firstUndo.set(e.stop, e);
      }
      for (const stopped of events.filter((e) => e.type === "nursingStop")) {
        const undo = firstUndo.get(stopped.id);
        if (undo && (!result.reopen || clock(result.reopen.event, undo) < 0)) {
          result.reopen = {
            event: undo,
            previousEnd: Math.max(start, stopped.at),
          };
        }
      }
    }
    const side = events.filter((e) =>
      e.type === "nursingSwitch" && e.at >= start &&
      (end === null || e.at <= end)
    ).sort(time).at(-1)?.side ?? base.side;
    result.value = { ...base, end, side };
  } else if (end !== null) {
    result.value = {
      kind: "pump",
      start: null,
      end,
      durationSec: referenceSeconds(end) - referenceSeconds(start),
    };
  }
  return result;
}

// Swift compares decoded entries: field order and absent optional values do not matter.
function comparable(value: unknown): unknown {
  if (!value || typeof value !== "object") return value;
  return Object.fromEntries(
    Object.entries(value).filter(([, v]) => v != null)
      .sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
      .map(([k, v]) => [k, comparable(v)]),
  );
}

function project(
  root: SessionEvent,
  original: Entry,
  history: SessionEvent[],
  nowMs?: number,
): Fold {
  const memo = new Map<string, Fold>();
  function fold(events: SessionEvent[]): Fold {
    const key = events.map((e) => e.id).join(",");
    const cached = memo.get(key);
    if (cached) return cached;
    const corrections = events.filter((e) => e.type === "correction").sort(
      clock,
    );
    const observed = new Map(corrections.map((c) => [
      c.id,
      new Set(
        c.observed?.length
          ? c.observed
          : events.filter((e) => clock(e, c) < 0).map((e) => e.id),
      ),
    ]));
    const sees = (c: SessionEvent, id: string) => observed.get(c.id)!.has(id);
    const before = (c: SessionEvent) =>
      fold(events.filter((e) => e !== c && sees(c, e.id)));
    // A delete outranks ordinary edits until an exact, causally later restore.
    for (
      const deletion of corrections.filter((c) => !c.replacement).reverse()
    ) {
      const previous = before(deletion);
      const removed = JSON.stringify(comparable(previous.value));
      if (
        !corrections.some((c) =>
          c.replacement && sees(c, deletion.id) &&
          JSON.stringify(comparable(c.replacement)) === removed
        )
      ) {
        const hidden = { ...previous, hidden: true };
        memo.set(key, hidden);
        return hidden;
      }
    }
    const winner = corrections.filter((c) =>
      (nowMs === undefined || (c.hlc?.[0] ?? c.at) <= nowMs + 86_400_000) &&
      !corrections.some((other) => sees(other, c.id))
    ).at(-1);
    const base = winner?.replacement ?? original;
    const remaining = winner?.replacement
      ? events.filter((e) => !sees(winner, e.id))
      : events;
    const result = raw(root, base, remaining);
    if (winner?.replacement && base.kind === "nursing" && base.end == null) {
      const prior = before(winner);
      const inherited = prior.hidden || prior.value.end != null
        ? { event: winner, previousEnd: prior.hidden ? null : prior.value.end! }
        : prior.reopen;
      if (!result.reopen) result.reopen = inherited;
    }
    if (base.end != null && !result.endedBy) {
      result.endedBy = winner?.by ?? null;
    }
    if (result.value.kind === "pump" && result.value.end != null) {
      if (winner?.replacement && root.type === "pumpStart" && !result.stop) {
        result.stop = before(winner).stop;
      }
      const amount = remaining.filter((e) =>
        e.type === "pumpAmount" && e.stop === (result.stop?.id ?? root.id)
      ).sort(clock).at(-1);
      if (amount) {
        result.value = {
          ...result.value,
          amountValue: amount.amountValue,
          amountUnit: amount.amountUnit,
        };
      }
    }
    memo.set(key, result);
    return result;
  }
  return fold(history);
}

/* Project sessions by entry ID, newest start first (sync-design §3.3). */
export function projectSessions(
  events: readonly SessionEvent[],
  nowMs?: number,
): ProjectedSession[] {
  const unique = new Map<string, SessionEvent>();
  for (const event of events) {
    const id = event.id.toLowerCase();
    if (!unique.has(id)) {
      unique.set(id, {
        ...event,
        id,
        by: event.by?.toLowerCase(),
        start: event.start?.toLowerCase(),
        stop: event.stop?.toLowerCase(),
        entry: event.entry?.toLowerCase(),
        observed: event.observed?.map((ref) => ref.toLowerCase()),
      });
    }
  }
  const groups = new Map<string, SessionEvent[]>();
  for (const e of unique.values()) {
    let target: string | undefined;
    switch (e.type) {
      case "correction":
        target = e.entry;
        break;
      case "nursingSwitch":
      case "nursingStop":
      case "pumpStop":
        target = e.start;
        break;
      case "pumpAmount":
      case "stopUndone": {
        const stop = unique.get(e.stop ?? "");
        target = stop?.type === "pumpStop" || stop?.type === "nursingStop"
          ? stop.start
          : e.type === "pumpAmount"
          ? e.stop
          : undefined;
        break;
      }
    }
    if (target) {
      const group = groups.get(target);
      if (group) group.push(e);
      else groups.set(target, [e]);
    }
  }
  const sessions: ProjectedSession[] = [];
  for (const root of unique.values()) {
    const history = groups.get(root.id) ?? [];
    if (
      root.type !== "nursingStart" && root.type !== "pumpStart" &&
      !history.some((e) =>
        e.type === "correction" &&
        (e.replacement?.kind === "nursing" || e.replacement?.kind === "pump")
      )
    ) continue;
    const value = rootValue(root);
    if (!value) continue;
    const row = project(root, value, history, nowMs);
    if (row.hidden) continue;
    const { kind, end = null, side = null, durationSec } = row.value;
    if (kind !== "nursing" && kind !== "pump") continue;
    if (kind === "pump" && end !== null && root.type !== "pumpStart") continue;
    const start = row.value.start ??
      (end === null ? null : end - (durationSec ?? 0) * 1000);
    if (start === null) continue;
    sessions.push({
      id: root.id,
      kind,
      start,
      end,
      side,
      by: root.by ?? null,
      endedBy: row.endedBy,
      clamped: row.clamped,
      ...(row.reopen &&
        {
          reopen: {
            id: row.reopen.event.id,
            previousEnd: row.reopen.previousEnd,
          },
        }),
    });
  }
  return sessions.sort((a, b) =>
    b.start - a.start || clock(unique.get(b.id)!, unique.get(a.id)!)
  );
}
