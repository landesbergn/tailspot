/**
 * The titles of the alerts we send to Sentry.
 *
 * A title is all Noah sees in the issue list and the email subject, so each one
 * says, in this order: what is wrong, how it reaches users, and whether there
 * is anything to do. Mechanism ("fallback sustained", "circuit opened") stays
 * in the log lines; the upstream's full error and the numbers travel with the
 * event as details (see reportToSentry).
 *
 * Pure functions, so the wording is unit-tested without Sentry or the app.
 */
import type { BackupQuotaLimits, QuotaRefusal } from "../providers/backupQuota.js";
import { CircuitOpenError } from "../providers/circuitBreaker.js";
import { SlowPrimaryError } from "../providers/fallback.js";
import { UpstreamError } from "../providers/types.js";

/** The name a person knows a feed by. Unknown names pass through. */
export function feedLabel(provider: string): string {
  switch (provider) {
    case "adsbfi":
      return "adsb.fi";
    case "adsblol":
      return "adsb.lol";
    case "adsblolreapi":
      return "adsb.lol re-api";
    case "airplaneslive":
      return "airplanes.live";
    default:
      return provider;
  }
}

/** `"adsbfi+adsblolreapi"` → the two feeds' labels. One feed has no backup. */
export function feedPair(providerName: string): { primary: string; backup: string | undefined } {
  const [primary = providerName, backup] = providerName.split("+");
  return {
    primary: feedLabel(primary),
    backup: backup === undefined ? undefined : feedLabel(backup),
  };
}

/**
 * What is wrong with a feed, as the rest of a sentence that starts with its
 * name: "is down (HTTP 521)", "is timing out", "is slow (no answer in 2 s)".
 */
export function feedProblem(error: unknown): string {
  // An open circuit is our reaction, not the fault: report what opened it.
  if (error instanceof CircuitOpenError && error.cause !== undefined) {
    return feedProblem(error.cause);
  }
  if (error instanceof SlowPrimaryError) {
    const ms = /no answer in (\d+) ms/.exec(error.message)?.[1];
    return ms === undefined ? "is slow" : `is slow (no answer in ${formatSeconds(Number(ms))})`;
  }
  if (error instanceof UpstreamError) {
    if (error.status !== undefined) {
      if (error.status === 429) return "is rate-limiting us (HTTP 429)";
      if (error.status === 401 || error.status === 403) {
        return `is refusing us (HTTP ${error.status})`;
      }
      return `is down (HTTP ${error.status})`;
    }
    if (isTimeout(error.cause)) return "is timing out";
    if (/no aircraft array/.test(error.message)) return "is sending bad answers";
  }
  return "is not answering";
}

function isTimeout(cause: unknown): boolean {
  if (!(cause instanceof Error)) return false;
  return cause.name === "AbortError" || cause.name === "TimeoutError";
}

function formatSeconds(ms: number): string {
  const s = ms / 1000;
  return `${Number.isInteger(s) ? s : s.toFixed(1)} s`;
}

/** "6 min so far": the alert fires mid-incident, so this is never the total. */
function soFar(engagedForMs: number): string {
  return `${Math.round(engagedForMs / 60_000)} min so far`;
}

/** The primary is failing and the backup is carrying the traffic. */
export function backupFeedInUseTitle(
  providerName: string,
  engagedForMs: number,
  primaryError: unknown,
): string {
  const { primary } = feedPair(providerName);
  return `On backup feed: ${primary} ${feedProblem(primaryError)}, ${soFar(engagedForMs)}. Users still get planes; nothing to do`;
}

/** Neither feed is serving. */
export function feedOutageTitle(providerName: string, engagedForMs: number): string {
  const { primary, backup } = feedPair(providerName);
  const who =
    backup === undefined ? `${primary} is failing` : `${primary} and ${backup} both failing`;
  return `OUTAGE: no live plane data, ${soFar(engagedForMs)}. ${who}; users see errors`;
}

/** A feed answered 429, 403 or 401: it is telling us to stop. */
export function feedRefusingTitle(provider: string, error: unknown): string {
  const feed = feedLabel(provider);
  const status = error instanceof UpstreamError ? error.status : undefined;
  if (status === 429) {
    return `${feed} is rate-limiting us (HTTP 429). Check our request rate: repeats can get the IP banned`;
  }
  if (status === 401 || status === 403) {
    return `${feed} is refusing us (HTTP ${status}). Check whether our IP or API key is blocked`;
  }
  return `${feed} is refusing our requests. Check our request rate and whether we are blocked`;
}

/** Our own budget, not the upstream, held a request back from the backup feed. */
export function backupBudgetTitle(event: {
  provider: string;
  reason: QuotaRefusal;
  usedThisHour: number;
  usedToday: number;
  limits: BackupQuotaLimits;
}): string {
  const feed = feedLabel(event.provider);
  const hour = `${event.usedThisHour}/${event.limits.perHour} this hour`;
  const day = `${event.usedToday}/${event.limits.perDay} today`;
  if (event.reason === "pace") {
    return `Backup feed rationed: ${feed} requests are ahead of pace (${hour}). Users get planes up to 30 s old; nothing to do`;
  }
  const until = event.reason === "hour" ? "the next hour" : "00:00 UTC";
  const spent = event.reason === "hour" ? hour : day;
  return `Backup feed off until ${until}: ${feed} request budget spent (${spent}). Users see errors if the main feed fails`;
}

/** More active areas than our request rate at the primary feed can refresh. */
export function feedRequestCapTitle(engagedForMs: number): string {
  return `At our feed request cap, ${soFar(engagedForMs)}: more active areas than we can refresh. Users get planes up to 30 s old`;
}

/** 5xx answers are piling up, on any route. */
export function apiErrorRateTitle(alert: {
  errors: number;
  total: number;
  windowMs: number;
  routes: Array<{ route: string; errors: number }>;
}): string {
  const pct = Math.round((alert.errors / alert.total) * 100);
  const mins = Math.round(alert.windowMs / 60_000);
  const top = alert.routes
    .slice(0, 3)
    .map((r) => `${r.route} (${r.errors})`)
    .join(", ");
  return `API errors: ${pct}% of requests failed (${alert.errors} of ${alert.total} in ${mins} min). Mostly ${top}`;
}

/** The marketing site, or the file on it that makes invite links open the app. */
export function siteDownTitle(alert: {
  url: string;
  consecutiveFailures: number;
  error: string;
}): string {
  const detail = `(${alert.error}, ${alert.consecutiveFailures} checks in a row)`;
  let host = alert.url;
  let path = "/";
  try {
    const parsed = new URL(alert.url);
    host = parsed.host;
    path = parsed.pathname;
  } catch {
    /* not a URL: show it as given */
  }
  if (path.endsWith("/apple-app-site-association")) {
    return `Invite links broken: ${host} is not serving its app-link file ${detail}`;
  }
  return `Website down: ${path === "/" ? host : `${host}${path}`} is not loading ${detail}`;
}
