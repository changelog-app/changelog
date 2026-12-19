import { createHmac } from "node:crypto";
import { createHandler } from "./index.ts";
import { payload } from "./payloads.ts";
import { activityRoot, plan, targetID } from "./plan.ts";

function assert(ok: unknown, message = "unexpected push behavior"): asserts ok {
  if (!ok) throw new Error(message);
}
const job = "e0000000-0000-4000-8000-000000000001";
const log = "e0000000-0000-4000-8000-000000000002";
const hook = "synthetic-hook";
function invoke(
  body: object,
  secret = hook,
  expiry = Math.floor(Date.now() / 1000) + 60,
) {
  const [action, value] = Object.entries(body)[0] ?? [];
  const mac = createHmac("sha256", secret).update(
    `push:v1\n${expiry}\n${action}:${value}`,
  ).digest("hex");
  return new Request("https://example.invalid/functions/v1/push", {
    method: "POST",
    headers: { "x-hook-secret": mac, "x-hook-expiry": String(expiry) },
    body: JSON.stringify(body),
  });
}

Deno.test("event policy wakes widgets only for feed, diaper or nursing changes", () => {
  for (
    const [type, force, widget] of [
      ["bottle", false, true],
      ["diaper", false, true],
      ["nursingStart", true, true],
      ["nursingSwitch", false, true],
      ["nursingStop", true, true],
      ["pumpStart", true, false],
      ["pumpStop", true, false],
      ["pumpAmount", false, false],
      ["pump", false, false],
      ["note", false, false],
      ["growth", false, false],
      ["future", false, false],
    ] as const
  ) {
    const policy = plan({ type });
    assert(policy.force === force && policy.widget === widget, type);
  }
  for (
    const [target, replacement, widget] of [
      ["nursingStart", null, true],
      ["diaper", { kind: "note" }, true],
      ["bottle", { kind: "pump" }, true],
      ["note", { kind: "bottle" }, true],
      ["note", { kind: "nursing" }, true],
      ["note", { kind: "diaper" }, true],
      ["pumpStart", { kind: "pump" }, false],
      ["note", null, false],
      [undefined, null, false],
    ] as const
  ) {
    const policy = plan({ type: "correction", replacement }, target);
    assert(!policy.force && policy.widget === widget);
  }
  assert(plan({ type: "stopUndone" }, "nursingStop").widget);
  assert(!plan({ type: "stopUndone" }, "pumpStop").widget);
  assert(!plan({ type: "stopUndone" }).force);
  assert(targetID({ type: "stopUndone", stop: job }) === job);
  assert(
    activityRoot({ type: "stopUndone" }, {
      type: "nursingStop",
      start: job,
    }) === job,
  );
  assert(
    activityRoot({ type: "stopUndone" }, { type: "pumpStop", start: job }) ===
      undefined,
  );
  assert(activityRoot({ type: "nursingSwitch", start: job }) === undefined);
  assert(activityRoot({ type: "pumpStart", id: job }) === undefined);
  assert(
    targetID({ type: "correction", entry: "untrusted.reference" }) ===
      undefined,
  );
});

Deno.test("builders send silent flags with only the intended topic", () => {
  for (
    const [kind, field, topic, type] of [
      [
        "background",
        "content-available",
        "com.kivarsha.changelog",
        "background",
      ],
      [
        "widget",
        "content-changed",
        "com.kivarsha.changelog.push-type.widgets",
        "widgets",
      ],
    ] as const
  ) {
    const push = payload(kind, "aa", 100);
    const expected = { aps: { [field]: kind === "background" ? 1 : true } };
    assert(JSON.stringify(push.payload) === JSON.stringify(expected));
    assert(
      push.headers["apns-topic"] === topic &&
        push.headers["apns-push-type"] === type,
    );
    if (kind === "background") {
      assert(
        push.headers["apns-expiration"] === "700" &&
          push.headers["apns-priority"] === "5",
      );
    }
  }
});

