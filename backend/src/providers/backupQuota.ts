import { CircuitOpenError } from "./circuitBreaker.js";
import {
  type Bbox,
  type LastResortProvider,
  type PositionProvider,
  type ProviderSnapshot,
  UpstreamError,
} from "./types.js";

/**
 * Our own count of the requests sent to the backup feed, held under the
 * limits its key carries.
 *
 * WHY: on 2026-12-08 adsb.fi timed out from 21:01 to 22:49 UTC. The keyed
 * adsb.lol re-api carried the traffic at about 7 requests a minute, answered
 * exactly 300 of them by 21:43:49, and then answered 429 until its clock hour
 * ended at 22:00: 16 minutes with no feed at all and 69 `/v1/aircraft` 503s.
 * Nothing counted what the backup was sent (UpstreamBudget's 0.8 a second is
 * adsb.fi's limit), and the limits everything was built around were wrong.
 *
 * The limits below are the ones adsb.lol's portal shows for the key
 * (https://next.adsb.lol/portal, read 2026-12-09). IF ADSB.LOL CHANGES THEM,
 * CHANGE THEM HERE: too low only makes positions refresh a little slower
 * while the backup carries (and `onLimited` says so), too high is caught by
 * the upstream's own 429, after which nothing is sent until the time it names.
 *
 * HOW: two windows on the upstream's own boundaries, the clock hour and the
 * UTC day.
 *
 *   - Hour: spent evenly. At any moment the backup may have used its even
 *     share of the hour so far, plus `hourBurst`. Once it is ahead of that
 *     pace, a tile it answered less than `pacedRefreshMs` ago is not
 *     refreshed: the request fails like any feed failure and the tile cache
 *     serves its last good answer in its place. A tile with nothing that
 *     recent is always asked for, so pacing slows refreshes down (10 s to at
 *     most 30 s) and never turns a phone away. An outage that starts at
 *     minute 40 is not paced at all: the unused share is banked.
 *   - The hour's limit itself is hard, whoever asks. Pacing keeps about
 *     three tiles watched all hour inside it; more than that can still
 *     empty the hour early, and no pacing can make 300 requests cover them.
 *   - Day: a hard cap. When less than an hour's worth is left, that remainder
 *     becomes the hour's limit and is paced the same way.
 *
 * A request the circuit breaker skipped was never sent and is not counted.
 *
 * Per process and in memory: a restart forgets the counts, and a second Fly
 * machine keeps its own. Either way the upstream's 429 is the backstop.
 */
export interface BackupQuotaLimits {
  /** Requests per clock hour. */
  perHour: number;
  /** Requests per UTC day. */
  perDay: number;
  /** How far ahead of an even pace the hour may run. */
  hourBurst: number;
  /**
   * While ahead of pace, a tile is refreshed at most this often (ms). Kept
   * well inside the tile cache's 60 s last-good window, and the same 30 s a
   * refresh already waits when the primary's budget has no free slot.
   */
  pacedRefreshMs: number;
}

/** The adsb.lol re-api key's limits, from the portal table on 2026-12-09. */
export const REAPI_LIMITS: BackupQuotaLimits = {
  perHour: 300,
  perDay: 1000,
  hourBurst: 30,
  pacedRefreshMs: 30_000,
};

/**
 * Why a request was not sent. `pace`: the hour still has requests, but it is
 * ahead of an even spend and this tile was answered recently. `hour` / `day`:
 * the window is spent.
 */
export type QuotaRefusal = "pace" | "hour" | "day";

export interface QuotaLimitedEvent {
  provider: string;
  reason: QuotaRefusal;
  usedThisHour: number;
  usedToday: number;
  limits: BackupQuotaLimits;
}

export interface BackupQuotaOptions {
  limits?: BackupQuotaLimits;
  /** Injectable clock (unix ms). */
  now?: () => number;
  /**
   * Called when the budget, not the upstream, keeps a request from being
   * sent: once per clock hour for `pace`, and once more if the hour or the
   * day then runs out. This is the signal that the limits above are what is
   * holding the backup back.
   */
  onLimited?: (event: QuotaLimitedEvent) => void;
}

