import { createHandler } from "./index.ts";
import examples from "../../tests/examples/encrypted_log.json" with {
  type: "json",
};

function assert(ok: unknown): asserts ok {
  if (!ok) throw new Error("Unexpected widget summary result");
}

const project = "https://synthetic.supabase.invalid";
const env = (name: string) =>
  ({
    SUPABASE_URL: project,
    SUPABASE_SECRET_KEYS: JSON.stringify({
      default: "sb_secret_" + "synthetic",
    }),
  })[name];
const keyA = Uint8Array.from({ length: 32 }, (_, i) => i).toBase64({
  alphabet: "base64url",
  omitPadding: true,
});
const keyB = "_".repeat(42) + "8";
const hashA =
  "\\x630dcd2966c4336691125448bbb25b4ff412a49c732db2c8abc1b8581bd710dd";
const hashB =
  "\\xaf9613760f72635fbdb44a5a0a63c39f12af30f950a6ee5c971be188e89c4051";
const times = (t: number) => ({
  last_feed_at_ms: t,
  last_diaper_at_ms: null,
  nursing_since_ms: null,
  updated_at_ms: t + 1,
});
const request = (key?: string) =>
  new Request(`${project}/functions/v1/widget-summary?log_id=ignored`, {
    headers: key ? { "x-widget-key": key } : {},
  });

async function empty(response: Response, status: number) {
  assert(response.status === status);
  assert(response.headers.get("Cache-Control") === "no-store");
  assert(await response.text() === "");
}

Deno.test("returns only the key's four times; unknown and revoked keys get empty 401", async () => {
  const logs = new Map([[hashA, times(100)], [hashB, times(200)]]);
  const handle = createHandler(env, async (input, init) => {
    const rpc = new Request(input, init);
    assert(rpc.url === `${project}/rest/v1/rpc/read_widget`);
    assert(rpc.method === "POST");
    assert(
      !rpc.headers.has("x-widget-key") && !rpc.headers.has("Authorization"),
    );
    const body = await rpc.json();
    assert(Object.keys(body).join() === "key_hash");
    const row = logs.get(body.key_hash);
    return Response.json(row ? [{ ...row, nursing_by: "private" }] : []);
  });
  for (const [key, t] of [[keyA, 100], [keyB, 200]] as const) {
    const response = await handle(request(key));
    assert(
      response.status === 200 &&
        response.headers.get("Cache-Control") === "no-store",
    );
    assert(JSON.stringify(await response.json()) === JSON.stringify(times(t)));
  }
  await empty(await handle(request("A".repeat(43))), 401);
  logs.delete(hashA);
  await empty(await handle(request(keyA)), 401);
});

const content = {
  since_ms: 1000,
  day_ms: 500,
  feeds: 1,
  bottle_ml: 120.5,
  wet: 1,
  dirty: 0,
  marks: [
    { at_ms: 2000, kind: "bottle", side: null },
    { at_ms: 3000, kind: "nursing", side: "left" },
  ],
  feed: { at_ms: 2000, kind: "bottle", side: null, ml: 120.5 },
  diaper: { at_ms: 3000, kind: "wet" },
  estimate: { at_ms: 9000, from_min: 120 },
};
const reply = async (stored: unknown) => {
  const response = await createHandler(
    env,
    () => Promise.resolve(Response.json([{ ...times(100), content: stored }])),
  )(request(keyA));
  assert(
    response.status === 200 &&
      response.headers.get("Cache-Control") === "no-store",
  );
  return JSON.stringify(await response.json());
};

Deno.test("content goes out field by field; nothing else in the row does", async () => {
  const whole = JSON.stringify({ ...times(100), content });
  assert(await reply(content) === whole);
  const extra = { note: "n", name: "x", milk: "formula", growth: 4, pump: 1 };
  assert(
    await reply({
      ...content,
      ...extra,
      marks: content.marks.map((m) => ({ ...m, ...extra, id: phone })),
      feed: { ...content.feed, ...extra },
      diaper: { ...content.diaper, ...extra },
      estimate: { ...content.estimate, ...extra },
    }) === whole,
  );
  const empty = {
    ...content,
    marks: [],
    feed: null,
    diaper: null,
    estimate: null,
  };
  assert(
    await reply(empty) ===
      JSON.stringify({ ...times(100), content: empty }),
  );
});

