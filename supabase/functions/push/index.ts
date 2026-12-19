import {
  activityToken,
  broadcast,
  channelCreate,
  channelDelete,
  createProviderTokenCache,
  sendAPNs,
} from "../_shared/apns.ts";
import { type Kind, payload } from "./payloads.ts";
import { activityRoot, plan, type PushEvent, targetID, uuid } from "./plan.ts";
import { projectSessions, type SessionEvent } from "./session.ts";

type Env = (name: string) => string | undefined;
type Lease = {
  lease: string;
  planned: boolean;
  log_id: string;
  line: string | null;
};
type LiveKind =
  | "channel_create"
  | "channel_delete"
  | "la_start"
  | "la_update"
  | "la_end";
type Claim = { id: number; kind: Kind | LiveKind };
interface LiveTarget {
  token: string | null;
  channel: string | null;
  session: string;
  by: string;
  start: number;
  end: number;
  deleted: boolean;
}

function liveRequest(kind: LiveKind, dest: LiveTarget, now: number) {
  if (kind === "channel_create") return channelCreate();
  if (kind === "channel_delete") return channelDelete(dest.channel!);
  if (kind === "la_start") {
    return activityToken(dest.token!, {
      kind: "start",
      startedAtMs: dest.start,
      sessionID: dest.session,
      byID: dest.by,
      channelId: dest.channel!,
    }, now);
  }
  const event = kind === "la_end"
    ? {
      kind: "end" as const,
      startedAtMs: dest.start,
      endedAtMs: dest.end,
      deleted: dest.deleted,
    }
    : { kind: "update" as const, startedAtMs: dest.start };
  return dest.token
    ? activityToken(dest.token, event, now)
    : broadcast(dest.channel!, event, now);
}
const reasons = new Set([
  "BadDeviceToken",
  "ChannelNotRegistered",
  "Unregistered",
  "DeviceTokenNotForTopic",
  "BadTopic",
  "TopicDisallowed",
  "BadPushType",
  "BadPriority",
  "BadExpirationDate",
  "BadPayload",
  "PayloadEmpty",
  "PayloadTooLarge",
  "Forbidden",
  "MissingProviderToken",
  "ExpiredProviderToken",
  "InvalidProviderToken",
  "TooManyProviderTokenUpdates",
  "TooManyRequests",
  "InternalServerError",
  "ServiceUnavailable",
  "Shutdown",
]);

type Action = { job: string } | { sweep: "pending" | "dirty" | "channels" };

async function readAction(request: Request): Promise<Action | undefined> {
  // The action must be parsed before checking its MAC. Bound untrusted input.
  const reader = request.body?.getReader();
  if (!reader) return;
  const bytes = new Uint8Array(256);
  let length = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      if (length + value.length > bytes.length) {
        await reader.cancel();
        return;
      }
      bytes.set(value, length);
      length += value.length;
    }
    const body = JSON.parse(
      new TextDecoder().decode(bytes.subarray(0, length)),
    );
    if (!body || Object.keys(body).length !== 1) return;
    if (
      typeof body.job === "string" && uuid.test(body.job) &&
      body.job === body.job.toLowerCase()
    ) {
      return { job: body.job };
    }
    if (
      body.sweep === "pending" || body.sweep === "dirty" ||
      body.sweep === "channels"
    ) {
      return { sweep: body.sweep };
    }
  } catch {
    return;
  } finally {
    reader.releaseLock();
  }
}

async function verified(
  mac: string,
  expiry: string,
  action: Action,
  secret: string,
) {
  const utf8 = new TextEncoder();
  const key = await crypto.subtle.importKey(
    "raw",
    utf8.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["verify"],
  );
  const command = "job" in action
    ? `job:${action.job}`
    : `sweep:${action.sweep}`;
  const signature = Uint8Array.from(
    mac.match(/../g)!,
    (pair) => parseInt(pair, 16),
  );
  return await crypto.subtle.verify(
    "HMAC",
    key,
    signature,
    utf8.encode(`push:v1\n${expiry}\n${command}`),
  );
}