/** The backup feed was not asked: our own request budget refused. */
export class QuotaExceededError extends UpstreamError {
  constructor(
    provider: string,
    readonly reason: QuotaRefusal,
    usedThisHour: number,
    usedToday: number,
    limits: BackupQuotaLimits,
  ) {
    const why =
      reason === "pace"
        ? "ahead of an even pace for this hour and this tile is recent"
        : reason === "hour"
          ? "this hour's requests are spent"
          : "today's requests are spent";
    super(
      `${provider} request budget: ${why} ` +
        `(hour ${usedThisHour}/${limits.perHour}, day ${usedToday}/${limits.perDay})`,
    );
    this.name = "QuotaExceededError";
  }
}

const HOUR_MS = 3_600_000;
const DAY_MS = 86_400_000;
/** A wait that ends this far past the clock hour is named as the daily limit. */
const HOUR_RESET_SLACK_MS = 60_000;

export class QuotaProvider implements LastResortProvider {
  readonly name: string;
  private readonly limits: BackupQuotaLimits;
  private readonly now: () => number;

  /** Clock hour (hours since the epoch) `usedThisHour` belongs to. */
  private hour = -1;
  private usedThisHour = 0;
  /** UTC day (days since the epoch) `usedToday` belongs to. */
  private day = -1;
  private usedToday = 0;
  /** Requests this day had used when the current hour began. */
  private usedTodayBeforeHour = 0;
  /** The upstream answered 429: unix ms until which it asked not to be called. */
  private upstreamBlockedUntil = 0;
  /** Refusal kinds already reported this hour. */
  private reported = new Set<QuotaRefusal>();
  /** When the feed last answered each tile (unix ms), for pacing. */
  private readonly lastAnsweredAt = new Map<string, number>();

  constructor(
    private readonly inner: PositionProvider,
    private readonly options: BackupQuotaOptions = {},
  ) {
    this.name = inner.name;
    this.limits = options.limits ?? REAPI_LIMITS;
    this.now = options.now ?? Date.now;
  }

  /** Requests counted in the current hour and day, for logs and tests. */
  get usage(): { hour: number; day: number } {
    this.roll(this.now());
    return { hour: this.usedThisHour, day: this.usedToday };
  }

  aircraftInBbox(bbox: Bbox): Promise<ProviderSnapshot> {
    return this.spend(bbox, () => this.inner.aircraftInBbox(bbox));
  }

  /** The same budget applies: a last-resort call is a request like any other. */
  aircraftInBboxLastResort(bbox: Bbox): Promise<ProviderSnapshot> {
    const breaker = this.inner as Partial<LastResortProvider>;
    return this.spend(bbox, () =>
      typeof breaker.aircraftInBboxLastResort === "function"
        ? breaker.aircraftInBboxLastResort(bbox)
        : this.inner.aircraftInBbox(bbox),
    );
  }

  private async spend(
    bbox: Bbox,
    send: () => Promise<ProviderSnapshot>,
  ): Promise<ProviderSnapshot> {
    const now = this.now();
    this.roll(now);
    const tile = `${bbox.lamin},${bbox.lomin},${bbox.lamax},${bbox.lomax}`;
    const refusal = this.refusal(now, tile);
    if (refusal) {
      // A window the upstream closed is its limit at work, not ours, and the
      // 429 that closed it has already been reported.
      if (now >= this.upstreamBlockedUntil) this.report(refusal);
      throw new QuotaExceededError(
        this.name,
        refusal,
        this.usedThisHour,
        this.usedToday,
        this.limits,
      );
    }
    const hour = this.hour;
    const day = this.day;
    this.usedThisHour++;
    this.usedToday++;
    try {
      const snapshot = await send();
      // Only an answer makes the tile recent: after a failed request the
      // cache has nothing new, and pacing must not hold the next one back.
      this.lastAnsweredAt.set(tile, this.now());
      return snapshot;
    } catch (err) {
      if (err instanceof CircuitOpenError) {
        // Skipped by the breaker: nothing was sent. Hand the request back,
        // unless its window has ended since.
        if (this.hour === hour && this.usedThisHour > 0) this.usedThisHour--;
        if (this.day === day && this.usedToday > 0) this.usedToday--;
      } else if (err instanceof UpstreamError && err.status === 429) {
        this.blockedByUpstream(err.retryAfterSeconds);
      }
      throw err;
    }
  }