Deno.test("hook fails closed before touching service credentials or storage", async () => {
  for (
    const [expected, supplied] of [[undefined, hook], [hook, ""], [
      hook,
      "wrong",
    ]]
  ) {
    const handler = createHandler((key) => {
      assert(key === "PUSH_HOOK_SECRET");
      return expected;
    }, () => {
      throw new Error("unexpected fetch");
    });
    const response = await handler(invoke({ job }, supplied));
    assert(response.status === 401 && await response.text() === "");
  }
  const handler = createHandler((key) =>
    key === "PUSH_HOOK_SECRET" ? hook : undefined
  );
  for (
    const body of [{ job: "invalid" }, { sweep: "all" }, { job, extra: true }]
  ) {
    assert((await handler(invoke(body))).status === 400);
  }
  const worker = await fixture();
  assert((await worker.handler(invoke({ sweep: "channels" }))).status === 204);
  assert(worker.calls.includes("push_channels"));
});

const keypair = crypto.subtle.generateKey(
  { name: "ECDSA", namedCurve: "P-256" },
  true,
  ["sign", "verify"],
);
async function fixture(options: {
  upstream?: (request: Request) => Response | Promise<Response>;
  live?: { kind: string; direct?: boolean };
  kind?: "background" | "widget";
  validate?: () => string | null;
  failFinish?: boolean;
  leaseUnavailable?: boolean;
  now?: () => number;
  editedTarget?: { source: string; hadWidgetEdit: boolean };
} = {}) {
  const der = await crypto.subtle.exportKey(
    "pkcs8",
    (await keypair).privateKey,
  );
  const token = "ab".repeat(32);
  const key = "sb_secret_" + "synthetic";
  const env: Record<string, string> = {
    PUSH_HOOK_SECRET: hook,
    SUPABASE_SECRET_KEYS: JSON.stringify({ default: key }),
    APPLE_TEAM_ID: "synthetic",
    APNS_KEY_ID: "synthetic",
    SUPABASE_URL: "https://example.invalid",
    APNS_PRIVATE_KEY: btoa(String.fromCharCode(...new Uint8Array(der))),
  };
  const calls: string[] = [];
  const results: {
    p_status: number | null;
    p_reason: string | null;
    p_channel?: string | null;
  }[] = [];
  let state: "pending" | "sending" | "done" = "pending";
  let leased = false;
  let planned = false;
  let attempted = false;
  const handler = createHandler((name) => env[name], async (input, init) => {
    const request = new Request(input, init);
    const url = new URL(request.url);
    assert(!request.headers.has("x-hook-secret") && init?.redirect === "error");
    if (
      url.hostname === "api.push.apple.com" ||
      url.hostname === "api-manage-broadcast.push.apple.com"
    ) {
      calls.push("send");
      assert(
        !request.headers.has("apikey") && request.headers.has("authorization"),
      );
      assert(
        state === "sending" &&
          calls.at(-2) ===
            (options.live ? "push_activity_validate" : "push_validate"),
      );
      if (!options.live) assert(url.pathname === `/3/device/${token}`);
      if (options.kind === "widget") {
        assert(request.headers.get("apns-push-type") === "widgets");
        assert(
          request.headers.get("apns-topic") ===
            "com.kivarsha.changelog.push-type.widgets",
        );
        assert(
          await request.text() === JSON.stringify({
            aps: { "content-changed": true },
          }),
        );
      }
      return await (options.upstream?.(request) ?? new Response());
    }
    assert(
      url.hostname === "example.invalid" &&
        request.headers.get("apikey") === key,
    );
    const name = url.pathname.split("/").at(-1)!;
    calls.push(name);
    if (name === "apns_token_cache") {
      return Response.json(
        request.method === "GET" ? [] : [await request.json()],
      );
    }
    if (name === "push_jobs") {
      assert(request.method === "DELETE");
      const filter = url.searchParams.get("created_at")!;
      assert(
        filter.startsWith("lt.") && Math.abs(
              Date.parse(filter.slice(3)) -
                (Date.now() - 86_400_000),
            ) < 1000,
      );
      return new Response(null, { status: 204 });
    }
    if (name === "events") {
      assert(
        url.searchParams.get("select") === "type" &&
          url.searchParams.get("id") === `eq.${job}` &&
          url.searchParams.get("log_id") === `eq.${log}`,
      );
      return Response.json([{
        type: options.editedTarget?.source ?? "nursingStart",
      }]);
    }
    const args = await request.json();
    switch (name) {
      case "push_had_widget_edit":
        assert(
          args.p_log === log && args.p_target === job && options.editedTarget,
        );
        return Response.json(options.editedTarget.hadWidgetEdit);
      case "push_pending":
      case "push_dirty":
        return Response.json([job]);
      case "push_channels":
        return Response.json([]);
      case "push_activity_history":
        return Response.json(
          options.live
            ? [
              JSON.stringify({
                type: "nursingStart",
                id: job,
                at: 1000,
                by: log,
              }),
            ]
            : [],
        );
      case "push_lease":
        assert(args.p_job === job);
        if (leased || options.leaseUnavailable || state !== "pending") {
          return Response.json(null);
        }
        leased = true;
        attempted = false;
        return Response.json({
          lease: log,
          log_id: log,
          planned,
          line: JSON.stringify({
            type: "correction",
            entry: job,
            replacement: null,
          }),
        });
      case "push_activity_plan":
        assert(
          args.p_job === job && args.p_lease === log &&
            args.p_widget === (options.editedTarget?.hadWidgetEdit ?? true) &&
            !args.p_force && args.p_root === job &&
            args.p_count === (options.live ? 1 : 0) &&
            args.p_start === (options.live ? 1000 : null) &&
            args.p_end === null,
        );
        planned = true;
        break;
      case "push_claim":
        assert(args.p_job === job && args.p_lease === log && planned);
        if (state !== "pending" || attempted) {
          leased = false;
          return Response.json(null);
        }
        attempted = true;
        state = "sending";
        return Response.json({
          id: 123,
          kind: options.live?.kind ?? options.kind ?? "background",
        });
      case "push_activity_validate":
        assert(options.live && args.p_id === 123 && args.p_lease === log);
        return Response.json({
          session: job,
          by: log,
          start: 1000,
          end: 2000,
          deleted: false,
          channel: "synthetic-channel",
          token: options.live.direct ? token : null,
        });
      case "push_validate": {
        assert(
          args.p_id === 123 && args.p_lease === log && state === "sending",
        );
        const valid = options.validate ? options.validate() : token;
        if (!valid) state = "done";
        return Response.json(valid);
      }
      case "push_finish":
      case "push_activity_finish":
        assert(
          args.p_id === 123 && args.p_lease === log && state === "sending",
        );
        if (options.failFinish) return new Response(token, { status: 503 });
        results.push(args);
        state = [429, 500, 503].includes(args.p_status) ? "pending" : "done";
        break;
      default:
        throw new Error("unexpected endpoint");
    }

    return new Response(null, { status: 204 });
  }, options.now);
  return { handler, calls, results };
}

