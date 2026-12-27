/**
 * Sentry alert in, cloud triage run out.
 *
 *   POST /v1/hooks/sentry
 *   Sentry-Hook-Signature: <hex HMAC-SHA256 of the raw body, keyed with SENTRY_HOOK_SECRET>
 *   Sentry-Hook-Resource: event_alert | issue | metric_alert | …
 *     → 200 { ok: true, relayed: true }   // accepted; the fire request runs after the answer
 *     → 200 { ok: true, relayed: false, reason: "duplicate" | "cap" | "ignored" | "installation" }
 *     → 400 { error: "invalid body" }   // signed, but not a JSON object
 *     → 404                             // not configured, missing/wrong signature, or rate limited
 *
 * WHAT STARTS A RUN (`startsTriage`). Only an alert that says something is
 * wrong now: `event_alert` (an issue alert rule fired), `issue` when it is
 * `created` or `unresolved`, `metric_alert` when it is `critical` or
 * `warning`. Everything else that Sentry can send (an issue resolved,
 * assigned or archived, a metric alert resolved, `error`, `comment`, `seer`,
 * anything new) is answered `ignored` and fires nothing.
 *
 * Sentry's free plan notifies by email or by a webhook from an internal
 * integration. The cloud task that triages an alert is started by an HTTP
 * "fire" request that needs a bearer token, which Sentry cannot send. This
 * route stands between the two: it checks that the webhook is Sentry's, and
 * sends the fire request with the token.
 *
 * PRIVATE, like GET /v1/admin/registry-review (see routes/registryReview.ts):
 *
 *   1. Every refusal is the answer an unknown path gets (`callNotFound`):
 *      nothing configured, a missing signature, a wrong one and a caller over
 *      the per-IP limit all look the same (no 429: that would give it away).
 *      Until all three secrets are set the route in effect does not exist.
 *   2. The signature is checked over the RAW body bytes, as Sentry's docs
 *      require. The route has its own content-type parser that keeps the body
 *      as a Buffer; no other route's parsing changes. Its body limit is
 *      1 MB (an issue alert carries the whole event); other routes keep
 *      64 KB, and so does this one while it is not configured, so a route
 *      that is off buffers no more than an unknown path does.
 *   3. The compare is constant-time, on two 32-byte digests.
 *   4. The per-IP limiter is taken first, before the signature is looked at.
 *
 * WHAT IS FORWARDED. Never the webhook body: it carries user data (request
 * headers, IP addresses) and text an attacker can write (error messages, URLs).
 * Only the short fields in `SentryHookSummary` go out, each cut to a fixed
 * length, and `url` only when it is an https address at sentry.io. `title` is
 * still text from an error message, so whatever reads it must treat it as data.
 *
 * LIMITS, both in this process's memory (so per machine, like the rate
 * limiters): the same issue is relayed once per 10 minutes, and at most 20
 * fire requests go out per rolling hour (the receiving side allows 30 an hour
 * per task). A failed fire request counts toward the 20 and frees the issue,
 * so the next alert for it goes through.
 *
 * ANSWER FIRST. Sentry counts a webhook as failed after 1 second, and the fire
 * request can take longer. So a webhook that passes the checks is answered
 * 200 at once and the fire request runs in the background, with an 8 s
 * timeout. Sentry therefore never sees a failed fire request; the log does.
 *
 * NO LOOP. A failed fire request is logged and nothing else. It is never
 * reported to Sentry: that would open an issue, which would trigger this
 * webhook again. The background work catches everything, so it cannot become
 * an unhandled rejection either (which Sentry would report, and which could
 * end the process). app.ts also leaves this route out of the 5xx-rate alert.
 */

import { createHmac, timingSafeEqual } from "node:crypto";
import type { FastifyBaseLogger, FastifyInstance } from "fastify";
import { ipKey } from "../identity/clientIp.js";
import type { RateLimiter } from "../identity/rateLimiter.js";

export const SENTRY_HOOK_PATH = "/v1/hooks/sentry";

/** Shortest signing secret the route accepts as configured (see registryReview.ts). */
export const MIN_SENTRY_HOOK_SECRET_LENGTH = 32;

/** The only host a fire request may go to. */
export const TRIAGE_FIRE_HOST = "api.anthropic.com";

