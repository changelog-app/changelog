export const BUNDLE_ID = "com.kivarsha.changelog";
const ENDPOINTS = {
  production: {
    push: "https://api.push.apple.com",
    management: "https://api-manage-broadcast.push.apple.com:2196",
  },
  sandbox: {
    push: "https://api.sandbox.push.apple.com",
    management: "https://api-manage-broadcast.sandbox.push.apple.com:2195",
  },
} as const;
const CHANNELS = `1/apps/${BUNDLE_ID}/channels`;
const TIMEOUT_MS = 10_000;

const utf8 = new TextEncoder();
function base64url(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes)).replaceAll("+", "-").replaceAll(
    "/",
    "_",
  )
    .replace(/=+$/, "");
}

const curve = { name: "ECDSA", namedCurve: "P-256" };
const es256 = { name: "ECDSA", hash: "SHA-256" };

function importPrivateKey(privateKey: string, extractable: boolean) {
  const der = atob(
    privateKey.replace("-----BEGIN PRIVATE KEY-----", "")
      .replace("-----END PRIVATE KEY-----", "").replace(/\s/g, ""),
  );
  return crypto.subtle.importKey(
    "pkcs8",
    Uint8Array.from(der, (c) => c.charCodeAt(0)),
    curve,
    extractable,
    ["sign"],
  );
}

export async function signJWT(
  keyId: string,
  privateKey: string,
  claims: Record<string, unknown>,
): Promise<string> {
  const key = await importPrivateKey(privateKey, false);
  const encode = (obj: object) => base64url(utf8.encode(JSON.stringify(obj)));
  const input = `${encode({ alg: "ES256", kid: keyId })}.${encode(claims)}`;
  // WebCrypto already returns the JOSE r || s encoding, not ASN.1 DER.
  const sig = await crypto.subtle.sign(
    es256,
    key,
    utf8.encode(input),
  );
  return `${input}.${base64url(new Uint8Array(sig))}`;
}

interface ProviderConfig {
  teamId: string;
  keyId: string;
  privateKey: string;
  supabaseUrl: string;
  secretKey: string;
}

interface TokenRow {
  jwt: string;
  issued_at: string;
}

async function matchesCredentials(entry: TokenRow, config: ProviderConfig) {
  // Verify a cold isolate's cached token before it can hide a misconfigured deploy.
  try {
    const parts = entry.jwt.split(".");
    if (parts.length !== 3 || !parts.every((s) => /^[\w-]+$/.test(s))) {
      return false;
    }
    const [header, payload, sig] = parts;
    const decode = (s: string) =>
      Uint8Array.from(
        atob(s.replaceAll("-", "+").replaceAll("_", "/")),
        (c) => c.charCodeAt(0),
      );
    const json = (s: string) => JSON.parse(new TextDecoder().decode(decode(s)));
    const { alg, kid } = json(header);
    const { iss, iat } = json(payload);
    if (
      alg !== "ES256" || kid !== config.keyId || iss !== config.teamId ||
      iat !== Math.floor(Date.parse(entry.issued_at) / 1000)
    ) return false;
    const privateKey = await importPrivateKey(config.privateKey, true);
    const { x, y } = await crypto.subtle.exportKey("jwk", privateKey);
    const publicKey = await crypto.subtle.importKey(
      "jwk",
      { kty: "EC", crv: "P-256", x, y },
      curve,
      false,
      ["verify"],
    );
    return await crypto.subtle.verify(
      es256,
      publicKey,
      decode(sig),
      utf8.encode(`${header}.${payload}`),
    );
  } catch {
    return false;
  }
}

