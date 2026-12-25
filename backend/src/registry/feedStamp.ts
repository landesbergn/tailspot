/**
 * Registry-stamped feed: the registry is the one answer for an airframe's type.
 *
 * `GET /v1/aircraft` carries the typecode and registration the outside
 * network's community database has for each airframe, while the server scores a
 * catch from its own `registry` table. The two can disagree, so a card and the
 * leaderboard disagree. When `REGISTRY_FEED_TYPES=1`, each genuine upstream
 * fetch is passed through here once, before it is cached: every aircraft whose
 * icao24 the registry knows gets the registry's typecode / registration in
 * place of the feed's. Where the registry has nothing (no row, or a null
 * column), the feed's value passes through unchanged and is saved into the
 * registry by the existing enrich sink, as before.
 *
 * Properties the route relies on:
 *  - One batched query per upstream fetch, never per request. Cache hits do no
 *    DB work: the stamped snapshot is what the tile cache stores.
 *  - Bounded: a slow query is abandoned after `timeoutMs`, a failed one is
 *    swallowed, and either way the snapshot is returned UNSTAMPED, with one
 *    rate-limited warning. It can never fail a feed response.
 *  - Never mutates its input. It returns a new snapshot whose changed aircraft
 *    are copies, so the enrich sink (which records what the feed said) and
 *    anything else holding the original objects keep the feed's values.
 */

import { inArray } from "drizzle-orm";
import type { Database } from "../db/client.js";
import { registry } from "../db/schema.js";
import type { NormalizedAircraft, ProviderSnapshot } from "../providers/types.js";

/** What one stamping pass did, for the per-fetch log line. */
export interface FeedStampStats {
  /** Aircraft in the snapshot. */
  seen: number;
  /** The feed had a typecode and the registry's differs (the disagreement we watch). */
  replaced: number;
  /** The feed had no typecode and the registry supplied one. */
  filled: number;
  /** Every other aircraft: registry agrees, or has no typecode to give. */
  unchanged: number;
  /** Aircraft whose registration was replaced or filled from the registry. */
  registrationsStamped: number;
  /** True when the pass was skipped (DB error, timeout, a lookup still in flight, or cool-down) and the snapshot is unstamped. */
  skipped: boolean;
  /** Wall time the pass took, ms (the wait a cache miss paid for the stamp). */
  stampMs: number;
}

export interface FeedStamperOptions {
  /** Resolved lazily so a DB-less process never touches it until a snapshot arrives. */
  getDb: () => Database;
  /** Give up on the lookup after this long and serve unstamped. Default 250 ms. */
  timeoutMs?: number;
  /** Called after every pass with its counters (production logs it). */
  onStats?: (stats: FeedStampStats) => void;
  /** Called at most once per `warnEveryMs` with the reason a pass was skipped. */
  onWarn?: (err: unknown) => void;
  /** Minimum gap between warnings (ms). Default 60 s. */
  warnEveryMs?: number;
  /**
   * After a timeout or error, no lookup is started for this long (ms) and
   * snapshots are served unstamped. Default 30 s. Together with the
   * one-lookup-at-a-time rule this keeps a slow database from accumulating
   * abandoned queries on the shared connection pool.
   */
  cooldownMs?: number;
  /** Injectable clock (unix ms) for the warning rate limit. */
  now?: () => number;
}

export const DEFAULT_STAMP_TIMEOUT_MS = 250;

class StampTimeoutError extends Error {
  constructor(ms: number) {
    super(`registry feed stamp lookup exceeded ${ms} ms`);
    this.name = "StampTimeoutError";
  }
}

function clean(v: string | null | undefined): string | null {
  const t = v?.trim();
  return t ? t : null;
}

/**
 * Pure: apply registry rows to a snapshot. Returns a new snapshot (changed
 * aircraft are copies, untouched ones are shared) and the counters. A null or
 * blank registry value never blanks a feed value.
 */