Deno.test("a mark says what it adds for 12 hours, then only that it was", async () => {
  const hour = 60 * 60 * 1000;
  const at = (hours: number) => Date.now() - hours * hour;
  const bottle = { at_ms: at(1), kind: "bottle", side: null, ml: 0 };
  const diaper = {
    at_ms: at(11.9),
    kind: "diaper",
    side: null,
    diaper: "mixed",
  };
  const nursing = { at_ms: at(2), kind: "nursing", side: "left" };
  const answers = async (stored: unknown[], marks: unknown[]) =>
    assert(
      await reply({ ...content, marks: stored }) ===
        JSON.stringify({ ...times(100), content: { ...content, marks } }),
    );
  await answers([bottle, diaper, nursing], [bottle, diaper, nursing]);
  // Old by the time a widget asks, or on the wrong kind of entry.
  const { ml: _ml, ...onlyBottle } = { ...bottle, at_ms: at(12.1) };
  const { diaper: _kind, ...onlyDiaper } = { ...diaper, at_ms: at(30) };
  await answers([
    { ...onlyBottle, ml: 90 },
    { ...onlyDiaper, diaper: "wet" },
    { ...nursing, ml: 90, diaper: "wet" },
    { ...bottle, diaper: "wet", ml: null },
  ], [onlyBottle, onlyDiaper, nursing, {
    at_ms: bottle.at_ms,
    kind: "bottle",
    side: null,
  }]);
});

Deno.test("only true means complete; anything else is left out", async () => {
  const whole = (extra: object) =>
    JSON.stringify({ ...times(100), content: { ...content, ...extra } });
  assert(
    await reply({ ...content, complete: true }) === whole({ complete: true }),
  );
  for (const said of [false, "true", 1, null, {}]) {
    assert(await reply({ ...content, complete: said }) === whole({}));
  }
});

Deno.test("missing or damaged content leaves exactly the four times", async () => {
  const mark = content.marks[0];
  for (
    const stored of [
      null,
      undefined,
      "text",
      [],
      {},
      { ...content, feeds: null },
      { ...content, wet: "1" },
      { ...content, day_ms: 1.5 },
      { ...content, bottle_ml: "120" },
      { ...content, marks: null },
      { ...content, marks: [null] },
      { ...content, marks: [{ ...mark, kind: "pump" }] },
      { ...content, marks: [{ ...mark, side: "up" }] },
      { ...content, marks: [{ ...mark, ml: -1 }] },
      { ...content, marks: [{ ...mark, ml: "90" }] },
      { ...content, marks: [{ ...mark, diaper: "both" }] },
      { ...content, marks: Array(49).fill(mark) },
      { ...content, feed: { ...content.feed, kind: "growth" } },
      { ...content, feed: { ...content.feed, ml: "120" } },
      { ...content, diaper: { at_ms: 3000 } },
      { ...content, estimate: { at_ms: 9000 } },
    ]
  ) {
    assert(await reply(stored) === JSON.stringify(times(100)));
  }
});

Deno.test("missing, malformed and noncanonical keys never reach the database", async () => {
  let calls = 0;
  const handle = createHandler(env, () => {
    calls++;
    throw new Error();
  });
  for (
    const key of [
      undefined,
      keyA.slice(1),
      keyA + "=",
      "/".repeat(43),
      keyA.slice(0, -1) + "9",
    ]
  ) {
    await empty(await handle(request(key)), 401);
  }
  assert(calls === 0);
});

Deno.test("database errors and invalid times stay private", async () => {
  for (
    const upstream of [
      new Response("private database error", { status: 500 }),
      Response.json([{ ...times(100), last_feed_at_ms: "not a time" }]),
    ]
  ) {
    await empty(
      await createHandler(env, () => Promise.resolve(upstream))(request(keyA)),
      502,
    );
  }
});

// The answers the app's tests read too (encrypted_examples.test.sql has the database's side).
const widgetBox = "\\x01" + "dd".repeat(8220);
const askBox = (upstream: Response, version = "v=2") =>
  createHandler(env, async (input, init) => {
    const rpc = new Request(input, init);
    assert(rpc.url === `${project}/rest/v1/rpc/read_widget_box`);
    assert(rpc.headers.get("apikey") === "sb_secret_" + "synthetic");
    assert(
      !rpc.headers.has("x-widget-key") && !rpc.headers.has("Authorization"),
    );
    assert(
      JSON.stringify(await rpc.json()) === JSON.stringify({ key_hash: hashA }),
    );
    return upstream;
  })(
    new Request(`${project}/functions/v1/widget-summary?${version}`, {
      headers: { "x-widget-key": keyA },
    }),
  );