Deno.test("worker sends each Live Activity claim to its route and records Apple's channel ID", async () => {
  for (
    const [kind, direct, status] of [
      ["channel_create", false, 201],
      ["la_start", true, 200],
      ["la_update", false, 200],
      ["la_update", true, 200],
      ["la_end", false, 200],
      ["la_end", true, 200],
      ["channel_delete", false, 204],
    ] as const
  ) {
    const { handler, results } = await fixture({
      live: { kind, direct },
      upstream: async (request) => {
        const path = new URL(request.url).pathname;
        if (kind.startsWith("channel_")) {
          assert(
            path.endsWith("/channels") &&
              request.method ===
                (kind === "channel_create" ? "POST" : "DELETE"),
          );
        } else {
          assert(
            direct
              ? path.startsWith("/3/device/")
              : path.startsWith("/4/broadcasts/apps/"),
          );
          const { aps } = await request.json();
          assert(
            aps.event === kind.slice(3) &&
              aps["content-state"].startedAtMs === 1000,
          );
        }
        return new Response(null, {
          status,
          headers: { "apns-channel-id": "created-channel" },
        });
      },
    });
    assert((await handler(invoke({ job }))).status === 204);
    assert(
      results.length === 1 && results[0].p_status === status &&
        results[0].p_channel ===
          (kind === "channel_create" ? "created-channel" : null),
      kind,
    );
  }
});

Deno.test("signed dirty sweep sends only widget reload flag and records permanent rejection", async () => {
  const { handler, calls, results } = await fixture({
    kind: "widget",
    upstream: () => Response.json({ reason: "Unregistered" }, { status: 410 }),
  });
  assert((await handler(invoke({ sweep: "dirty" }))).status === 204);
  assert(calls.includes("push_dirty") && calls.includes("send"));
  assert(results[0].p_status === 410 && results[0].p_reason === "Unregistered");
});