export function stampSnapshot(
  snapshot: ProviderSnapshot,
  rows: ReadonlyMap<string, { typecode: string | null; registration: string | null }>,
): { snapshot: ProviderSnapshot; stats: FeedStampStats } {
  const stats: FeedStampStats = {
    seen: snapshot.aircraft.length,
    replaced: 0,
    filled: 0,
    unchanged: 0,
    registrationsStamped: 0,
    skipped: false,
    stampMs: 0,
  };
  const aircraft: NormalizedAircraft[] = snapshot.aircraft.map((ac) => {
    const row = rows.get(ac.icao24);
    const typecode = clean(row?.typecode)?.toUpperCase() ?? null;
    const registration = clean(row?.registration);
    let out = ac;
    let typeChanged = false;
    const feedType = clean(ac.typecode)?.toUpperCase() ?? null;
    if (typecode && typecode !== feedType) {
      // Counted by what the feed said: a different non-null type is a
      // disagreement (replaced); no type at all is a fill.
      if (feedType) stats.replaced += 1;
      else stats.filled += 1;
      out = { ...out, typecode };
      typeChanged = true;
    }
    if (registration && registration !== ac.registration) {
      stats.registrationsStamped += 1;
      out = { ...out, registration };
    }
    if (!typeChanged) stats.unchanged += 1;
    return out;
  });
  return { snapshot: { ...snapshot, aircraft }, stats };
}

/**
 * Build the stamper wired into the tile cache. The returned function always
 * resolves with a snapshot to serve; it never rejects.
 */
export function makeFeedStamper(
  opts: FeedStamperOptions,
): (snapshot: ProviderSnapshot) => Promise<ProviderSnapshot> {
  const timeoutMs = opts.timeoutMs ?? DEFAULT_STAMP_TIMEOUT_MS;
  const cooldownMs = opts.cooldownMs ?? 30_000;
  const now = opts.now ?? Date.now;
  const warnEveryMs = opts.warnEveryMs ?? 60_000;
  let lastWarnAt = Number.NEGATIVE_INFINITY;
  // A timed-out query cannot be cancelled, so it keeps its pool connection
  // until the database answers (or the statement timeout fires). At most one
  // lookup is ever outstanding, and a failure pauses lookups for a while.
  let inFlight = false;
  let coolUntil = Number.NEGATIVE_INFINITY;

  const skip = (
    snapshot: ProviderSnapshot,
    err: unknown | undefined,
    startedMs: number,
  ): ProviderSnapshot => {
    try {
      const t = now();
      if (err !== undefined && t - lastWarnAt >= warnEveryMs) {
        lastWarnAt = t;
        opts.onWarn?.(err);
      }
      opts.onStats?.({
        seen: snapshot.aircraft.length,
        replaced: 0,
        filled: 0,
        unchanged: snapshot.aircraft.length,
        registrationsStamped: 0,
        skipped: true,
        stampMs: t - startedMs,
      });
    } catch {
      /* a broken log sink must not affect the feed */
    }
    return snapshot;
  };

  return async (snapshot) => {
    if (snapshot.aircraft.length === 0) return snapshot;
    const startedMs = now();
    // Previous lookup still running, or cooling down after a failure: no query.
    if (inFlight || startedMs < coolUntil) return skip(snapshot, undefined, startedMs);
    let timer: ReturnType<typeof setTimeout> | undefined;
    try {
      const icaos = [...new Set(snapshot.aircraft.map((a) => a.icao24))];
      inFlight = true;
      const lookup = (async () => {
        const found = await opts
          .getDb()
          .select({
            icao24: registry.icao24,
            typecode: registry.typecode,
            registration: registry.registration,
          })
          .from(registry)
          .where(inArray(registry.icao24, icaos));
        return new Map(found.map((r) => [r.icao24, r]));
      })();
      // Settling (success, error, or long after a timeout) frees the slot. A
      // timed-out query's result or late rejection is otherwise ignored.
      lookup
        .finally(() => {
          inFlight = false;
        })
        .catch(() => {});
      const timeout = new Promise<never>((_, reject) => {
        timer = setTimeout(() => reject(new StampTimeoutError(timeoutMs)), timeoutMs);
      });
      const rows = await Promise.race([lookup, timeout]);
      const stamped = stampSnapshot(snapshot, rows);
      stamped.stats.stampMs = now() - startedMs;
      try {
        opts.onStats?.(stamped.stats);
      } catch {
        /* a broken log sink must not affect the feed */
      }
      return stamped.snapshot;
    } catch (err) {
      coolUntil = now() + cooldownMs;
      return skip(snapshot, err, startedMs);
    } finally {
      if (timer) clearTimeout(timer);
    }
  };
}