export function createProviderTokenCache(
  config: ProviderConfig,
  fetcher = fetch,
  now = Date.now,
): () => Promise<string> {
  const table = new URL("/rest/v1/apns_token_cache", config.supabaseUrl);
  let memory: TokenRow | undefined;
  let pending: Promise<string> | undefined;
  async function row(
    method: string,
    query: Record<string, string>,
    body?: object,
  ) {
    const url = new URL(table);
    url.search = new URLSearchParams({ select: "jwt,issued_at", ...query })
      .toString();
    const headers = new Headers({ apikey: config.secretKey });
    if (body) {
      headers.set("Content-Type", "application/json");
      headers.set(
        "Prefer",
        method === "POST"
          ? "resolution=ignore-duplicates,return=representation"
          : "return=representation",
      );
    }
    const res = await fetcher(url, {
      method,
      headers,
      body: JSON.stringify(body),
      redirect: "error",
      signal: AbortSignal.timeout(TIMEOUT_MS),
    });
    if (!res.ok) {
      await res.body?.cancel();
      throw new Error("Provider token cache unavailable");
    }
    const rows = await res.json();
    if (!Array.isArray(rows) || rows.length > 1) {
      throw new Error("Invalid provider token cache");
    }
    if (rows.length === 0) return undefined;
    const entry = rows[0];
    if (
      typeof entry?.jwt !== "string" || !entry.jwt ||
      typeof entry.issued_at !== "string" ||
      !Number.isFinite(Date.parse(entry.issued_at))
    ) {
      throw new Error("Invalid provider token cache");
    }
    return entry as TokenRow;
  }
  function fresh(entry: TokenRow): boolean {
    const age = now() - Date.parse(entry.issued_at);
    // Fail closed on clock skew instead of rotating a second time within 20 minutes.
    if (age < 0) throw new Error("Provider token timestamp in future");
    return age < 50 * 60_000;
  }
  const read = () => row("GET", { id: "eq.1" });
  async function reuse(entry: TokenRow) {
    if (!await matchesCredentials(entry, config)) {
      throw new Error("Provider token credentials do not match cache");
    }
    memory = entry;
    return entry.jwt;
  }
  async function load() {
    const old = await read();
    if (old && fresh(old)) return reuse(old);
    const iat = Math.floor(now() / 1000);
    const candidate = {
      jwt: await signJWT(config.keyId, config.privateKey, {
        iss: config.teamId,
        iat,
      }),
      issued_at: new Date(iat * 1000).toISOString(),
    };
    // Only the row accepted by Postgres can become a provider credential.
    const stored = old
      ? await row(
        "PATCH",
        { id: "eq.1", issued_at: `eq.${old.issued_at}` },
        candidate,
      )
      : await row("POST", { on_conflict: "id" }, { id: 1, ...candidate });
    const winner = stored ?? await read();
    if (!winner || !fresh(winner)) {
      throw new Error("Provider token cache has no fresh winner");
    }
    if (
      winner.jwt === candidate.jwt &&
      Date.parse(winner.issued_at) === iat * 1000
    ) {
      memory = winner;
      return winner.jwt;
    }
    return reuse(winner);
  }
  return async () => {
    if (memory && fresh(memory)) return memory.jwt;
    pending ??= load().finally(() => {
      pending = undefined;
    });
    return await pending;
  };
}

type ActivityUpdate = { kind: "update"; startedAtMs: number };
type ActivityEnd = {
  kind: "end";
  startedAtMs: number;
  endedAtMs: number;
  deleted?: boolean;
};
type ActivityStart = {
  kind: "start";
  startedAtMs: number;
  sessionID: string;
  byID: string;
  channelId: string;
};
type ActivityEvent = ActivityStart | ActivityUpdate | ActivityEnd;

const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
function isUUID(value: unknown): boolean {
  return typeof value === "string" && uuid.test(value);
}

function activityPayload(event: ActivityEvent, timestamp: number) {
  // Database JSON is untyped. Never copy text or objects through an allowed key.
  if (
    !Number.isSafeInteger(timestamp) ||
    !Number.isSafeInteger(event.startedAtMs) ||
    !["start", "update", "end"].includes(event.kind) ||
    (event.kind === "end" && !Number.isSafeInteger(event.endedAtMs)) ||
    (event.kind === "start" &&
      (!isUUID(event.sessionID) || !isUUID(event.byID) ||
        typeof event.channelId !== "string" || !event.channelId))
  ) throw new Error("Invalid Live Activity event");

  const aps = {
    timestamp,
    event: event.kind,
    "content-state": {
      startedAtMs: event.startedAtMs,
      endedAtMs: event.kind === "end" ? event.endedAtMs : null,
    },
  };
  if (event.kind === "end") {
    return {
      aps: {
        ...aps,
        "dismissal-date": event.deleted
          ? timestamp
          : Math.floor(event.endedAtMs / 1000) + 900,
      },
    };
  }
  const active = {
    ...aps,
    "stale-date": Math.floor(event.startedAtMs / 1000) + 3 * 3600,
    "relevance-score": 100,
  };
  if (event.kind === "update") return { aps: active };
  return {
    aps: {
      ...active,
      "attributes-type": "FeedTimerAttributes",
      attributes: { sessionID: event.sessionID, byID: event.byID },
      "input-push-channel": event.channelId,
      alert: { title: "Changelog", body: "Timer started" },
    },
  };
}