Deno.test("deleting an entry previously reclassified as a feed wakes widgets, pure pump history does not", async () => {
  for (
    const editedTarget of [
      { source: "note", hadWidgetEdit: true },
      { source: "pumpStart", hadWidgetEdit: false },
    ]
  ) {
    const { handler, calls } = await fixture({ editedTarget });
    assert((await handler(invoke({ job }))).status === 204);
    assert(
      calls.includes("push_had_widget_edit") &&
        calls.includes("push_activity_plan"),
    );
  }
});

Deno.test("SQL HMAC vector dispatches only its signed action and expires after 60 seconds", async () => {
  const expiry = 1800000000;
  const mac =
    "8875c20c432a921329ead7010f5953d9ec080b1a4ec93b91fad068f7e43888a6";
  let now = expiry - 60;
  const { handler, calls } = await fixture({ now: () => now * 1000 });
  const signed = (
    body: object,
    header: string = mac,
    until: number = expiry,
  ) => {
    const request = invoke(body, hook, until);
    request.headers.set("x-hook-secret", header);
    return handler(request);
  };
  assert(
    (await signed({ sweep: "pending" })).status === 204 &&
      calls.includes("push_pending"),
  );
  const count = calls.length;
  for (const body of [{ sweep: "dirty" }, { sweep: "channels" }, { job }]) {
    assert((await signed(body)).status === 401);
  }
  assert((await signed({ sweep: "pending" }, hook)).status === 401);
  assert((await signed({ sweep: "pending" }, mac, expiry - 1)).status === 401);
  now = expiry - 61;
  assert((await signed({ sweep: "pending" })).status === 401);
  now = expiry;
  assert((await signed({ sweep: "pending" })).status === 401);
  assert(calls.length === count);
});

Deno.test("concurrent job hooks and later replay do not duplicate sends", async () => {
  const { handler, calls } = await fixture();
  for (
    const result of await Promise.all([
      handler(invoke({ job })),
      handler(invoke({ job })),
    ])
  ) {
    assert(result.status === 204);
  }
  assert((await handler(invoke({ sweep: "dirty" }))).status === 204);
  assert(
    calls.filter((s) => s === "send").length === 1 &&
      calls.filter((s) => s === "push_activity_plan").length === 1,
  );
});

Deno.test("revoked delivery or ineligible lease sends nothing", async () => {
  for (
    const options of [{ validate: () => null }, { leaseUnavailable: true }]
  ) {
    const { handler, calls } = await fixture(options);
    assert((await handler(invoke({ job }))).status === 204);
    assert(!calls.includes("send") && !calls.includes("push_finish"));
  }
});

Deno.test("only explicit transient statuses permit another sweep attempt", async () => {
  for (
    const [status, reason, stored] of [
      [429, "TooManyRequests", "TooManyRequests"],
      [500, "InternalServerError", "InternalServerError"],
      [503, "ServiceUnavailable", "ServiceUnavailable"],
      [410, "Unregistered", "Unregistered"],
      [400, "BadDeviceToken", "BadDeviceToken"],
      [502, "synthetic-private-value", "Other"],
    ] as const
  ) {
    let first = true;
    const { handler, calls, results } = await fixture({
      upstream: () => {
        if (!first) return new Response();
        first = false;
        return Response.json({ reason }, { status });
      },
    });
    assert((await handler(invoke({ job }))).status === 204);
    assert((await handler(invoke({ sweep: "pending" }))).status === 204);
    assert(calls.includes("push_jobs"));
    assert(results[0].p_status === status && results[0].p_reason === stored);
    const retried = [429, 500, 503].includes(status);
    assert(results.length === (retried ? 2 : 1));
    if (retried) {
      assert(
        results[1].p_status === 200 &&
          calls.filter((s) => s === "push_activity_plan").length === 1,
      );
    }
  }
});

Deno.test("lost transport or acknowledgement never triggers a second send", async () => {
  for (const failFinish of [true, false]) {
    const { handler, calls, results } = await fixture({
      failFinish,
      upstream: () => {
        if (!failFinish) throw new Error("synthetic private URL");
        return new Response();
      },
    });
    const response = await handler(invoke({ job }));
    assert(
      response.status === (failFinish ? 503 : 204) &&
        await response.text() === "",
    );
    if (!failFinish) {
      assert(results[0].p_status === null && results[0].p_reason === null);
    }
    assert((await handler(invoke({ sweep: "pending" }))).status === 204);
    assert(calls.filter((s) => s === "send").length === 1);
  }
});
