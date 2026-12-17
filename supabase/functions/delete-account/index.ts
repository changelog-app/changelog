import { BUNDLE_ID } from "../_shared/apns.ts";
import { APPLE_ID, signClientSecret } from "../_shared/siwa.ts";

type Env = (name: string) => string | undefined;
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const compactJWT = /^[\w-]+\.[\w-]+\.[\w-]+$/;
const reply = (status: number) =>
  new Response(null, {
    status,
    headers: {
      "Cache-Control": "no-store",
      ...(status === 405 ? { Allow: "POST" } : {}),
    },
  });

// Only called with the token response from Apple's fixed HTTPS endpoint.
// Never trust a subject or an ID token supplied by the app.
function appleSubject(token: unknown, now: number): string | undefined {
  if (typeof token !== "string" || !compactJWT.test(token)) return;
  const claims = JSON.parse(
    atob(token.split(".")[1].replaceAll("-", "+").replaceAll("_", "/")),
  );
  if (
    claims?.iss === APPLE_ID && claims.aud === BUNDLE_ID &&
    Number.isSafeInteger(claims.exp) && claims.exp > now &&
    typeof claims.sub === "string" && claims.sub.length > 0
  ) return claims.sub;
}

export function createHandler(
  env: Env,
  fetcher = fetch,
  log: (step: string, status: number) => void = console.info,
) {
  const required = (name: string) => {
    const value = env(name);
    if (!value) throw new Error();
    return value;
  };
  const send = async (step: string, url: URL | string, init: RequestInit) => {
    const response = await fetcher(url, {
      ...init,
      redirect: "error",
      signal: AbortSignal.timeout(10_000),
    });
    log(step, response.status);
    return response;
  };
  return async (request: Request): Promise<Response> => {
    if (request.method !== "POST") return reply(405);
    const authorization = request.headers.get("Authorization") ?? "";
    const [scheme, jwt, extra] = authorization.split(" ");
    if (
      scheme.toLowerCase() !== "bearer" || !jwt || extra !== undefined ||
      !compactJWT.test(jwt)
    ) {
      return reply(401);
    }
    const body = await request.json().catch(() => null);
    if (
      typeof body?.authorizationCode !== "string" ||
      !body.authorizationCode.trim() || body.authorizationCode.length > 4096 ||
      Object.keys(body).length !== 1
    ) return reply(400);

    try {
      const base = required("SUPABASE_URL");
      const keys = JSON.parse(required("SUPABASE_SECRET_KEYS"));
      if (!keys || typeof keys !== "object" || Array.isArray(keys)) {
        return reply(500);
      }
      const apikey = Object.values(keys).find((key): key is string =>
        typeof key === "string" && key.startsWith("sb_secret_")
      );
      if (!apikey) return reply(500);
      const auth = await send("get-user", new URL("/auth/v1/user", base), {
        headers: { apikey, Authorization: authorization },
      });
      if (auth.status !== 200) {
        if ([401, 403, 404].includes(auth.status)) {
          const error = await auth.json().catch(() => null);
          if (
            (auth.status === 403 || auth.status === 404) &&
            (error?.error_code ?? error?.code) === "user_not_found"
          ) return reply(410);
          return reply(auth.status === 404 ? 502 : 401);
        }
        return reply(502);
      }
      const user = await auth.json();
      if (typeof user?.id !== "string" || !uuid.test(user.id)) {
        return reply(502);
      }
      const identities: { provider?: string; id?: string }[] =
        Array.isArray(user.identities) ? user.identities : [];
      const appleIDs = identities.filter((identity) =>
        identity?.provider === "apple" && typeof identity.id === "string" &&
        identity.id
      ).map((identity) => identity.id);
      if (!appleIDs.length) return reply(403);

      const now = Math.floor(Date.now() / 1000);
      const client_secret = await signClientSecret(
        required("APPLE_TEAM_ID"),
        required("SIWA_KEY_ID"),
        required("SIWA_PRIVATE_KEY"),
        now,
      );
      const apple = (
        step: "token" | "revoke",
        fields: Record<string, string>,
      ) =>
        send(step, `${APPLE_ID}/auth/${step}`, {
          method: "POST",
          body: new URLSearchParams({
            client_id: BUNDLE_ID,
            client_secret,
            ...fields,
          }),
        });
      const exchange = await apple("token", {
        grant_type: "authorization_code",
        code: body.authorizationCode,
      });
      if (exchange.status !== 200) return reply(502);
      const tokens = await exchange.json();
      const subject = appleSubject(tokens?.id_token, now);
      if (!subject || !appleIDs.includes(subject)) return reply(403);
      if (
        typeof tokens.refresh_token !== "string" || !tokens.refresh_token.trim()
      ) return reply(502);
      const revoked = await apple("revoke", {
        token: tokens.refresh_token,
        token_type_hint: "refresh_token",
      });
      if (revoked.status !== 200) return reply(502);

      // Members cascade to devices and activity tokens. Deleting the auth user
      // cascades to consumed invites; clearing consumed_by would reopen them.
      for (
        const [table, column] of [["logs", "owner_id"], ["members", "user_id"]]
      ) {
        const url = new URL(`/rest/v1/${table}`, base);
        url.searchParams.set(column, `eq.${user.id}`);
        const result = await send(`delete-${table}`, url, {
          method: "DELETE",
          headers: { apikey, Prefer: "return=minimal" },
        });
        if (result.status !== 204) return reply(502);
      }
      const deleted = await send(
        "delete-user",
        new URL(`/auth/v1/admin/users/${user.id}`, base),
        { method: "DELETE", headers: { apikey } },
      );
      return reply(deleted.status === 200 ? 204 : 502);
    } catch {
      return reply(502);
    }
  };
}

if (import.meta.main) Deno.serve(createHandler((name) => Deno.env.get(name)));
