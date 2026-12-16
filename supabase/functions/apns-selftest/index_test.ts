import { createHandler } from "./index.ts";

function assert(ok: unknown, message = "unexpected probe result"): asserts ok {
  if (!ok) throw new Error(message);
}
const projectKey = "sb_secret_" + "synthetic-project-key";
const invoke = (
  headers: HeadersInit = { apikey: projectKey },
  method = "POST",
) =>
  new Request("https://example.invalid/functions/v1/apns-selftest", {
    method,
    headers,
  });

Deno.test("only configured project secret keys authorize probes", async () => {
  const keys = JSON.stringify({ default: projectKey });
  for (
    const [config, headers] of [
      [keys, {}],
      [keys, { Authorization: ["Bearer", projectKey].join(" ") }],
      [keys, { apikey: "sb_secret_wrong" }],
      [keys, { apikey: "sb_publishable_wrong" }],
      ["not JSON", { apikey: projectKey }],
      [JSON.stringify([projectKey]), { apikey: projectKey }],
      [undefined, { apikey: projectKey }],
    ] as [string | undefined, HeadersInit][]
  ) {
    const reads: string[] = [];
    let fetched = false;
    const handler = createHandler((name) => {
      reads.push(name);
      return config;
    }, () => {
      fetched = true;
      throw new Error();
    });
    const response = await handler(invoke(headers));
    assert(response.status === 401 && await response.text() === "");
    assert(!fetched && reads.every((name) => name === "SUPABASE_SECRET_KEYS"));
  }
});

async function fixture(scenario: "pass" | "throw" | "no-id" | "untrusted") {
  const key = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const pkcs8 = new Uint8Array(
    await crypto.subtle.exportKey("pkcs8", key.privateKey),
  );
  const body = btoa(String.fromCharCode(...pkcs8)).match(/.{1,64}/g)!;
  const pem = [
    "-----BEGIN PRIVATE KEY-----",
    ...body,
    "-----END PRIVATE KEY-----",
  ].join("\n");
  const values: Record<string, string> = {
    SUPABASE_SECRET_KEYS: JSON.stringify({ rotated: projectKey }),
    APPLE_TEAM_ID: "SYNTHETIC_TEAM",
    APNS_KEY_ID: "SYNTHETIC_APNS_ID",
    APNS_PRIVATE_KEY: pem,
    SIWA_KEY_ID: "SYNTHETIC_SIWA_ID",
    SIWA_PRIVATE_KEY: pem,
    SUPABASE_URL: "https://example.supabase.co",
  };
  const channel = "synthetic-private-channel";
  const operations: string[] = [];
  let form = new URLSearchParams();
  const handler = createHandler((name) => values[name], async (input, init) => {
    const request = new Request(input, init);
    const url = new URL(request.url);
    if (url.hostname === "example.supabase.co") {
      if (request.method === "GET") return Response.json([]);
      return Response.json([await request.json()], { status: 201 });
    }
    if (
      url.hostname === "appleid.apple.com" && url.pathname === "/auth/token"
    ) {
      operations.push("siwa");
      form = new URLSearchParams(await request.text());
      return Response.json({
        error: scenario === "untrusted" ? channel : "invalid_grant",
      }, { status: 400 });
    }
    if (url.pathname === `/3/device/${"0".repeat(64)}`) {
      operations.push(request.headers.get("apns-push-type") ?? "");
      return Response.json({
        reason: scenario === "untrusted" ? channel : "BadDeviceToken",
      }, { status: 400 });
    }
    if (url.pathname.endsWith("/channels") && request.method === "POST") {
      operations.push("create");
      return new Response(null, {
        status: 201,
        headers: scenario === "no-id" ? {} : { "apns-channel-id": channel },
      });
    }
    if (request.headers.get("apns-channel-id") === channel) {
      if (url.pathname.startsWith("/4/broadcasts/")) {
        operations.push("update");
        if (scenario === "throw") throw new Error(channel);
        return new Response(null, { status: 200 });
      }
      if (request.method === "DELETE") {
        operations.push("delete");
        return new Response(null, { status: 204 });
      }
    }
    throw new Error("unexpected request");
  });
  const response = await handler(invoke());
  const text = await response.text();
  assert(
    ![channel, projectKey, pem, ...Object.values(values)].some((value) =>
      text.includes(value)
    ),
  );
  const lines = text.trimEnd().split("\n").map((line) => {
    assert(/^[a-z-]+ \d+ [a-zA-Z_-]+ \d+$/.test(line));
    return line.slice(0, line.lastIndexOf(" "));
  });
  return { status: response.status, lines, operations, form };
}

