import { projectSessions, type SessionEvent } from "./session.ts";
import causal from "../../../fixtures/sync/causal-correction-beats-higher-clock.json" with {
  type: "json",
};
import clamp from "../../../fixtures/sync/clamped-pump-stop.json" with {
  type: "json",
};
import clock from "../../../fixtures/sync/concurrent-corrections-higher-clock-wins.json" with {
  type: "json",
};
import concurrent from "../../../fixtures/sync/concurrent-nursing-and-pump.json" with {
  type: "json",
};
import deleteWins from "../../../fixtures/sync/delete-beats-concurrent-edit.json" with {
  type: "json",
};
import laterEdit from "../../../fixtures/sync/delete-then-later-edit.json" with {
  type: "json",
};
import restore from "../../../fixtures/sync/delete-then-undo.json" with {
  type: "json",
};
import race from "../../../fixtures/sync/double-nursing-after-race.json" with {
  type: "json",
};
import ties from "../../../fixtures/sync/equal-stops.json" with {
  type: "json",
};
import held from "../../../fixtures/sync/held-follow-ups.json" with {
  type: "json",
};
import offline from "../../../fixtures/sync/offline-edit-keeps-partner-stop.json" with {
  type: "json",
};
import partner from "../../../fixtures/sync/partner-stops-first.json" with {
  type: "json",
};
import switches from "../../../fixtures/sync/switches-inside-session.json" with {
  type: "json",
};
import morning from "../../../fixtures/sync/two-phone-morning.json" with {
  type: "json",
};
import restorePump from "../../../fixtures/sync/undo-deleted-pump-millisecond-span.json" with {
  type: "json",
};
import reopen from "../../../fixtures/sync/undo-stop-reopens.json" with {
  type: "json",
};
import otherStop from "../../../fixtures/sync/undo-stop-then-partner-stop.json" with {
  type: "json",
};

function* orders(events: SessionEvent[]): Generator<SessionEvent[]> {
  if (!events.length) yield [];
  else if (events.length <= 7) {
    for (const [i, first] of events.entries()) {
      for (const rest of orders(events.filter((_, n) => n !== i))) {
        yield [first, ...rest];
      }
    }
  } else {
    let seed = 287;
    for (let trial = 0; trial < 500; trial++) {
      const copy = [...events];
      for (let i = copy.length - 1; i > 0; i--) {
        seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
        const j = seed % (i + 1);
        [copy[i], copy[j]] = [copy[j], copy[i]];
      }
      yield copy;
    }
  }
}

interface Fixture {
  name: string;
  events: SessionEvent[];
  expect: {
    openSessions: string[];
    clamped: string[];
    endedBy: Record<string, string | null>;
    timeline: {
      id: string;
      entry: {
        kind: string;
        start?: number | null;
        end?: number | null;
        side?: string | null;
        durationSec?: number;
      };
    }[];
  };
}

const fixtures: Fixture[] = [
  causal,
  clamp,
  clock,
  concurrent,
  deleteWins,
  laterEdit,
  restore,
  race,
  ties,
  held,
  offline,
  partner,
  switches,
  morning,
  restorePump,
  reopen,
  otherStop,
];
for (const { name, events, expect } of fixtures) {
  Deno.test(`Swift session parity: ${name}`, () => {
    const expected = expect.timeline.filter(({ entry, id }) =>
      entry.kind === "nursing" || (entry.kind === "pump" &&
        (entry.end === null ||
          events.find((e) => e.id === id)?.type === "pumpStart"))
    );
    for (const order of orders(events)) {
      const sessions = projectSessions(order);
      if (sessions.length !== expected.length) throw new Error("session count");
      const open = sessions.filter((s) => s.end === null).map((s) => s.id);
      if (JSON.stringify(open) !== JSON.stringify(expect.openSessions)) {
        throw new Error("open session order");
      }
      for (const { id, entry } of expected) {
        const session = sessions.find((s) => s.id === id);
        const start = entry.start ??
          (entry.end! - (entry.durationSec ?? 0) * 1000);
        if (
          !session || session.start !== start || session.end !== entry.end ||
          session.side !== (entry.side ?? null) ||
          session.kind !== entry.kind ||
          session.by !== (events.find((e) => e.id === id)?.by ?? null) ||
          session.endedBy !== (expect.endedBy[id] ?? null) ||
          session.clamped !== expect.clamped.includes(id)
        ) {
          throw new Error("session differs from shared fixture");
        }
      }
    }
  });
}

