import {
  activityToken,
  background,
  broadcast,
  BUNDLE_ID,
  channelCreate,
  channelDelete,
  createProviderTokenCache,
  sendAPNs,
  signJWT,
  widgets,
} from "./apns.ts";

function assert(ok: unknown, message = "Assertion failed"): asserts ok {
  if (!ok) throw new Error(message);
}
function equal(actual: unknown, expected: unknown) {
  assert(JSON.stringify(actual) === JSON.stringify(expected));
}
async function keys() {
  const pair = await crypto.subtle.generateKey(
    { name: "ECDSA", namedCurve: "P-256" },
    true,
    ["sign", "verify"],
  );
  const der = new Uint8Array(
    await crypto.subtle.exportKey("pkcs8", pair.privateKey),
  );
  return {
    base64: btoa(String.fromCharCode(...der)),
    publicKey: pair.publicKey,
  };
}
function decodeJWT(part: string) {
  return Uint8Array.from(
    atob(part.replaceAll("-", "+").replaceAll("_", "/")),
    (c) => c.charCodeAt(0),
  );
}
function decodedClaims(part: string) {
  return JSON.parse(new TextDecoder().decode(decodeJWT(part)));
}

Deno.test("ES256 JWT signs its encoded header and arbitrary SIWA claims with raw r || s", async () => {
  const { base64, publicKey } = await keys();
  const boundary = (end: "BEGIN" | "END") => `-----${end} PRIVATE KEY-----`;
  const pem = [boundary("BEGIN"), ...base64.match(/.{1,64}/g)!, boundary("END")]
    .join("\n");
  const claims = {
    iss: "example-team",
    sub: BUNDLE_ID,
    iat: 100,
    exp: 700,
    aud: "https://appleid.apple.com",
  };
  const jwt = await signJWT("example-key", pem, claims);
  assert(/^[\w-]+\.[\w-]+\.[\w-]+$/.test(jwt));
  const [header, payload, signature] = jwt.split(".");
  equal(decodedClaims(header), { alg: "ES256", kid: "example-key" });
  equal(decodedClaims(payload), claims);
  assert(decodeJWT(signature).byteLength === 64);
  assert(
    await crypto.subtle.verify(
      { name: "ECDSA", hash: "SHA-256" },
      publicKey,
      decodeJWT(signature),
      new TextEncoder().encode(`${header}.${payload}`),
    ),
  );
});

for (const stage of ["empty", "stale"]) {
  Deno.test(`${stage} cache: concurrent isolates use the database winner across the 50-minute boundary`, async () => {
    const config = {
      teamId: "test-team",
      keyId: "test-key",
      privateKey: (await keys()).base64,
      supabaseUrl: "https://project.invalid",
      secretKey: "test-credential",
    };
    const lifetime = 50 * 60_000;
    let ms = 1_800_000_000_000;
    let stored = stage === "empty" ? undefined : {
      jwt: "previous",
      issued_at: new Date(ms - lifetime).toISOString().replace("Z", "+00:00"),
    };
    const starts = Promise.withResolvers<void>();
    let reads = 0, inserts = 0, patches = 0;
    const fetcher: typeof fetch = async (input, init) => {
      const url = new URL(input.toString());
      assert(url.pathname === "/rest/v1/apns_token_cache");
      const headers = new Headers(init?.headers);
      assert(
        headers.get("apikey") === config.secretKey &&
          init?.redirect === "error" && init.signal,
      );
      if (init.method === "GET") {
        assert(url.searchParams.get("id") === "eq.1");
        const snapshot = stored;
        if (++reads === 2) starts.resolve();
        await starts.promise;
        return Response.json(snapshot ? [snapshot] : []);
      }
      assert(headers.get("prefer")?.includes("return=representation"));
      const candidate = JSON.parse(String(init.body));
      equal(decodedClaims(candidate.jwt.split(".")[1]), {
        iss: config.teamId,
        iat: Math.floor(ms / 1000),
      });
      if (init.method === "POST") {
        inserts++;
        assert(
          candidate.id === 1 && url.searchParams.get("on_conflict") === "id",
        );
        assert(headers.get("prefer")?.includes("resolution=ignore-duplicates"));
        if (stored) return Response.json([]);
      } else {
        patches++;
        assert(
          init.method === "PATCH" && url.searchParams.get("id") === "eq.1",
        );
        if (url.searchParams.get("issued_at") !== `eq.${stored?.issued_at}`) {
          return Response.json([]);
        }
      }
      stored = { jwt: candidate.jwt, issued_at: candidate.issued_at };
      return Response.json([stored]);
    };
    const a = createProviderTokenCache(config, fetcher, () => ms);
    const b = createProviderTokenCache(config, fetcher, () => ms);
    const [first, second, third] = await Promise.all([a(), b(), a()]);
    assert(first === second && second === third && first === stored?.jwt);
    equal([reads, inserts, patches], stage === "empty" ? [3, 2, 0] : [3, 0, 2]);
    ms += lifetime - 1;
    assert(await a() === first && await b() === first && reads === 3);
    const cold = createProviderTokenCache(config, fetcher, () => ms);
    assert(await cold() === first);
    ms++;
    const next = await cold();
    assert(next !== first && next === stored?.jwt && await a() === next);
  });
}