Deno.test("all seven proofs pass; SIWA uses a short-lived client secret and dummy code", async () => {
  const { status, lines, operations, form } = await fixture("pass");
  assert(status === 200);
  assert(
    lines.join("\n") === [
      "device-background 400 BadDeviceToken",
      "device-widgets 400 BadDeviceToken",
      "device-liveactivity 400 BadDeviceToken",
      "channel-create 201 -",
      "channel-broadcast 200 -",
      "channel-delete 204 -",
      "siwa-client-secret 400 invalid_grant",
    ].join("\n"),
  );
  assert(
    operations.join() ===
      "background,widgets,liveactivity,create,update,delete,siwa",
  );
  const jwt = form.get("client_secret")!.split(".");
  const decode = (part: string) =>
    JSON.parse(atob(part.replaceAll("-", "+").replaceAll("_", "/")));
  const claims = decode(jwt[1]);
  assert(decode(jwt[0]).kid === "SYNTHETIC_SIWA_ID");
  assert(
    claims.sub === "com.kivarsha.changelog" &&
      form.get("client_id") === claims.sub,
  );
  assert(
    claims.iss === "SYNTHETIC_TEAM" &&
      claims.aud === "https://appleid.apple.com",
  );
  assert(
    claims.exp - claims.iat === 300 &&
      form.get("grant_type") === "authorization_code",
  );
  assert(form.get("code") === "synthetic-selftest-invalid-code");
});

Deno.test("broadcast exception cannot skip deletion or leak channel ID", async () => {
  const { lines, status, operations } = await fixture("throw");
  assert(status === 502 && lines.length === 7);
  assert(lines.includes("channel-broadcast 0 RequestFailed"));
  assert(operations.slice(-3).join() === "update,delete,siwa");
});

Deno.test("201 without channel ID fails creation and skips channel use", async () => {
  const { lines, status, operations } = await fixture("no-id");
  assert(
    status === 502 && lines.includes("channel-create 201 MissingChannelID"),
  );
  assert(
    lines.includes("channel-broadcast 0 Skipped") &&
      lines.includes("channel-delete 0 Skipped"),
  );
  assert(!operations.includes("update") && !operations.includes("delete"));
});

Deno.test("unrecognized remote reasons never enter output", async () => {
  const { status, lines } = await fixture("untrusted");
  assert(status === 502 && lines.includes("device-widgets 400 UnknownReason"));
  assert(lines.includes("siwa-client-secret 400 UnknownReason"));
});

Deno.test("missing secrets report variable names; GET never starts probes", async () => {
  const handler = createHandler((name) =>
    ({
      SUPABASE_SECRET_KEYS: JSON.stringify({ default: projectKey }),
      APPLE_TEAM_ID: "synthetic",
    })[name], () => {
    throw new Error("unexpected fetch");
  });
  assert((await handler(invoke({ apikey: projectKey }, "GET"))).status === 405);
  const result = await handler(invoke());
  const text = await result.text();
  assert(result.status === 502);
  assert(
    text.includes("device-background 0 APNS_KEY_ID ") &&
      text.includes("siwa-client-secret 0 SIWA_KEY_ID "),
  );
});
