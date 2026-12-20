import { activityToken, broadcast, sendAPNs } from "./apns.ts";

function assert(ok: unknown): asserts ok {
  if (!ok) throw new Error("Unexpected Live Activity payload");
}

function exactKeys(object: object, ...allowed: string[]) {
  assert(Object.keys(object).sort().join() === allowed.sort().join());
}

const now = 1767583570;
const start = {
  kind: "start" as const,
  sessionID: "00000000-0000-4000-8000-000000000001",
  byID: "00000000-0000-4000-8000-000000000002",
  startedAtMs: (now - 60) * 1000,
  channelId: "c3ludGhldGlj",
};

Deno.test("device and channel sends serialize only event-specific APS keys", async () => {
  const privateFields = {
    name: "private-name",
    note: "private-note",
    side: "private-side",
    amount: "private-amount",
    activityKind: "private-kind",
    alert: { body: "private-alert", sound: "private-sound" },
    attributes: { byID: "private-id" },
    "content-state": { note: "private-content" },
  };
  const end = { ...start, kind: "end" as const, endedAtMs: now * 1000 };
  const update = { ...start, kind: "update" as const };
  for (const event of [start, update, end, { ...end, deleted: true }]) {
    const data = { ...event, ...privateFields };
    const requests = [activityToken("abcd", data, now)];
    if (data.kind !== "start") {
      requests.push(broadcast(start.channelId, data, now));
    }
    for (const request of requests) {
      await sendAPNs(request, "synthetic", (_url, init) => {
        const wire = String(init?.body);
        assert(!wire.includes("private-"));
        const root = JSON.parse(wire);
        exactKeys(root, "aps");
        const { aps } = root;
        const keys = ["timestamp", "event", "content-state"];
        if (event.kind === "end") keys.push("dismissal-date");
        else keys.push("stale-date", "relevance-score");
        if (event.kind === "start") {
          keys.push(
            "alert",
            "attributes",
            "attributes-type",
            "input-push-channel",
          );
          exactKeys(aps.alert, "title", "body");
          exactKeys(aps.attributes, "sessionID", "byID");
        }
        exactKeys(aps, ...keys);
        exactKeys(aps["content-state"], "startedAtMs", "endedAtMs");
        return Promise.resolve(new Response());
      });
    }
  }
});

Deno.test("untyped records cannot send private text through allowed activity keys", () => {
  for (
    const overrides of [
      { startedAtMs: { note: "private" } },
      { kind: "end", endedAtMs: "private" },
      { kind: "private" },
      { sessionID: "private" },
      { byID: { name: "private" } },
      { channelId: { note: "private" } },
    ]
  ) {
    const row = JSON.parse(JSON.stringify({ ...start, ...overrides }));
    let rejected = false;
    try {
      activityToken("abcd", row, now);
    } catch (error) {
      rejected = error instanceof Error &&
        error.message === "Invalid Live Activity event";
    }
    assert(rejected);
  }
});