Deno.test("fresh database JWT cannot mask changed credentials or an altered issuance timestamp", async () => {
  const iat = 1_800_000_000;
  const config = {
    keyId: "test-key",
    teamId: "test-team",
    privateKey: (await keys()).base64,
    supabaseUrl: "https://project.invalid",
    secretKey: "test-credential",
  };
  const jwt = await signJWT(config.keyId, config.privateKey, {
    iss: config.teamId,
    iat,
  });
  for (
    const [credentials, rowSeconds] of [
      [{ ...config, keyId: "changed-key-id" }, iat],
      [{ ...config, teamId: "changed-team" }, iat],
      [{ ...config, privateKey: (await keys()).base64 }, iat],
      [{ ...config, privateKey: "invalid" }, iat],
      [config, iat + 1],
    ] as const
  ) {
    const calls: string[] = [];
    const cached = createProviderTokenCache(credentials, (_url, init) => {
      calls.push(init!.method!);
      return Promise.resolve(
        Response.json([{
          jwt,
          issued_at: new Date(rowSeconds * 1000).toISOString(),
        }]),
      );
    }, () => (iat + 10) * 1000);
    await cached().then(() => {
      throw new Error("Unverified JWT returned");
    }, (error) => {
      assert(error.message === "Provider token credentials do not match cache");
    });
    equal(calls, ["GET"]);
  }
});

Deno.test("device builders select topics, expirations and privacy-safe activity fields", () => {
  const token = "0".repeat(64), now = 1767583570;
  const bg = background(token, now);
  equal(bg, {
    path: `3/device/${token}`,
    method: "POST",
    headers: {
      "apns-push-type": "background",
      "apns-topic": BUNDLE_ID,
      "apns-priority": "5",
      "apns-expiration": String(now + 600),
    },
    payload: { aps: { "content-available": 1 } },
  });
  equal(widgets(token).headers, {
    "apns-push-type": "widgets",
    "apns-topic": `${BUNDLE_ID}.push-type.widgets`,
  });
  equal(widgets(token).payload, { aps: { "content-changed": true } });
  const event = {
    kind: "start" as const,
    startedAtMs: (now - 10) * 1000,
    sessionID: crypto.randomUUID(),
    byID: crypto.randomUUID(),
    channelId: "test-channel",
    note: "must not send",
    side: "must not send",
  };
  const start = activityToken(token, event, now);
  equal(start.headers, {
    "apns-push-type": "liveactivity",
    "apns-topic": `${BUNDLE_ID}.push-type.liveactivity`,
    "apns-priority": "10",
    "apns-expiration": String(now + 600),
  });
  equal(start.payload, {
    aps: {
      timestamp: now,
      event: "start",
      "content-state": { startedAtMs: event.startedAtMs, endedAtMs: null },
      "stale-date": now - 10 + 3 * 3600,
      "relevance-score": 100,
      "attributes-type": "FeedTimerAttributes",
      attributes: { sessionID: event.sessionID, byID: event.byID },
      "input-push-channel": event.channelId,
      alert: { title: "Changelog", body: "Timer started" },
    },
  });
});

