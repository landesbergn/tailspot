import { QuotaExceededError } from "./backupQuota.js";
import { CircuitOpenError } from "./circuitBreaker.js";
import {
  type Bbox,
  type LastResortProvider,
  type PositionProvider,
  type ProviderSnapshot,
  UpstreamError,
} from "./types.js";

/**
 * Composite provider: serve the primary; if it THROWS, serve the secondary.
 *
 * Scope is deliberately narrow — this is transport-failure insurance, not a
 * coverage merge:
 *
 *   - An empty-but-successful primary response does NOT fall back. Zero
 *     aircraft is a legitimate answer (a real coverage desert looks the same
 *     in every hobbyist feed — confirmed for Bali/Lombok 2026-07-03, both
 *     feeds zero), and double-querying every quiet tile would burn the
 *     secondary's goodwill for no recall gain.
 *   - Results are never merged. One snapshot, one `fetchedAt`, one upstream's
 *     dedupe semantics — merging two feeds' views of the same sky invites
 *     duplicate icao24s with conflicting positions.
 *
 * A SLOW primary is hedged, not cut off (`hedgeAfterMs`): once the primary has
 * been silent that long, the secondary starts as well and the first good
 * answer wins. On 2026-12-02 adsb.fi answered in 2-8 s for a day; phones waited
 * out the whole 8 s timeout before the backup even started, and /readyz (4 s
 * feed budget) went red while both feeds were in fact answering. A cutoff
 * would turn a slow-but-good primary answer into a failure whenever the
 * backup is unavailable too; a hedge keeps it.
 *
 * LAST RESORT: when neither feed served and one was only skipped because its
 * circuit is open, that feed is asked anyway before the request fails (the
 * breaker refuses if the upstream said stop: see circuitBreaker.ts). In the
 * 2026-12-02 slow spell 77 of 101 503s went out with adsb.fi's circuit open
 * while adsb.fi was answering about half of the requests it was sent.
 *
 * The client-side lesson still holds (a SILENT failover once hid backend
 * problems mid-session — see the 2026-06-21 cutover): every engagement is
 * reported through `onFallback` so it lands in the server logs, and the
 * served data is identical in shape either way.
 */
export interface FallbackProviderOptions {
  /**
   * Start the secondary once the primary has gone this long (ms) without
   * answering, and serve whichever succeeds first. The primary request is not
   * cancelled: its own timeout still applies and its answer is used if it
   * lands first or the secondary fails. Undefined or 0 turns hedging off (the
   * secondary then starts only after the primary has failed).
   */
  hedgeAfterMs?: number;
  /**
   * Most hedged requests per UTC day; past it a slow primary is simply waited
   * for, as if hedging were off. Hedging is an optimisation that spends the
   * backup feed's quota (the keyed adsb.lol re-api allows 1,000 requests a day
   * and repeated 429s can revoke the key), so it must leave room for a real
   * failover. Undefined means no cap.
   */
  maxHedgesPerDay?: number;
  /** Called once per UTC day, when `maxHedgesPerDay` is first reached. */
  onHedgeCapReached?: (cap: number) => void;
  /** Injectable clock (unix ms) for the daily hedge count. */
  now?: () => number;
  /** Called per engaged fallback with the primary's error: a failure, or a
   *  SlowPrimaryError when a hedge starts (and then again with the real error
   *  if that slow request goes on to fail). Wire this to the app logger;
   *  without visibility a dead primary looks like a healthy system. */
  onFallback?: (primaryError: unknown) => void;
  /**
   * Called on the first primary success AFTER one or more fallbacks — the
   * "primary recovered" edge. `onFallback` alone can't tell a five-minute
   * outage from five scattered blips, because nothing reports the good news;
   * this is the other half of that signal (see SustainedFallbackAlerter).
   * Edge-triggered, not level: a primary that never failed never fires it.
   */
  onRecovered?: () => void;
  /**
   * Called when the secondary serves a request — i.e. the fallback actually
   * worked. Level-triggered (every such request), because it is the "all
   * clear" for `onBothFailed` below: a hard outage ends the moment EITHER feed
   * answers, and onRecovered only reports the primary.
   */
  onSecondaryServed?: () => void;
  /**
   * Called when BOTH feeds failed for a request, with the composite error that
   * is about to be thrown. This is the signal that matters most and that
   * `onFallback` alone cannot express: with the secondary dead too there is no
   * fallback, the tile cache is all that stands between the phone and a 503.
   * For sixteen days in 2026-10 the hourly Sentry message read "still serving
   * the fallback" while nobody was being served anything.
   */
  onBothFailed?: (error: UpstreamError) => void;
}

/** The primary had not answered when the hedge started. It may still succeed. */
export class SlowPrimaryError extends UpstreamError {
  constructor(primary: string, secondary: string, afterMs: number) {
    super(`${primary} slow: no answer in ${afterMs} ms, hedging with ${secondary}`);
    this.name = "SlowPrimaryError";
  }
}