Deno.test("v=2 gives the newest upload and the box that covers it, as in the examples", async () => {
  const widget = examples.examples.filter((example) => "widget" in example);
  assert(widget.length === 5);
  for (const example of widget) {
    const { status } = example.widget!;
    const text = JSON.stringify(example.answer)
      .replace("<widget box>", JSON.stringify(widgetBox).slice(1, -1));
    const response = await askBox(
      // Until the switch the database refuses the function to everyone.
      status === 502
        ? Response.json({ code: "42501" }, { status: 403 })
        : Response.json(JSON.parse(text)),
    );
    if (status !== 200) {
      await empty(response, status);
      continue;
    }
    assert(response.status === 200);
    assert(response.headers.get("Cache-Control") === "no-store");
    assert(response.headers.get("Content-Type") === "application/json");
    assert(await response.text() === text);
  }
});

Deno.test("v=2 passes on nothing else, and no answer it can't trust", async () => {
  const whole = { upload_id: phone, uploaded_at_ms: 5, box: widgetBox };
  const answer = await askBox(Response.json({ ...whole, log_id: phone }));
  assert(await answer.text() === JSON.stringify(whole));
  for (
    const broken of [
      [],
      "text",
      {},
      { ...whole, upload_id: "1" },
      { ...whole, uploaded_at_ms: null },
      { ...whole, uploaded_at_ms: "5" },
      { ...whole, box: undefined },
      { ...whole, box: '{"feeds":1}' },
      { ...whole, box: widgetBox + "dd" },
      { ...whole, box: widgetBox.replace("x01", "x02") },
      { ...whole, upload_id: null },
    ]
  ) await empty(await askBox(Response.json(broken)), 502);
});

Deno.test("only v=2 asks for a box; every other question stays the old one", async () => {
  for (const version of ["", "v=1", "v=3", "v=02", "v="]) {
    const response = await createHandler(env, (input, init) => {
      assert(new Request(input, init).url.endsWith("/rpc/read_widget"));
      return Promise.resolve(Response.json([{ ...times(100), content }]));
    })(
      new Request(`${project}/functions/v1/widget-summary?${version}`, {
        headers: { "x-widget-key": keyA },
      }),
    );
    assert(
      await response.text() === JSON.stringify({ ...times(100), content }),
    );
  }
});

const phone = "00000000-0000-4000-8000-000000000001";
const otherPhone = "00000000-0000-4000-8000-000000000002";
const revoke = (id?: string, key?: string) =>
  new Request(`${project}/functions/v1/widget-summary`, {
    method: "DELETE",
    headers: {
      ...(id === undefined ? {} : { "x-device-id": id }),
      ...(key === undefined ? {} : { "x-widget-key": key }),
      Authorization: "******",
    },
  });

Deno.test("DELETE sends only device ID and digest; wrong, reused and revoked pairs do not match", async () => {
  const devices = new Map([[phone, hashA], [otherPhone, hashB]]);
  const handle = createHandler(env, async (input, init) => {
    const rpc = new Request(input, init);
    assert(rpc.url === `${project}/rest/v1/rpc/revoke_widget_device`);
    assert(rpc.method === "POST");
    assert(rpc.headers.get("apikey") === "sb_secret_" + "synthetic");
    assert(
      !rpc.headers.has("x-widget-key") && !rpc.headers.has("Authorization"),
    );
    const body = await rpc.json();
    assert(Object.keys(body).sort().join() === "device_id,key_hash");
    assert(body.key_hash === hashA || body.key_hash === hashB);
    return Response.json(
      devices.get(body.device_id) === body.key_hash &&
        devices.delete(body.device_id),
    );
  });
  await empty(await handle(revoke(phone, keyB)), 404);
  await empty(await handle(revoke(otherPhone, keyA)), 404);
  await empty(await handle(revoke(phone, keyA)), 204);
  await empty(await handle(revoke(phone, keyA)), 404);
  await empty(await handle(revoke(otherPhone, keyB)), 204);
});

Deno.test("DELETE rejects malformed credentials without a fetch; POST is still unsupported", async () => {
  let calls = 0;
  const handle = createHandler(env, () => {
    calls++;
    throw new Error();
  });
  await empty(await handle(revoke(phone)), 401);
  await empty(await handle(revoke(phone, keyA.slice(0, -1) + "9")), 401);
  await empty(await handle(revoke(undefined, keyA)), 400);
  await empty(await handle(revoke("not-a-uuid", keyA)), 400);
  const response = await handle(new Request(request(keyA), { method: "POST" }));
  assert(response.headers.get("Allow") === "GET, DELETE");
  await empty(response, 405);
  assert(calls === 0);
});

Deno.test("DELETE does not disclose RPC errors or accept a non-boolean response", async () => {
  for (
    const upstream of [
      new Response("private database error", { status: 500 }),
      Response.json([{ revoked: true }]),
    ]
  ) {
    await empty(
      await createHandler(env, () => Promise.resolve(upstream))(
        revoke(phone, keyA),
      ),
      502,
    );
  }
});
