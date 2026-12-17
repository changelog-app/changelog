import { APPLE_ID } from "../_shared/siwa.ts";
import { BUNDLE_ID } from "../_shared/apns.ts";
import { createHandler } from "./index.ts";

function assert(
  ok: unknown,
  message = "unexpected deletion result",
): asserts ok {
  if (!ok) throw new Error(message);
}
const project = "https://synthetic.supabase.invalid";
const account = "00000000-0000-4000-8000-000000000001";
const subject = "synthetic-apple-sub";
const session = ["Bearer", "synthetic.session.jwt"].join(" ");
const secretKey = "sb_secret_" + "synthetic-project";
const steps = [
  "get-user",
  "token",
  "revoke",
  "delete-logs",
  "delete-members",
  "delete-user",
];
const key = await crypto.subtle.generateKey(
  { name: "ECDSA", namedCurve: "P-256" },
  true,
  ["sign", "verify"],
);
const der = new Uint8Array(
  await crypto.subtle.exportKey("pkcs8", key.privateKey),
);
const env: Record<string, string> = {
  SUPABASE_URL: project,
  SUPABASE_SECRET_KEYS: JSON.stringify({ default: secretKey }),
  APPLE_TEAM_ID: "SYNTHETIC_TEAM",
  SIWA_KEY_ID: "SYNTHETIC_KEY_ID",
  SIWA_PRIVATE_KEY: btoa(String.fromCharCode(...der)),
};

const encode = (value: object) =>
  btoa(JSON.stringify(value)).replaceAll("+", "-").replaceAll("/", "_")
    .replaceAll("=", "");
const decode = (part: string) =>
  JSON.parse(atob(part.replaceAll("-", "+").replaceAll("_", "/")));
const code = "synthetic-one-time-code";
const refresh = "synthetic-refresh";
function invoke(
  authorization = session,
  body: unknown = { authorizationCode: code },
  method = "POST",
) {
  return new Request(`${project}/functions/v1/delete-account`, {
    method,
    headers: {
      Authorization: authorization,
      "Content-Type": "application/json",
    },
    body: method === "POST" ? JSON.stringify(body) : undefined,
  });
}

function fixture(
  replace?: (step: string, request: Request) => Response | undefined,
) {
  const calls: string[] = [];
  const logs: [string, number][] = [];
  const requests: Request[] = [];
  const user = {
    id: account,
    identities: [{
      provider: "apple",
      id: subject,
      identity_id: "synthetic-internal-id",
    }],
  };
  const claims = {
    sub: subject,
    iss: APPLE_ID,
    aud: BUNDLE_ID,
    exp: Math.floor(Date.now() / 1000) + 3600,
  };
  const tokens = (overrides = {}) => ({
    id_token: `${encode({ alg: "RS256" })}.${
      encode({ ...claims, ...overrides })
    }.synthetic`,
    refresh_token: refresh,
  });
  const routes: Record<string, [string, () => Response]> = {
    [`GET ${project}/auth/v1/user`]: ["get-user", () => Response.json(user)],
    [`POST ${APPLE_ID}/auth/token`]: ["token", () => Response.json(tokens())],
    [`POST ${APPLE_ID}/auth/revoke`]: ["revoke", () => new Response()],
    [`DELETE ${project}/rest/v1/logs?owner_id=eq.${account}`]: [
      "delete-logs",
      () => new Response(null, { status: 204 }),
    ],
    [`DELETE ${project}/rest/v1/members?user_id=eq.${account}`]: [
      "delete-members",
      () => new Response(null, { status: 204 }),
    ],
    [`DELETE ${project}/auth/v1/admin/users/${account}`]: [
      "delete-user",
      () => Response.json(user),
    ],
  };
  const handler = createHandler((name) => env[name], (input, init) => {
    const request = new Request(input, init);
    requests.push(request);
    const [step, response] = routes[`${request.method} ${request.url}`];
    calls.push(step);
    return Promise.resolve(replace?.(step, request) ?? response());
  }, (step, status) => logs.push([step, status]));
  return { calls, logs, requests, handler, tokens };
}

Deno.test("accepts only POST with a user JWT and just the authorization code", async () => {
  const { handler, requests } = fixture();
  for (const header of ["", secretKey, ["Bearer", secretKey].join(" ")]) {
    assert((await handler(invoke(header))).status === 401);
  }
  assert((await handler(invoke(session, {}, "GET"))).status === 405);
  for (
    const body of [null, {}, { authorizationCode: " " }, {
      authorizationCode: code,
      id: account,
    }]
  ) {
    assert((await handler(invoke(session, body))).status === 400);
  }
  assert(requests.length === 0);
});

Deno.test("only affirmative Auth user_not_found means local cleanup may finish", async () => {
  for (
    const [status, error, expected] of [
      [403, "user_not_found", 410],
      [401, "bad_jwt", 401],
      [403, "session_not_found", 401],
      [404, "not_found", 502],
      [503, "user_not_found", 502],
    ] as const
  ) {
    const { handler, calls } = fixture(() =>
      Response.json({ error_code: error }, { status })
    );
    assert((await handler(invoke())).status === expected);
    assert(calls.join() === "get-user");
  }
});