const DAY_MS = 86_400_000;

export class FallbackProvider implements PositionProvider {
  readonly name: string;

  /** True once a fallback has engaged, until the primary serves again. */
  private engaged = false;
  /** UTC day (days since the epoch) the hedge count below belongs to. */
  private hedgeDay = -1;
  private hedgesToday = 0;
  /** UTC day `onHedgeCapReached` last fired for. */
  private capReportedDay = -1;

  constructor(
    private readonly primary: PositionProvider,
    private readonly secondary: PositionProvider,
    private readonly options: FallbackProviderOptions = {},
  ) {
    this.name = `${primary.name}+${secondary.name}`;
  }

  async aircraftInBbox(bbox: Bbox): Promise<ProviderSnapshot> {
    const primary = call(this.primary, bbox);
    const hedgeAfterMs = this.hedgeDelayMs();
    let first = await beforeDeadline(primary, hedgeAfterMs);
    // The cap is checked again here: requests that were all waiting on a slow
    // primary must not walk past it together.
    if (first === undefined && !this.takeHedge()) first = await primary;
    if (first !== undefined) {
      if (first.ok) return this.servePrimary(first.snapshot);
      this.engage(first.error);
      const second = await call(this.secondary, bbox);
      if (second.ok) return this.serveSecondary(second.snapshot);
      return this.lastResortOrThrow(bbox, first.error, second.error);
    }

    // The primary is slow. Ask the secondary too; the first good answer wins,
    // and a failure on one side waits for the other.
    this.engage(new SlowPrimaryError(this.primary.name, this.secondary.name, hedgeAfterMs ?? 0));
    // The request usually returns before the slow primary settles. If it then
    // fails, say why: "slow" alone hides a primary that is timing out. It goes
    // through engage(): another request may have recovered in the meantime,
    // and this failure must be followed by its own "recovered".
    void primary.then((result) => {
      if (result.ok) return;
      try {
        this.engage(result.error);
      } catch {
        /* nobody awaits this: a broken listener must not become an unhandled rejection */
      }
    });
    const secondary = call(this.secondary, bbox);
    // A secondary skipped for an open circuit or by its own request budget
    // was never asked: hand the hedge back.
    void secondary.then((result) => {
      if (!result.ok && wasNotAsked(result.error) && this.hedgesToday > 0) this.hedgesToday--;
    });
    const winner = await Promise.race([
      primary.then((result) => ({ from: "primary" as const, result })),
      secondary.then((result) => ({ from: "secondary" as const, result })),
    ]);
    if (winner.from === "primary") {
      if (winner.result.ok) return this.servePrimary(winner.result.snapshot);
      const second = await secondary;
      if (second.ok) return this.serveSecondary(second.snapshot);
      return this.lastResortOrThrow(bbox, winner.result.error, second.error);
    }
    if (winner.result.ok) return this.serveSecondary(winner.result.snapshot);
    const late = await primary;
    if (late.ok) return this.servePrimary(late.snapshot);
    return this.lastResortOrThrow(bbox, late.error, winner.result.error);
  }

  /**
   * Neither feed served. Before failing the request, ask any feed that was
   * only skipped (its circuit is open). Both are asked at once, so this adds
   * one feed timeout to the request at most; the primary's answer is preferred
   * when both are good.
   */
  private async lastResortOrThrow(
    bbox: Bbox,
    primaryError: unknown,
    secondaryError: unknown,
  ): Promise<ProviderSnapshot> {
    const primaryCall = lastResort(this.primary, bbox, primaryError);
    const secondaryCall = lastResort(this.secondary, bbox, secondaryError);
    const winner = await Promise.race([
      Promise.resolve(primaryCall).then((result) => ({ from: "primary" as const, result })),
      Promise.resolve(secondaryCall).then((result) => ({ from: "secondary" as const, result })),
    ]);
    if (winner.from === "primary" && winner.result?.ok) {
      return this.servePrimary(winner.result.snapshot);
    }
    if (winner.from === "secondary" && winner.result?.ok) {
      // A primary that settled in the same tick still wins.
      const primary = await Promise.race([Promise.resolve(primaryCall), Promise.resolve(null)]);
      if (primary?.ok) return this.servePrimary(primary.snapshot);
      return this.serveSecondary(winner.result.snapshot);
    }
    const primary = await primaryCall;
    if (primary?.ok) return this.servePrimary(primary.snapshot);
    const secondary = await secondaryCall;
    if (secondary?.ok) return this.serveSecondary(secondary.snapshot);
    throw this.bothFailed(primary?.error ?? primaryError, secondary?.error ?? secondaryError);
  }

  /** The hedge delay for this request, or undefined when it must not hedge. */
  private hedgeDelayMs(): number | undefined {
    const { hedgeAfterMs, maxHedgesPerDay } = this.options;
    if (hedgeAfterMs === undefined || hedgeAfterMs <= 0) return undefined;
    if (maxHedgesPerDay === undefined) return hedgeAfterMs;
    return this.hedgeCapReached(maxHedgesPerDay) ? undefined : hedgeAfterMs;
  }