Deno.test("a deleted nursing session returns only through exact observed undo", () => {
  const [start] = switches.events;
  const replacement = {
    kind: "nursing",
    start: start.at,
    end: null,
    side: start.side,
  };
  const deletion = {
    type: "correction",
    id: "delete",
    at: start.at + 1,
    entry: start.id,
    observed: [start.id],
    replacement: null,
  };
  const undo = {
    ...deletion,
    id: "undo",
    at: deletion.at + 1,
    observed: [start.id, deletion.id],
    replacement,
  };
  const ordinary = { ...undo, replacement: { ...replacement, side: "right" } };
  if (
    projectSessions([ordinary, deletion, start]).length !== 0 ||
    projectSessions([undo, deletion, start]).length !== 1
  ) throw new Error("delete/undo mismatch");
});

Deno.test("batched stop and undo retain the actual reopen event across later edits", () => {
  const [start] = switches.events;
  const stop = {
    type: "nursingStop",
    id: "stop",
    at: start.at + 1000,
    start: start.id,
  };
  const value = {
    kind: "nursing",
    start: start.at,
    end: null,
    side: start.side,
  };
  for (
    const undo of [
      { type: "stopUndone", id: "undo", at: stop.at + 1000, stop: stop.id },
      {
        type: "correction",
        id: "undo",
        at: stop.at + 1000,
        entry: start.id,
        observed: [start.id, stop.id],
        replacement: value,
      },
    ]
  ) {
    const later = {
      type: "correction",
      id: "later",
      at: undo.at + 100,
      entry: start.id,
      observed: [start.id, stop.id, undo.id],
      replacement: { ...value, start: start.at - 1 },
    };
    const session = projectSessions([later, undo, start, stop])[0];
    if (
      session.end !== null || session.start !== start.at - 1 ||
      session.reopen?.id !== undo.id ||
      session.reopen.previousEnd !== stop.at
    ) throw new Error("reopen identity lost");
  }
});

Deno.test("a quarantined correction cannot close a session yet", () => {
  const [start] = partner.events;
  const correction = {
    type: "correction",
    id: "edit",
    at: start.at + 1,
    hlc: [start.at + 86_400_001, 0],
    entry: start.id,
    observed: [start.id],
    replacement: { kind: "nursing", start: start.at, end: start.at + 1 },
  };
  const events = [correction, start];
  if (
    projectSessions(events, start.at)[0]?.end !== null ||
    projectSessions(events, start.at + 1)[0]?.end !== correction.at
  ) throw new Error("quarantine mismatch");
});

Deno.test("observed nursing edits outrank the clock; concurrent edits do not", () => {
  const [start] = switches.events;
  const edit = (
    id: string,
    wall: number,
    side: string,
    observed: string[],
  ) => ({
    id,
    type: "correction",
    at: start.at,
    hlc: [wall, 0],
    entry: start.id.toUpperCase(),
    observed,
    replacement: { kind: "nursing", start: start.at, end: null, side },
  });
  const first = edit("first", start.at + 2, "right", [start.id]);
  const second = edit("second", start.at + 1, "both", [start.id]);
  if (
    projectSessions([first, second, start])[0]?.side !== "right" ||
    projectSessions([{ ...second, observed: ["FIRST"] }, start, first])[0]
        ?.side !== "both"
  ) {
    throw new Error("causal winner mismatch");
  }
});
