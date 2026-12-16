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
} from "../_shared/apns.ts";

const zeroToken = "0".repeat(64);
const publicReasons = new Set([
  "BadDeviceToken",
  "BadTopic",
  "DeviceTokenNotForTopic",
  "TopicDisallowed",
  "BadChannelId",
  "BadRequest",
  "BadPushType",
  "ExpiredProviderToken",
  "Forbidden",
  "InvalidProviderToken",
  "MissingProviderToken",
  "Unregistered",
  "TooManyProviderTokenUpdates",
  "TooManyRequests",
  "InternalServerError",
  "ServiceUnavailable",
  "Shutdown",
  "invalid_grant",
  "invalid_client",
  "invalid_request",
  "unauthorized_client",
  "unsupported_grant_type",
]);

type Env = (name: string) => string | undefined;
type RequiredName =
  | "APPLE_TEAM_ID"
  | "APNS_KEY_ID"
  | "APNS_PRIVATE_KEY"
  | "SIWA_KEY_ID"
  | "SIWA_PRIVATE_KEY"
  | "SUPABASE_URL";
class MissingSecret extends Error {
  constructor(readonly variable: RequiredName) {
    super();
  }
}

async function authenticate(candidate: string | null, env: Env) {
  if (!candidate?.startsWith("sb_secret_")) return false;
  try {
    const keys: unknown = JSON.parse(env("SUPABASE_SECRET_KEYS") ?? "");
    if (!keys || typeof keys !== "object" || Array.isArray(keys)) return false;
    const digest = async (value: string) =>
      new Uint8Array(
        await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value)),
      );
    const supplied = await digest(candidate);
    for (const key of Object.values(keys)) {
      if (typeof key !== "string" || !key.startsWith("sb_secret_")) continue;
      const expected = await digest(key);
      let difference = 0;
      for (let i = 0; i < expected.length; i++) {
        difference |= supplied[i] ^ expected[i];
      }
      if (difference === 0) return true;
    }
  } catch {
    // Missing or malformed server configuration must fail closed.
  }
  return false;
}

export function createHandler(env: Env, fetcher: typeof fetch = fetch) {
  const required = (name: RequiredName) => {
    const value = env(name);
    if (!value) throw new MissingSecret(name);
    return value;
  };
  let tokenCache: ReturnType<typeof createProviderTokenCache> | undefined;

  return async (request: Request): Promise<Response> => {
    const secretKey = request.headers.get("apikey");
    if (!secretKey || !await authenticate(secretKey, env)) {
      return new Response(null, { status: 401 });
    }
    if (request.method !== "POST") {
      return new Response(null, { status: 405, headers: { Allow: "POST" } });
    }

    const lines: string[] = [];
    let passed = true;
    type Result = { status: number; reason: string };
    const probe = async (
      name: string,
      expectedStatus: number,
      expectedReason: string,
      run: () => Promise<Result>,
    ) => {
      const start = performance.now();
      let status = 0;
      let reason = "RequestFailed";
      try {
        const result = await run();
        status = result.status;
        // Control markers originate here, never from an upstream response.
        reason = result.reason;
      } catch (error) {
        if (error instanceof MissingSecret) reason = error.variable;
      }
      if (status !== expectedStatus || reason !== expectedReason) {
        passed = false;
      }
      lines.push(
        `${name} ${status} ${reason} ${Math.round(performance.now() - start)}`,
      );
    };
    const safeReason = (raw: unknown) =>
      typeof raw === "string" && publicReasons.has(raw) ? raw : "UnknownReason";
    let provider: Promise<string> | undefined;
    const send = async (build: ReturnType<typeof background>) => {
      tokenCache ??= createProviderTokenCache({
        teamId: required("APPLE_TEAM_ID"),
        keyId: required("APNS_KEY_ID"),
        privateKey: required("APNS_PRIVATE_KEY"),
        supabaseUrl: required("SUPABASE_URL"),
        secretKey,
      }, fetcher);
      const result = await sendAPNs(
        build,
        await (provider ??= tokenCache()),
        fetcher,
      );
      return {
        ...result,
        reason: result.reason === "" ? "-" : safeReason(result.reason),
      };
    };
    const now = Math.floor(Date.now() / 1000);
    const update = { kind: "update" as const, startedAtMs: now * 1000 };
    await probe(
      "device-background",
      400,
      "BadDeviceToken",
      () => send(background(zeroToken, now)),
    );
    await probe(
      "device-widgets",
      400,
      "BadDeviceToken",
      () => send(widgets(zeroToken)),
    );
    await probe(
      "device-liveactivity",
      400,
      "BadDeviceToken",
      () => send(activityToken(zeroToken, update, now)),
    );

    let channelId: string | undefined;
    try {
      await probe("channel-create", 201, "-", async () => {
        const result = await send(channelCreate());
        if (result.status === 201) {
          channelId = result.channelId;
          if (!channelId) return { status: 201, reason: "MissingChannelID" };
        }
        return result;
      });
      await probe(
        "channel-broadcast",
        200,
        "-",
        async () =>
          channelId
            ? await send(broadcast(channelId, update, now))
            : { status: 0, reason: "Skipped" },
      );
    } finally {
      await probe(
        "channel-delete",
        204,
        "-",
        async () =>
          channelId
            ? await send(channelDelete(channelId))
            : { status: 0, reason: "Skipped" },
      );
    }
    await probe("siwa-client-secret", 400, "invalid_grant", async () => {
      const iss = required("APPLE_TEAM_ID");
      const aud = "https://appleid.apple.com";
      const jwt = await signJWT(
        required("SIWA_KEY_ID"),
        required("SIWA_PRIVATE_KEY"),
        {
          iss,
          sub: BUNDLE_ID,
          aud,
          iat: now,
          exp: now + 300,
        },
      );
      const response = await fetcher(`${aud}/auth/token`, {
        method: "POST",
        redirect: "error",
        signal: AbortSignal.timeout(10_000),
        body: new URLSearchParams({
          client_id: BUNDLE_ID,
          client_secret: jwt,
          grant_type: "authorization_code",
          code: "synthetic-selftest-invalid-code",
        }),
      });
      const json = await response.json().catch(() => null);
      return { status: response.status, reason: safeReason(json?.error) };
    });
    return new Response(lines.join("\n") + "\n", {
      status: passed ? 200 : 502,
      headers: {
        "content-type": "text/plain; charset=utf-8",
        "cache-control": "no-store",
      },
    });
  };
}

if (import.meta.main) Deno.serve(createHandler((name) => Deno.env.get(name)));
