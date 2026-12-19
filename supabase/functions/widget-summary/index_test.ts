import { createHandler } from "./index.ts";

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
    assert(rpc.url === `${project}/rest/v1/rpc/read_widget_summary`);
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
