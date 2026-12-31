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

const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;

// An encrypted log: its newest upload, and the box a phone made for the widgets
// if it covers that one. Nobody here can open it.
function boxed(raw: unknown) {
  const { upload_id, uploaded_at_ms, box } = raw as Fields;
  const usable = upload_id === null
    ? uploaded_at_ms === null && box === null
    : typeof upload_id === "string" && uuid.test(upload_id) &&
      Number.isSafeInteger(uploaded_at_ms) &&
      (box === null ||
        (typeof box === "string" && /^\\x01[0-9a-f]{16440}$/.test(box)));
  if (usable) return { upload_id, uploaded_at_ms, box };
}

type Fields = Record<string, unknown>;

// Built from named fields only, so nothing else in the database can leave it.
// Unusable content is left out. The times still go.
function shown(raw: unknown) {
  const of = (value: unknown): Fields => {
    if (typeof value !== "object" || !value) throw new TypeError();
    return value as Fields;
  };
  const int = (value: unknown) => {
    if (!Number.isSafeInteger(value)) throw new TypeError();
    return value as number;
  };
  const amount = (value: unknown) => {
    if (!Number.isFinite(value)) throw new TypeError();
    return value as number;
  };
  const one = (value: unknown, allowed: string[]) => {
    if (!allowed.includes(value as string)) throw new TypeError();
    return value as string;
  };
  const volume = (value: unknown) => {
    if (amount(value) < 0) throw new TypeError();
    return value as number;
  };
  const maybe = <T>(value: unknown, read: (value: unknown) => T) =>
    value === null || value === undefined ? null : read(value);
  const side = (value: unknown) =>
    maybe(value, (v) => one(v, ["left", "right", "both"]));
  const diaperKind = (value: unknown) => one(value, ["wet", "dirty", "mixed"]);
  // A widget counts the last 12 hours. What an older entry was stays here.
  const counted = Date.now() - 12 * 60 * 60 * 1000;
  const mark = (value: unknown) => {
    const m = of(value);
    const at_ms = int(m.at_ms);
    const kind = one(m.kind, ["nursing", "bottle", "diaper"]);
    const ml = maybe(m.ml, volume);
    const diaper = maybe(m.diaper, diaperKind);
    return {
      at_ms,
      kind,
      side: side(m.side),
      // Left out if unknown: that isn't zero.
      ...(at_ms >= counted && {
        ...(kind === "bottle" && ml !== null && { ml }),
        ...(kind === "diaper" && diaper !== null && { diaper }),
      }),
    };
  };
  try {
    const { since_ms, day_ms, feeds, bottle_ml, wet, dirty, marks, ...last } =
      of(raw);
    const complete = last.complete === true;
    if (!Array.isArray(marks) || marks.length > 48) return;
    return {
      since_ms: int(since_ms),
      day_ms: int(day_ms),
      feeds: int(feeds),
      bottle_ml: amount(bottle_ml),
      wet: int(wet),
      dirty: int(dirty),
      marks: marks.map(mark),
      feed: maybe(last.feed, (value) => {
        const feed = of(value);
        return {
          at_ms: int(feed.at_ms),
          kind: one(feed.kind, ["nursing", "bottle"]),
          side: side(feed.side),
          ml: maybe(feed.ml, amount),
        };
      }),
      diaper: maybe(last.diaper, (value) => {
        const diaper = of(value);
        return {
          at_ms: int(diaper.at_ms),
          kind: diaperKind(diaper.kind),
        };
      }),
      estimate: maybe(last.estimate, (value) => {
        const estimate = of(value);
        return {
          at_ms: int(estimate.at_ms),
          from_min: int(estimate.from_min),
        };
      }),
      ...(complete && { complete }),
    };
  } catch {
    return;
  }
}

export function createHandler(env: Env, fetcher = fetch) {
  return async (request: Request): Promise<Response> => {
    const revoke = request.method === "DELETE";
    if (request.method !== "GET" && !revoke) return reply(405);
    try {
      const key_hash = await digest(request.headers.get("x-widget-key") ?? "");
      if (!key_hash) return reply(401);
      const device_id = revoke ? request.headers.get("x-device-id") ?? "" : "";
      if (revoke && !uuid.test(device_id)) return reply(400);
      const keys = JSON.parse(env("SUPABASE_SECRET_KEYS") ?? "{}");
      const apikey = keys && typeof keys === "object" && !Array.isArray(keys) &&
        Object.values(keys).find((key): key is string =>
          typeof key === "string" && key.startsWith("sb_secret_")
        );
      if (!apikey) return reply(500);
      const encrypted = !revoke &&
        new URL(request.url).searchParams.get("v") === "2";
      const rpc = revoke
        ? "revoke_widget_device"
        : encrypted
        ? "read_widget_box"
        : "read_widget";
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
      if (encrypted) {
        if (rows === null) return reply(401);
        const answer = boxed(rows);
        return answer ? reply(200, JSON.stringify(answer)) : reply(502);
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
          // Undefined leaves the field out: the reply builds through 2782 know.
          content: shown(rows[0].content),
        }),
      );
    } catch {
      return reply(502);
    }
  };
}

if (import.meta.main) Deno.serve(createHandler((name) => Deno.env.get(name)));