  /** Start a new hour or day when the clock has moved into one. */
  private roll(now: number): void {
    const day = Math.floor(now / DAY_MS);
    if (day !== this.day) {
      this.day = day;
      this.usedToday = 0;
    }
    const hour = Math.floor(now / HOUR_MS);
    if (hour !== this.hour) {
      this.hour = hour;
      this.usedThisHour = 0;
      this.usedTodayBeforeHour = this.usedToday;
      this.reported.clear();
      // Once an hour is often enough to forget tiles nobody is watching.
      const recent = now - this.limits.pacedRefreshMs;
      for (const [tile, at] of this.lastAnsweredAt) {
        if (at < recent) this.lastAnsweredAt.delete(tile);
      }
    }
  }

  private refusal(now: number, tile: string): QuotaRefusal | undefined {
    const { perHour, perDay, hourBurst } = this.limits;
    if (now < this.upstreamBlockedUntil) {
      // Its wait runs past this clock hour only when the daily limit is spent.
      return this.upstreamBlockedUntil > (this.hour + 1) * HOUR_MS + HOUR_RESET_SLACK_MS
        ? "day"
        : "hour";
    }
    if (this.usedToday >= perDay) return "day";
    if (this.usedThisHour >= perHour) return "hour";
    // What this hour may use: its own limit, or what the day had left when it began.
    const hourLimit = Math.min(perHour, perDay - this.usedTodayBeforeHour);
    const burst = Math.min(hourBurst, hourLimit);
    const elapsed = (now - this.hour * HOUR_MS) / HOUR_MS;
    const allowed = burst + (hourLimit - burst) * elapsed;
    if (this.usedThisHour + 1 <= allowed) return undefined;
    // Ahead of pace: only a tile with nothing recent is worth a request.
    const answeredAt = this.lastAnsweredAt.get(tile);
    return answeredAt !== undefined && now - answeredAt < this.limits.pacedRefreshMs
      ? "pace"
      : undefined;
  }

  /**
   * The upstream answered 429, so its count is ahead of ours (a restart, a
   * second machine, or limits lower than the ones above). Stop asking until
   * the moment it named, or until the clock hour ends when it named none.
   */
  private blockedByUpstream(retryAfterSeconds: number | undefined): void {
    const now = this.now();
    const until =
      retryAfterSeconds === undefined
        ? (Math.floor(now / HOUR_MS) + 1) * HOUR_MS
        : now + retryAfterSeconds * 1000;
    this.upstreamBlockedUntil = Math.max(this.upstreamBlockedUntil, until);
  }

  private report(reason: QuotaRefusal): void {
    if (this.reported.has(reason)) return;
    this.reported.add(reason);
    try {
      this.options.onLimited?.({
        provider: this.name,
        reason,
        usedThisHour: this.usedThisHour,
        usedToday: this.usedToday,
        limits: this.limits,
      });
    } catch {
      /* a broken listener must not change why the request failed */
    }
  }
}

/**
 * True when a feed error is only the budget pacing a tile that was answered
 * moments ago, directly or as the backup's half of a "both providers failed"
 * error. That is load shedding with a fresh cache behind it, not a feed
 * failure: it must not page as an outage or make /readyz distrust the feed.
 */
export function isPacedRefusal(err: unknown): boolean {
  if (err instanceof QuotaExceededError) return err.reason === "pace";
  return err instanceof UpstreamError && err.cause !== err && isPacedRefusal(err.cause);
}