Deno.test("missing linked Apple identity, mismatched subject or incomplete tokens cannot revoke or delete", async () => {
  const withoutIdentity = fixture(() =>
    Response.json({
      id: account,
      identities: [{ provider: "email", id: subject }],
      user_metadata: { sub: subject, provider: "apple" },
    })
  );
  assert((await withoutIdentity.handler(invoke())).status === 403);
  assert(withoutIdentity.calls.join() === "get-user");
  const { tokens } = fixture();
  for (
    const [tokenResponse, expected] of [
      [tokens({ sub: "wrong-apple-account" }), 403],
      [tokens({ exp: 1 }), 403],
      [tokens({ aud: "wrong-app" }), 403],
      [{ refresh_token: refresh }, 403],
      [{ ...tokens(), refresh_token: "" }, 502],
    ] as const
  ) {
    const { handler, calls } = fixture((step) =>
      step === "token" ? Response.json(tokenResponse) : undefined
    );
    assert((await handler(invoke())).status === expected);
    assert(calls.join() === "get-user,token");
  }
});

Deno.test("Apple or database errors abort remaining deletes without disclosing response bodies", async () => {
  for (const step of steps.slice(1)) {
    const { handler, calls, logs } = fixture((current) =>
      current === step
        ? Response.json({ error: "invalid_grant", detail: code }, {
          status: 400,
        })
        : undefined
    );
    const response = await handler(invoke());
    assert(response.status === 502 && await response.text() === "");
    assert(calls.join() === steps.slice(0, steps.indexOf(step) + 1).join());
    assert(JSON.stringify(logs.at(-1)) === JSON.stringify([step, 400]));
  }
});

Deno.test("retry after partial erasure uses fresh authorization; lost final response recovers via get-user", async () => {
  let attempt = 0;
  const { handler, calls, requests } = fixture((step) => {
    if (step === "get-user") attempt++;
    if (step === "delete-members" && attempt === 1) {
      return new Response(null, { status: 503 });
    }
    if (step === "delete-user" && attempt === 2) {
      throw new Error("synthetic transport failure after deletion");
    }
    if (step === "get-user" && attempt === 3) {
      return Response.json({ code: "user_not_found" }, { status: 403 });
    }
  });
  for (const [i, expected] of [502, 502, 410].entries()) {
    const response = await handler(
      invoke(session, { authorizationCode: `${code}-${i}` }),
    );
    assert(response.status === expected);
  }
  assert(calls.join() === [...steps.slice(0, -1), ...steps, "get-user"].join());
  const exchanges = requests.filter((request) =>
    request.url === `${APPLE_ID}/auth/token`
  );
  for (const [i, request] of exchanges.entries()) {
    assert(
      new URLSearchParams(await request.text()).get("code") === `${code}-${i}`,
    );
  }
});

Deno.test("fresh code exchange binds the client and linked identity before scoped service-role erasure", async () => {
  const { handler, calls, requests, logs } = fixture();
  const response = await handler(invoke());
  assert(response.status === 204 && await response.text() === "");
  assert(calls.join() === steps.join());
  assert(logs.map(([step]) => step).join() === steps.join());
  const [lookup, exchange, revoke, ...admin] = requests;
  assert(
    lookup.headers.get("authorization") === session &&
      lookup.headers.get("apikey") === secretKey,
  );
  assert(
    admin.every((req) =>
      req.headers.get("apikey") === secretKey &&
      !req.headers.has("authorization")
    ),
  );
  for (const req of [exchange, revoke]) {
    assert(
      !req.headers.has("authorization") && !req.headers.has("apikey") &&
        req.redirect === "error",
    );
  }
  const form = new URLSearchParams(await exchange.text());
  assert(
    form.get("code") === code &&
      form.get("grant_type") === "authorization_code",
  );
  assert(form.get("client_id") === BUNDLE_ID);
  const [header, payload] = form.get("client_secret")!.split(".");
  assert(
    decode(header).alg === "ES256" && decode(header).kid === env.SIWA_KEY_ID,
  );
  const claims = decode(payload);
  assert(
    claims.iss === env.APPLE_TEAM_ID && claims.sub === BUNDLE_ID &&
      claims.aud === APPLE_ID,
  );
  assert(
    Number.isInteger(claims.iat) &&
      Math.abs(claims.iat - Date.now() / 1000) < 10 &&
      claims.exp - claims.iat === 300,
  );
  const revocation = new URLSearchParams(await revoke.text());
  assert(
    revocation.get("client_id") === BUNDLE_ID &&
      revocation.get("client_secret") === form.get("client_secret"),
  );
  assert(
    revocation.get("token") === refresh &&
      revocation.get("token_type_hint") === "refresh_token",
  );
});
