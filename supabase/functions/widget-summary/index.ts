type Env = (name: string) => string | undefined;

function reply(status: number, body?: string) {
  return new Response(body, {
    status,
    headers: {
      "Cache-Control": "no-store",
      ...(body === undefined ? {} : { "Content-Type": "application/json" }),
      ...(status === 405 ? { Allow: "GET, DELETE" } : {}),
    },
  });
}

async function digest(key: string) {
  if (!/^[\w-]{43}$/.test(key)) return;
  const raw = atob(key.replaceAll("-", "+").replaceAll("_", "/"));
  // Reject nonzero padding bits rather than accepting aliases of the same key.
  if (
    btoa(raw).slice(0, -1).replaceAll("+", "-").replaceAll("/", "_") !== key
  ) {
    return;
  }
  const bytes = Uint8Array.from(raw, (c) => c.charCodeAt(0));
  const hash = new Uint8Array(await crypto.subtle.digest("SHA-256", bytes));
  return "\\x" +
    Array.from(hash, (b) => b.toString(16).padStart(2, "0")).join("");
}

export function createHandler(env: Env, fetcher = fetch) {
  return async (request: Request): Promise<Response> => {
    const revoke = request.method === "DELETE";
    if (request.method !== "GET" && !revoke) return reply(405);
    try {
      const key_hash = await digest(request.headers.get("x-widget-key") ?? "");
      if (!key_hash) return reply(401);
      const device_id = revoke ? request.headers.get("x-device-id") ?? "" : "";
      if (
        revoke &&
        !/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(device_id)
      ) return reply(400);
      const keys = JSON.parse(env("SUPABASE_SECRET_KEYS") ?? "{}");
      const apikey = keys && typeof keys === "object" && !Array.isArray(keys) &&
        Object.values(keys).find((key): key is string =>
          typeof key === "string" && key.startsWith("sb_secret_")
        );
      if (!apikey) return reply(500);
      const rpc = revoke ? "revoke_widget_device" : "read_widget_summary";
      const response = await fetcher(
        new URL(`/rest/v1/rpc/${rpc}`, env("SUPABASE_URL")),
        {
          method: "POST",
          headers: { apikey, "Content-Type": "application/json" },
          body: JSON.stringify(revoke ? { device_id, key_hash } : { key_hash }),
          redirect: "error",
          signal: AbortSignal.timeout(5_000),
        },
      );
      if (response.status !== 200) {
        await response.body?.cancel();
        return reply(502);
      }
      const rows = await response.json();
      if (revoke) {
        if (rows === true) return reply(204);
        if (rows === false) return reply(404);
        return reply(502);
      }
      if (!Array.isArray(rows) || rows.length > 1) return reply(502);
      if (!rows.length) return reply(401);
      const {
        last_feed_at_ms,
        last_diaper_at_ms,
        nursing_since_ms,
        updated_at_ms,
      } = rows[0];
      if (
        !Number.isSafeInteger(updated_at_ms) ||
        ![last_feed_at_ms, last_diaper_at_ms, nursing_since_ms].every((v) =>
          v === null || Number.isSafeInteger(v)
        )
      ) return reply(502);
      return reply(
        200,
        JSON.stringify({
          last_feed_at_ms,
          last_diaper_at_ms,
          nursing_since_ms,
          updated_at_ms,
        }),
      );
    } catch {
      return reply(502);
    }
  };
}

if (import.meta.main) Deno.serve(createHandler((name) => Deno.env.get(name)));