  /** Count one hedge against today's cap. False when the cap is already spent. */
  private takeHedge(): boolean {
    const { maxHedgesPerDay } = this.options;
    if (maxHedgesPerDay !== undefined && this.hedgeCapReached(maxHedgesPerDay)) return false;
    this.hedgesToday++;
    return true;
  }

  /** True when today's hedges are spent; reports that once per UTC day. */
  private hedgeCapReached(cap: number): boolean {
    const day = Math.floor((this.options.now ?? Date.now)() / DAY_MS);
    if (day !== this.hedgeDay) {
      this.hedgeDay = day;
      this.hedgesToday = 0;
    }
    if (this.hedgesToday < cap) return false;
    if (this.capReportedDay !== day) {
      this.capReportedDay = day;
      this.options.onHedgeCapReached?.(cap);
    }
    return true;
  }

  // Listeners run outside any try block around a feed call, so a throwing
  // listener can never be mistaken for a failed feed (and silently send every
  // request to the secondary), nor replace the composite error a caller is
  // about to receive.

  private servePrimary(snapshot: ProviderSnapshot): ProviderSnapshot {
    if (this.engaged) {
      this.engaged = false;
      this.options.onRecovered?.();
    }
    return stamp(snapshot, this.primary.name);
  }

  private serveSecondary(snapshot: ProviderSnapshot): ProviderSnapshot {
    this.options.onSecondaryServed?.();
    return stamp(snapshot, this.secondary.name);
  }

  private engage(primaryError: unknown): void {
    this.engaged = true;
    this.options.onFallback?.(primaryError);
  }

  /** Report and build the error for a request neither feed could serve. */
  private bothFailed(primaryError: unknown, secondaryError: unknown): UpstreamError {
    const error = new UpstreamError(
      `both providers failed: ${this.primary.name} (${describe(primaryError)}); ` +
        `${this.secondary.name} (${describe(secondaryError)})`,
      secondaryError,
    );
    this.options.onBothFailed?.(error);
    return error;
  }
}

type Settled = { ok: true; snapshot: ProviderSnapshot } | { ok: false; error: unknown };

/**
 * One feed call as a promise that never rejects, so the loser of a race is
 * handled. A provider that throws before returning a promise counts as a
 * failed feed too.
 */
function call(provider: PositionProvider, bbox: Bbox): Promise<Settled> {
  return settled(() => provider.aircraftInBbox(bbox));
}

/**
 * The feed's last-resort call, when `error` says it was skipped for an open
 * circuit and the provider offers one. Undefined otherwise: the feed was
 * really asked and really failed, or it is not behind a breaker.
 */
function lastResort(
  provider: PositionProvider,
  bbox: Bbox,
  error: unknown,
): Promise<Settled> | undefined {
  if (!(error instanceof CircuitOpenError)) return undefined;
  const breaker = provider as Partial<LastResortProvider>;
  if (typeof breaker.aircraftInBboxLastResort !== "function") return undefined;
  return settled(() => (breaker as LastResortProvider).aircraftInBboxLastResort(bbox));
}

/** True when the feed was skipped, not called. */
function wasNotAsked(error: unknown): boolean {
  return error instanceof CircuitOpenError || error instanceof QuotaExceededError;
}

function settled(start: () => Promise<ProviderSnapshot>): Promise<Settled> {
  try {
    return start().then(
      (snapshot) => ({ ok: true, snapshot }),
      (error: unknown) => ({ ok: false, error }),
    );
  } catch (error) {
    return Promise.resolve({ ok: false, error });
  }
}

/**
 * The settled call if it lands within `deadlineMs`, else undefined (the call
 * keeps running). No deadline (undefined or 0) simply awaits the call.
 */
async function beforeDeadline(
  call: Promise<Settled>,
  deadlineMs: number | undefined,
): Promise<Settled | undefined> {
  if (deadlineMs === undefined || deadlineMs <= 0) return call;
  let timer: ReturnType<typeof setTimeout> | undefined;
  const deadline = new Promise<undefined>((resolve) => {
    timer = setTimeout(() => resolve(undefined), deadlineMs);
  });
  try {
    return await Promise.race([call, deadline]);
  } finally {
    clearTimeout(timer);
  }
}

/**
 * Name the member that answered when it didn't name itself (stubs, a future
 * adapter that forgets). A real adapter's own stamp wins, so the served
 * snapshot always says "adsbfi", "adsblol" or "adsblolreapi" — never
 * "adsbfi+adsblol".
 */
function stamp(snapshot: ProviderSnapshot, provider: string): ProviderSnapshot {
  return snapshot.provider === undefined ? { ...snapshot, provider } : snapshot;
}

function describe(err: unknown): string {
  return err instanceof Error ? err.message : String(err);
}