Deno.test("channel management, broadcast and starter updates share Live Activity semantics", () => {
  const channelId = "synthetic-channel", token = "00", now = 1767583570;
  const create = channelCreate(), remove = channelDelete(channelId);
  assert(
    create.method === "POST" && remove.method === "DELETE" &&
      !remove.payload,
  );
  equal(create.payload, {
    "message-storage-policy": 1,
    "push-type": "LiveActivity",
  });
  equal(remove.headers, { "apns-channel-id": channelId });
  for (const kind of ["update", "end"] as const) {
    const event = {
      kind,
      startedAtMs: now * 1000 - 20_000,
      endedAtMs: now * 1000,
    };
    const update = broadcast(channelId, event, now);
    equal(update.headers, {
      "apns-channel-id": channelId,
      "apns-push-type": "liveactivity",
      "apns-priority": "10",
      "apns-expiration": String(now + 28800),
    });
    equal(update.payload, activityToken(token, event, now).payload);
    const aps = JSON.parse(JSON.stringify(update.payload)).aps;
    equal(aps["content-state"], {
      startedAtMs: event.startedAtMs,
      endedAtMs: kind === "update" ? null : event.endedAtMs,
    });
    if (kind === "end") {
      assert(aps["dismissal-date"] === now + 900);
      const deleted = broadcast(
        channelId,
        { ...event, kind, deleted: true },
        now,
      );
      assert(
        JSON.parse(JSON.stringify(deleted.payload)).aps["dismissal-date"] ===
          now,
      );
    } else assert(aps["stale-date"] === now - 20 + 10800);
  }
});

Deno.test("transport routes channel management and delivery by environment; deployment defaults to production", async () => {
  for (
    const [environment, management, push] of [
      [
        undefined,
        "api-manage-broadcast.push.apple.com:2196",
        "api.push.apple.com",
      ],
      [
        "sandbox",
        "api-manage-broadcast.sandbox.push.apple.com:2195",
        "api.sandbox.push.apple.com",
      ],
    ] as const
  ) {
    const channels = `https://${management}/1/apps/${BUNDLE_ID}/channels`;
    const update = { kind: "update" as const, startedAtMs: 1000 };
    for (
      const [request, expected] of [
        [channelCreate(), channels],
        [channelDelete("synthetic"), channels],
        [
          broadcast("synthetic", update, 1),
          `https://${push}/4/broadcasts/apps/${BUNDLE_ID}`,
        ],
        [activityToken("aa", update, 1), `https://${push}/3/device/aa`],
      ] as const
    ) {
      await sendAPNs(request, "synthetic", (url) => {
        equal(url, expected);
        return Promise.resolve(new Response(null));
      }, environment);
    }
  }
});

Deno.test("transport authenticates, disallows redirects and reads channel ID only from a successful create", async () => {
  const channelId = "test-channel", jwt = "test-provider";
  const created = await sendAPNs(channelCreate(), jwt, (_url, init) => {
    const headers = new Headers(init?.headers);
    assert(headers.get("authorization") === ["bearer", jwt].join(" "));
    assert(init?.redirect === "error" && init.signal);
    equal(JSON.parse(String(init.body)), channelCreate().payload);
    return Promise.resolve(
      new Response(null, {
        status: 201,
        headers: { "apns-channel-id": channelId },
      }),
    );
  });
  assert(
    created.status === 201 && created.channelId === channelId &&
      created.ms >= 0,
  );
  const bad = await sendAPNs(
    background("00", 100),
    jwt,
    () =>
      Promise.resolve(Response.json({
        reason: "BadDeviceToken",
        unrelated: "private",
      }, { status: 400, headers: { "apns-channel-id": channelId } })),
  );
  assert(
    bad.status === 400 && bad.reason === "BadDeviceToken" && !bad.channelId &&
      !("unrelated" in bad),
  );
});