/** The same issue (or, lacking an id, the same title) is relayed once per this long. */
export const SENTRY_HOOK_DEDUP_MS = 10 * 60_000;
/** Most issues remembered for de-duplication; the oldest is dropped past it. */
export const SENTRY_HOOK_DEDUP_MAX = 500;
/** Most fire requests per rolling hour, across all issues. */
export const SENTRY_HOOK_FIRES_PER_HOUR = 20;
const HOUR_MS = 60 * 60_000;

/**
 * This route's body limit. An issue alert webhook carries the whole event,
 * stack trace included, and can pass the app's 64 KB. Read only for the
 * signature check and the few summary fields.
 */
export const SENTRY_HOOK_BODY_LIMIT = 1_048_576;

/** How long the fire request may take before it is abandoned. */
const DEFAULT_FIRE_TIMEOUT_MS = 8_000;

const MAX_TITLE = 300;
const MAX_URL = 500;
const MAX_RULE = 200;
const MAX_SHORT = 64;

/** Everything about an alert that leaves this server. */
export interface SentryHookSummary {
  resource?: string;
  action?: string;
  issueId?: string;
  shortId?: string;
  title?: string;
  level?: string;
  url?: string;
  rule?: string;
}

export interface SentryHookRouteOptions {
  /** The Sentry internal integration's client secret. Unset or too short: 404. */
  secret: string | undefined;
  /** Where to POST. Must pass `triageFireUrl`; otherwise 404. */
  fireUrl: string | undefined;
  /** Bearer token for `fireUrl`. Unset: 404. */
  fireToken: string | undefined;
  /** Per-IP limiter, applied before the signature is looked at. */
  ipLimiter: RateLimiter;
  /** Outgoing request (tests inject a stub). Default: the global `fetch`. */
  fetchFn?: typeof fetch;
  /** Clock (unix ms) for the de-dup window and the hourly cap. */
  now?: () => number;
  /** Fire request timeout, ms (tests). Default 8000. */
  fireTimeoutMs?: number;
  /**
   * Called once per fire request, after it has ended and its outcome is
   * logged, with the status code (null when no answer came). Tests wait on it.
   */
  onFireSettled?: (fireStatus: number | null) => void;
}

/**
 * The fire URL if it is usable, else null: https, host exactly
 * `api.anthropic.com`, default port, no credentials. The token is sent to
 * this address, so a typo or a pasted look-alike host must turn the feature
 * off and never send the token somewhere else.
 */