interface APNsRequest {
  path: string;
  method: "POST" | "DELETE";
  headers: Record<string, string>;
  payload?: object;
}
function device(
  token: string,
  type: string,
  headers: Record<string, string>,
  payload: object,
): APNsRequest {
  if (!/^[\da-f]+$/i.test(token)) throw new Error("Invalid device token");
  return {
    path: `3/device/${token}`,
    method: "POST",
    headers: {
      "apns-push-type": type,
      "apns-topic": type === "background"
        ? BUNDLE_ID
        : `${BUNDLE_ID}.push-type.${type}`,
      ...headers,
    },
    payload,
  };
}
export function background(token: string, nowSeconds: number) {
  return device(token, "background", {
    "apns-priority": "5",
    "apns-expiration": String(nowSeconds + 600),
  }, {
    aps: { "content-available": 1 },
  });
}
export function widgets(token: string) {
  return device(token, "widgets", {}, { aps: { "content-changed": true } });
}
export function activityToken(
  token: string,
  event: ActivityEvent,
  nowSeconds: number,
) {
  return device(token, "liveactivity", {
    "apns-priority": "10",
    "apns-expiration": String(nowSeconds + 600),
  }, activityPayload(event, nowSeconds));
}
export function channelCreate(): APNsRequest {
  return {
    path: CHANNELS,
    method: "POST",
    headers: {},
    payload: { "message-storage-policy": 1, "push-type": "LiveActivity" },
  };
}
export function channelDelete(channelId: string): APNsRequest {
  return {
    path: CHANNELS,
    method: "DELETE",
    headers: { "apns-channel-id": channelId },
  };
}
export function broadcast(
  channelId: string,
  event: ActivityUpdate | ActivityEnd,
  nowSeconds: number,
): APNsRequest {
  if (event.kind !== "update" && event.kind !== "end") {
    throw new Error("Invalid broadcast event");
  }
  return {
    path: `4/broadcasts/apps/${BUNDLE_ID}`,
    method: "POST",
    headers: {
      "apns-channel-id": channelId,
      "apns-push-type": "liveactivity",
      "apns-priority": "10",
      "apns-expiration": String(nowSeconds + 28800),
    },
    payload: activityPayload(event, nowSeconds),
  };
}

export async function sendAPNs(
  request: APNsRequest,
  jwt: string,
  fetcher = fetch,
  environment: keyof typeof ENDPOINTS = "production",
) {
  const management = request.path === CHANNELS;
  const origin = ENDPOINTS[environment][management ? "management" : "push"];
  const start = performance.now();
  const headers = new Headers(request.headers);
  headers.set("authorization", ["bearer", jwt].join(" "));
  if (request.payload) headers.set("content-type", "application/json");
  const response = await fetcher(`${origin}/${request.path}`, {
    method: request.method,
    headers,
    body: JSON.stringify(request.payload),
    redirect: "error",
    signal: AbortSignal.timeout(TIMEOUT_MS),
  });
  const channelId = request.method === "POST" && management &&
      response.status === 201
    ? response.headers.get("apns-channel-id")
    : null;
  let reason = "";
  if (!response.ok) {
    const error = await response.json().catch(() => null);
    reason = typeof error?.reason === "string" ? error.reason : "Unknown";
  } else {
    await response.body?.cancel();
  }
  return {
    status: response.status,
    reason,
    ms: Math.round(performance.now() - start),
    ...(channelId ? { channelId } : {}),
  };
}