function connect(env: Env, fetcher: typeof fetch) {
  const required = (name: string) => {
    const value = env(name);
    if (!value) throw new Error("Missing configuration");
    return value;
  };
  const base = required("SUPABASE_URL");
  const keys = JSON.parse(required("SUPABASE_SECRET_KEYS"));
  const apikey = keys && typeof keys === "object" && !Array.isArray(keys) &&
    Object.values(keys).find((key): key is string =>
      typeof key === "string" && key.startsWith("sb_secret_")
    );
  if (!apikey) throw new Error("Missing service key");
  const provider = createProviderTokenCache({
    teamId: required("APPLE_TEAM_ID"),
    keyId: required("APNS_KEY_ID"),
    privateKey: required("APNS_PRIVATE_KEY"),
    supabaseUrl: base,
    secretKey: apikey,
  }, fetcher);

  async function rest<T>(
    url: URL,
    body?: object,
    method = body ? "POST" : "GET",
  ): Promise<T> {
    const response = await fetcher(url, {
      method,
      headers: { apikey, "Content-Type": "application/json" },
      body: JSON.stringify(body),
      redirect: "error",
      signal: AbortSignal.timeout(10_000),
    });
    if (!response.ok) {
      await response.body?.cancel();
      throw new Error("Push store unavailable");
    }
    return (response.status === 204 ? null : await response.json()) as T;
  }
  const rpc = <T>(name: string, args: object = {}) =>
    rest<T>(new URL(`/rest/v1/rpc/${name}`, base), args);

  async function run(p_job: string) {
    const job = await rpc<Lease | null>("push_lease", { p_job });
    if (!job) return;
    const lease = { p_job, p_lease: job.lease };
    if (!job.planned) {
      const event: PushEvent = JSON.parse(job.line!);
      const target = targetID(event);
      let referenced: PushEvent | undefined;
      if (target) {
        const url = new URL("/rest/v1/events", base);
        url.search = new URLSearchParams({
          select: event.type === "stopUndone" ? "type,line" : "type",
          log_id: `eq.${job.log_id}`,
          id: `eq.${target}`,
        }).toString();
        const rows = await rest<{ type: string; line?: string }[]>(url);
        referenced = rows[0]?.line ? JSON.parse(rows[0].line) : rows[0];
      }
      const { force, widget } = plan(event, referenced?.type);
      // A note reclassified as a feed still needs a widget wake when deleted.
      const wakeWidget = widget || (event.type === "correction" &&
        target !== undefined &&
        await rpc<boolean>("push_had_widget_edit", {
          p_log: job.log_id,
          p_target: target,
        }));
      const args = {
        ...lease,
        p_force: force,
        p_widget: wakeWidget,
      };
      const root = activityRoot(event, referenced);
      if (root) {
        const history = await rpc<string[]>("push_activity_history", {
          p_log: job.log_id,
          p_root: root,
        });
        const session = projectSessions(
          history.map((line): SessionEvent => JSON.parse(line)),
          Date.now(),
        ).find((s) => s.id === root && s.kind === "nursing");
        await rpc("push_activity_plan", {
          ...args,
          p_root: root,
          p_count: history.length,
          p_start: session?.start ?? null,
          p_end: session?.end ?? null,
          p_reopen: session?.reopen?.id ?? null,
          p_previous_end: session?.reopen?.previousEnd ?? null,
        });
      } else {
        await rpc("push_plan", args);
      }
    }
    // Load credentials before claiming. A cache outage cannot consume an attempt.
    const jwt = await provider();
    for (;;) {
      const claim = await rpc<Claim | null>("push_claim", lease);
      if (!claim) return;
      const attempt = { p_id: claim.id, p_lease: job.lease };
      const silent = claim.kind === "background" || claim.kind === "widget";
      const dest = silent
        ? await rpc<string | null>("push_validate", attempt)
        : await rpc<LiveTarget | null>("push_activity_validate", attempt);
      if (!dest) continue;

      let status: number | null = null;
      let reason: string | null = null;
      let channel: string | null = null;
      try {
        const now = Math.floor(Date.now() / 1000);
        const request = silent
          ? payload(claim.kind as Kind, dest as string, now)
          : liveRequest(claim.kind as LiveKind, dest as LiveTarget, now);
        const result = await sendAPNs(request, jwt, fetcher);
        status = result.status;
        channel = result.channelId ?? null;
        if (result.reason) {
          reason = reasons.has(result.reason) ? result.reason : "Other";
        }
      } catch {
        // APNs may have accepted the send before the connection failed.
      }
      // Do not catch a failed acknowledgement and attempt another send.
      await rpc(silent ? "push_finish" : "push_activity_finish", {
        ...attempt,
        p_status: status,
        p_reason: reason,
        ...(!silent && { p_channel: channel }),
      });
    }
  }
  async function sweep(kind: "dirty" | "pending" | "channels") {
    if (kind === "pending") {
      const url = new URL("/rest/v1/push_jobs", base);
      url.searchParams.set(
        "created_at",
        `lt.${new Date(Date.now() - 86_400_000).toISOString()}`,
      );
      await rest(url, undefined, "DELETE");
    }
    return await rpc<string[]>(`push_${kind}`);
  }
  return { run, sweep };
}

export function createHandler(
  env: Env,
  fetcher: typeof fetch = fetch,
  now = Date.now,
) {
  let worker: ReturnType<typeof connect> | undefined;
  const reply = (status: number) =>
    new Response(null, {
      status,
      headers: {
        "Cache-Control": "no-store",
        ...(status === 405 ? { Allow: "POST" } : {}),
      },
    });
  return async (request: Request): Promise<Response> => {
    try {
      if (request.method !== "POST") return reply(405);
      const mac = request.headers.get("x-hook-secret") ?? "";
      const expiry = request.headers.get("x-hook-expiry") ?? "";
      const secret = env("PUSH_HOOK_SECRET");
      const fresh = () => {
        const remaining = Number(expiry) - Math.floor(now() / 1000);
        return remaining > 0 && remaining <= 60;
      };
      if (
        !secret || !/^[0-9a-f]{64}$/.test(mac) ||
        !/^[1-9]\d{0,11}$/.test(expiry) || !fresh()
      ) return reply(401);
      const body = await readAction(request);
      if (!body) return reply(400);
      if (!await verified(mac, expiry, body, secret) || !fresh()) {
        return reply(401);
      }
      if ("job" in body) {
        worker ??= connect(env, fetcher);
        await worker.run(body.job);
      } else {
        worker ??= connect(env, fetcher);
        for (const id of await worker.sweep(body.sweep)) await worker.run(id);
      }
      return reply(204);
    } catch {
      return reply(503);
    }
  };
}

if (import.meta.main) Deno.serve(createHandler((name) => Deno.env.get(name)));