export function triageFireUrl(raw: string | undefined): string | null {
  if (!raw) return null;
  let url: URL;
  try {
    url = new URL(raw);
  } catch {
    return null;
  }
  if (url.protocol !== "https:" || url.hostname !== TRIAGE_FIRE_HOST) return null;
  if (url.port !== "" || url.username !== "" || url.password !== "") return null;
  return url.href;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function record(value: unknown): Record<string, unknown> {
  return isRecord(value) ? value : {};
}

/** A non-empty string (or a number, as a string) cut to `max`; else undefined. */
function text(value: unknown, max: number): string | undefined {
  const s =
    typeof value === "string" ? value.trim() : typeof value === "number" ? String(value) : "";
  return s.length > 0 ? s.slice(0, max) : undefined;
}

/** The first candidate that is an https URL at sentry.io or a subdomain of it. */
function sentryUrl(...candidates: unknown[]): string | undefined {
  for (const candidate of candidates) {
    if (typeof candidate !== "string" || candidate.length > MAX_URL) continue;
    let url: URL;
    try {
      url = new URL(candidate);
    } catch {
      continue;
    }
    if (url.protocol !== "https:" || url.username !== "" || url.password !== "") continue;
    if (url.hostname === "sentry.io" || url.hostname.endsWith(".sentry.io")) return url.href;
  }
  return undefined;
}

/**
 * The few fields worth forwarding, from wherever Sentry puts them:
 *
 *   issue         data.issue: id, shortId, title, level, web_url / permalink
 *   event_alert   data.event: issue_id, title, level, web_url / issue_url;
 *                 data.triggered_rule (the alert rule's name)
 *   metric_alert  data.description_title, data.web_url,
 *                 data.metric_alert.alert_rule.name
 *
 * Absent fields are left out. Only these three resources are relayed (see
 * `startsTriage`); the reading is lenient all the same.
 */
export function summariseSentryHook(
  resource: string | undefined,
  body: unknown,
): SentryHookSummary {
  const root = record(body);
  const data = record(root.data);
  const issue = record(data.issue);
  const event = record(data.event);
  const metricRule = record(record(data.metric_alert).alert_rule);

  const summary: SentryHookSummary = {
    resource: text(resource, MAX_SHORT),
    action: text(root.action, MAX_SHORT),
    issueId: text(issue.id, MAX_SHORT) ?? text(event.issue_id, MAX_SHORT),
    shortId: text(issue.shortId, MAX_SHORT),
    title:
      text(issue.title, MAX_TITLE) ??
      text(event.title, MAX_TITLE) ??
      text(data.description_title, MAX_TITLE),
    level: text(issue.level, MAX_SHORT) ?? text(event.level, MAX_SHORT),
    // The page a person would open first; an API address only as a last resort.
    url: sentryUrl(issue.web_url, issue.permalink, event.web_url, data.web_url, event.issue_url),
    rule:
      text(data.triggered_rule, MAX_RULE) ??
      text(record(data.issue_alert).title, MAX_RULE) ??
      text(metricRule.name, MAX_RULE),
  };
  // Drop the absent ones, so the forwarded JSON has no nulls.
  return Object.fromEntries(Object.entries(summary).filter(([, v]) => v !== undefined));
}

/**
 * Whether this webhook should start a triage run. An allowlist: a resource or
 * action Sentry adds later is ignored until someone decides it belongs here.
 */
export function startsTriage(resource: string | undefined, action: unknown): boolean {
  if (resource === "event_alert") return true;
  if (resource === "issue") return action === "created" || action === "unresolved";
  if (resource === "metric_alert") return action === "critical" || action === "warning";
  return false;
}

/** What two deliveries must share to count as the same alert. */
function dedupKey(summary: SentryHookSummary): string {
  if (summary.issueId !== undefined) return `issue:${summary.issueId}`;
  if (summary.title !== undefined) return `title:${summary.title}`;
  return `resource:${summary.resource ?? ""}:${summary.action ?? ""}`;
}

export function registerSentryHookRoute(app: FastifyInstance, opts: SentryHookRouteOptions): void {
  const { ipLimiter } = opts;
  const fetchFn = opts.fetchFn ?? fetch;
  const now = opts.now ?? Date.now;
  const fireTimeoutMs = opts.fireTimeoutMs ?? DEFAULT_FIRE_TIMEOUT_MS;

  const fireUrl = triageFireUrl(opts.fireUrl);
  const configured =
    opts.secret !== undefined &&
    opts.secret.length >= MIN_SENTRY_HOOK_SECRET_LENGTH &&
    fireUrl !== null &&
    opts.fireToken !== undefined &&
    opts.fireToken.length > 0
      ? { secret: opts.secret, fireUrl, fireToken: opts.fireToken }
      : null;

  /** Dedup key → when it was relayed. Insertion order is age order. */
  const relayed = new Map<string, number>();
  /** When each fire request of the last hour went out, oldest first. */
  const fires: number[] = [];

  /** Fire requests still running, so a shutdown can wait for them. */
  const inFlight = new Set<Promise<void>>();

  /**
   * Send the fire request and log how it went. Runs after the webhook has
   * been answered, so it must never reject: everything is inside the try.
   */
  async function fire(
    target: { fireUrl: string; fireToken: string },
    summary: SentryHookSummary,
    key: string,
    at: number,
    log: FastifyBaseLogger,
  ): Promise<void> {
    let fireStatus: number | null = null;
    try {
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), fireTimeoutMs);
      try {
        const res = await fetchFn(target.fireUrl, {
          method: "POST",
          headers: {
            Authorization: `Bearer ${target.fireToken}`,
            "anthropic-version": "2023-06-01",
            "anthropic-beta": "experimental-cc-routine-2026-04-01",
            "Content-Type": "application/json",
          },
          body: JSON.stringify({ text: JSON.stringify({ source: "sentry", ...summary }) }),
          // A redirect would carry the request somewhere this file did not check.
          redirect: "error",
          signal: controller.signal,
        });
        fireStatus = res.status;
        // Nothing in the answer is used; let the connection go.
        await res.body?.cancel().catch(() => {});
      } catch {
        // Timeout, DNS, refused, redirect. The error is not logged: its
        // message can quote the request.
        fireStatus = null;
      } finally {
        clearTimeout(timer);
      }

      // The one line per relay: resource, short id and status. Never the
      // token, the secret, the signature or the body.
      const line = { resource: summary.resource, shortId: summary.shortId, fireStatus };
      if (fireStatus !== null && fireStatus >= 200 && fireStatus < 300) {
        log.info(line, "sentry hook relayed");
      } else {
        // Free the issue, so the next alert for it can go through.
        if (relayed.get(key) === at) relayed.delete(key);
        log.warn(line, "sentry hook: fire request failed");
      }
    } catch {
      // Only a logger that throws gets here. Nothing useful is left to do.
    }
    try {
      opts.onFireSettled?.(fireStatus);
    } catch {
      // A test hook; its failure is not ours.
    }
  }

  // A deploy or restart waits for fire requests already under way (8 s at most).
  app.addHook("onClose", async () => {
    await Promise.allSettled([...inFlight]);
  });

  // Its own scope, so the raw-body parser below applies to this route alone.
  app.register(async (scope) => {
    scope.removeAllContentTypeParsers();
    scope.addContentTypeParser("*", { parseAs: "buffer" }, (_request, body, done) => {
      done(null, body);
    });

    // The larger limit only once the route is on. While it is off, callers
    // get the app's own limit, like any path that does not exist.
    const routeOptions = configured === null ? {} : { bodyLimit: SENTRY_HOOK_BODY_LIMIT };

    scope.post(SENTRY_HOOK_PATH, routeOptions, async (request, reply) => {
      // Over the limit is answered like everything else that is refused. A
      // 429 here would tell a prober the path exists.
      if (!ipLimiter.take(ipKey(request)).allowed) return reply.callNotFound();

      const raw = Buffer.isBuffer(request.body) ? request.body : Buffer.alloc(0);
      const signature = request.headers["sentry-hook-signature"];
      if (
        configured === null ||
        typeof signature !== "string" ||
        !/^[0-9a-f]{64}$/i.test(signature) ||
        !timingSafeEqual(
          Buffer.from(signature, "hex"),
          createHmac("sha256", configured.secret).update(raw).digest(),
        )
      ) {
        return reply.callNotFound();
      }

      const resourceHeader = request.headers["sentry-hook-resource"];
      const resource = typeof resourceHeader === "string" ? resourceHeader : undefined;
      // Installed / uninstalled notices: nothing to triage.
      if (resource === "installation") {
        return { ok: true, relayed: false, reason: "installation" };
      }

      let body: unknown;
      try {
        body = JSON.parse(raw.toString("utf8"));
      } catch {
        body = undefined;
      }
      if (!isRecord(body)) return reply.code(400).send({ error: "invalid body" });
      if (!startsTriage(resource, body.action)) {
        return { ok: true, relayed: false, reason: "ignored" };
      }

      const summary = summariseSentryHook(resource, body);
      const key = dedupKey(summary);
      const at = now();

      const last = relayed.get(key);
      if (last !== undefined && at - last < SENTRY_HOOK_DEDUP_MS) {
        return { ok: true, relayed: false, reason: "duplicate" };
      }
      while (fires.length > 0 && at - fires[0] >= HOUR_MS) fires.shift();
      if (fires.length >= SENTRY_HOOK_FIRES_PER_HOUR) {
        request.log.warn({ resource: summary.resource }, "sentry hook: hourly cap reached");
        return { ok: true, relayed: false, reason: "cap" };
      }

      // Recorded before the request goes out, so a second delivery that
      // arrives while this one is in flight is already a duplicate.
      fires.push(at);
      relayed.delete(key);
      relayed.set(key, at);
      while (relayed.size > SENTRY_HOOK_DEDUP_MAX) {
        const oldest = relayed.keys().next().value;
        if (oldest === undefined) break;
        relayed.delete(oldest);
      }

      // Answer now and send the fire request afterwards: Sentry gives a
      // webhook 1 second. `fire` never rejects; the catch is a second lock.
      const running = fire(configured, summary, key, at, request.log).catch(() => {});
      inFlight.add(running);
      void running.finally(() => inFlight.delete(running));
      return { ok: true, relayed: true };
    });
  });
}
