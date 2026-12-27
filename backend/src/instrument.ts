// instrument.ts — Sentry initialization.
//
// MUST be imported before anything else (see the first line of index.ts) so
// the SDK can instrument modules as they load.
//
// The DSN comes from the SENTRY_DSN env var — a Fly secret in production
// (`fly secrets set SENTRY_DSN=…`). When it's absent (local dev, tests, CI)
// Sentry is a no-op. We log the enabled/disabled state at startup ON PURPOSE:
// a silently-disabled monitor is exactly how the PostHog key went unnoticed,
// so the Fly logs always say which mode we're in.
import * as Sentry from "@sentry/node";
import type { ErrorEvent, Event } from "@sentry/node";
import { stripSqlParams } from "./monitoring/sqlParams.js";
import { redactLocation } from "./requestLog.js";

const dsn = process.env.SENTRY_DSN;

// Where the upstream feeds put the tile centre in a URL: adsb.fi
// `/lat/<lat>/lon/<lon>/dist/…`, adsb.lol `/v2/point/<lat>/<lon>/…`, and the
// keyed re-api `?circle=<lat>,<lon>,<nm>`.
const UPSTREAM_LAT_LON = /(\/lat\/)[^/?#\s]+(\/lon\/)[^/?#\s]+/gi;
const UPSTREAM_POINT = /(\/point\/)[^/?#\s]+\/[^/?#\s]+/gi;
const UPSTREAM_CIRCLE = /([?&]circle=)[^&#\s]*/gi;

/**
 * Blank the location in any URL-like text: our own query values (the same ones
 * the request log blanks) and the coordinates in an upstream feed URL.
 * Exported for the unit test.
 */
export function redactUrlLocation(text: string): string {
  return redactLocation(text)
    .replace(UPSTREAM_LAT_LON, "$1-$2-")
    .replace(UPSTREAM_POINT, "$1-/-")
    .replace(UPSTREAM_CIRCLE, "$1-");
}

/** `redactUrlLocation` over every string value of a flat record, in place. */
function redactRecord(record: unknown): void {
  if (!isRecord(record)) return;
  for (const [key, value] of Object.entries(record)) {
    if (typeof value === "string") record[key] = redactUrlLocation(value);
  }
}

/**
 * Blank location in the places an event carries a URL: the request's own URL
 * and query string, HTTP breadcrumbs, and (on a transaction) span descriptions
 * and attributes. /v1/aircraft's query is a box around the user, polled every
 * ~10 s, and each upstream fetch names the tile they are in.
 */
function scrubLocationUrls(event: Event): void {
  const request = event.request;
  if (request) {
    if (typeof request.url === "string") request.url = redactUrlLocation(request.url);
    const qs = request.query_string;
    if (typeof qs === "string") {
      // Sentry sends it without the leading "?", which the pattern anchors on.
      request.query_string = redactUrlLocation(`?${qs}`).slice(1);
    } else if (qs) {
      // Pairs or a record: not a shape our routes produce, so drop it whole.
      request.query_string = "[redacted]";
    }
  }
  for (const crumb of event.breadcrumbs ?? []) {
    if (typeof crumb.message === "string") crumb.message = redactUrlLocation(crumb.message);
    redactRecord(crumb.data);
  }
  redactRecord(event.contexts?.trace?.data);
  for (const span of event.spans ?? []) {
    if (typeof span.description === "string") {
      span.description = redactUrlLocation(span.description);
    }
    redactRecord(span.data);
  }
}

/**
 * Strip the pieces of a request we never want leaving the box, no matter
 * which integration attached them.
 *
 * 1. `Authorization` — our device bearer tokens. The Fastify error handler
 *    attaches request headers to the event, so an ordinary 500 on any
 *    authenticated route ships a WORKING credential into Sentry, where it sits
 *    in issue history readable by anyone with project access. Sentry's own
 *    default scrubbing is server-side and opt-out-able; doing it here means the
 *    token never leaves this process.
 * 2. The `observer` block in a POST /v1/catches body — `{ lat, lon, ... }` is
 *    where the user was standing, which for the common case is their home.
 *    Location data is the most sensitive thing this API handles and it has no
 *    diagnostic value in a stack trace, so the coordinates are replaced with a
 *    marker rather than the block being deleted: "the body had an observer" is
 *    itself useful when reading the error.
 *
 * `sendDefaultPii` is deliberately NOT enabled (the SDK defaults it to false),
 * so IPs, cookies and user identifiers aren't attached in the first place. This
 * hook covers what remains: data the Fastify/HTTP integrations attach because
 * we asked them to instrument requests.
 *
 * Exported for the unit test — the shape Sentry hands us is a plain object.
 */
export function scrubEvent(event: ErrorEvent): ErrorEvent {
  const headers = event.request?.headers;
  if (headers) {
    for (const key of Object.keys(headers)) {
      // Header names are case-insensitive and arrive however the client sent
      // them ("Authorization", "authorization", "AUTHORIZATION").
      if (key.toLowerCase() === "authorization") headers[key] = "[redacted]";
    }
  }
  const data = event.request?.data;
  if (isRecord(data) && "observer" in data) {
    data.observer = "[redacted: observer coordinates]";
  }
  // 3. Bound SQL parameters in exception text. drizzle's DrizzleQueryError
  //    message is "Failed query: <sql>\nparams: <values>", and for a catch
  //    insert those values include observer_lat / observer_lon. The query text
  //    is useful when reading the error; the values are not worth the leak.
  for (const ex of event.exception?.values ?? []) {
    if (typeof ex.value === "string") ex.value = redactUrlLocation(stripSqlParams(ex.value));
  }
  if (typeof event.message === "string") {
    event.message = redactUrlLocation(stripSqlParams(event.message));
  }
  // 4. Location in URLs: the request's query string, and the upstream feed
  //    URLs that HTTP breadcrumbs record.
  scrubLocationUrls(event);
  return event;
}

/**
 * The same URL scrub for performance transactions, whose spans record the
 * incoming request and each upstream fetch. Exported for the unit test.
 */
export function scrubTransaction<T extends Event>(event: T): T {
  scrubLocationUrls(event);
  return event;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

if (dsn) {
  Sentry.init({
    dsn,
    environment: process.env.SENTRY_ENVIRONMENT ?? process.env.NODE_ENV ?? "production",
    // Errors are the priority; keep performance tracing light to stay well
    // inside the free quota. Override via SENTRY_TRACES_SAMPLE_RATE if needed.
    tracesSampleRate: Number(process.env.SENTRY_TRACES_SAMPLE_RATE ?? 0.1),
    // "Error: aborted" is Node's stock error when a client closes the TCP
    // socket mid-request (app backgrounded / network blip during an upload).
    // Nothing server-side to fix, so drop it (BROKEN-DARKNESS-5055-F).
    // Anchored regex: a plain string here would substring-match any message
    // merely containing "aborted".
    ignoreErrors: [/^aborted$/],
    // Never attach IPs / cookies / user identifiers. Stated explicitly even
    // though false is the SDK default — this is a promise, not an accident.
    sendDefaultPii: false,
    // Last stop before an event leaves the process (see scrubEvent).
    beforeSend: scrubEvent,
    beforeSendTransaction: scrubTransaction,
  });
  console.log("Sentry: initialized");
} else {
  console.log("Sentry: disabled (no SENTRY_DSN)");
}
