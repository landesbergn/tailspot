import {
  type Bbox,
  type LastResortProvider,
  type PositionProvider,
  type ProviderSnapshot,
  UpstreamError,
} from "./types.js";

/**
 * Circuit breaker around one position feed.
 *
 * WHY: without it, a failing feed is retried on every request. During an
 * adsb.fi outage each phone poll waited up to the 8 s timeout before the
 * fallback even started, and each retried 429 deepened the hole: adsb.fi's
 * terms count 4xx answers toward a temporary IP ban, and adsb.lol's 429s
 * all come out of the same 500-a-day quota.
 *
 * States:
 *   - CLOSED: requests pass through. A 429, 403 or 401 opens the circuit at once
 *     (the upstream has said "stop"); any other failure opens it after
 *     `failureThreshold` failures in a row.
 *   - OPEN: requests fail immediately with CircuitOpenError, no network. The
 *     FallbackProvider then goes straight to the other feed.
 *   - HALF-OPEN: once the cooldown has passed, exactly one request is let
 *     through as a trial. Success closes the circuit; failure reopens it with
 *     the cooldown doubled (capped at `maxCooldownMs`).
 *
 * LAST RESORT: an open circuit protects a feed from being hammered, but it
 * must not be what takes the product down. From 2026-12-02 to 12-04 adsb.fi
 * was degraded, not dead: 70% of live attempts were answered (about half in
 * the worst hours) and the rest timed out, which opened its circuit 92 times
 * for up to 10 minutes, and re-api's 16 times. 77 of the 101 `/v1/aircraft`
 * 503s in that spell were sent while adsb.fi's circuit was open, 62 of them
 * with BOTH circuits open and neither feed even asked. A replay of that spell
 * through this code put the gain at about a fifth fewer 503s: most of them
 * fell in minutes when both feeds really were failing.
 * `aircraftInBboxLastResort` is for that moment:
 * it calls a feed whose circuit is open for failures or timeouts, and never
 * one that answered 429, 403 or 401.
 *
 * The cooldown is the upstream's own Retry-After when it sent one. After a
 * 429, 403 or 401 it is honoured up to `maxRetryAfterMs` (an hour): on
 * 2026-12-08 re-api said `retry-after=960`, the old 10-minute ceiling re-tried
 * it at 12 minutes and drew a second 429, and repeated 429s can revoke the
 * key. A day-long reset is still re-tried once an hour, which costs 23
 * requests, not hundreds. Any other cooldown stays within
 * [`minCooldownMs`, `maxCooldownMs`].
 */

export interface CircuitBreakerOptions {
  /** Consecutive non-429/403/401 failures that open the circuit. Default 3. */
  failureThreshold?: number;
  /** First cooldown after opening, when the upstream gave no Retry-After. Default 30 s. */
  baseCooldownMs?: number;
  /** Floor for any cooldown. Default 10 s. */
  minCooldownMs?: number;
  /** Ceiling for a cooldown we chose (the base one and its doublings). Default 10 min. */
  maxCooldownMs?: number;
  /** Ceiling for a Retry-After that came with a 429, 403 or 401. Default 1 h. */
  maxRetryAfterMs?: number;
  /** Injectable clock (unix ms). */
  now?: () => number;
  /** Fired when the circuit opens (or re-opens after a failed trial). */
  onOpen?: (event: CircuitOpenEvent) => void;
  /** Fired when a trial succeeds and the circuit closes. */
  onClose?: (event: { provider: string; openForMs: number }) => void;
}

export interface CircuitOpenEvent {
  provider: string;
  /** How long until the next trial request (ms). */
  cooldownMs: number;
  /** The failure that opened it. */
  error: unknown;
  /** True when the upstream itself said stop (HTTP 429, 403 or 401). */
  rejected: boolean;
}

/** The circuit is open: the feed was not called. */
export class CircuitOpenError extends UpstreamError {
  /** `retryInMs` undefined means a trial request is in flight right now. */
  constructor(provider: string, retryInMs: number | undefined, lastError: unknown) {
    const why = lastError instanceof Error ? lastError.message : String(lastError);
    const when =
      retryInMs === undefined
        ? "trial request in flight"
        : `next try in ${Math.ceil(retryInMs / 1000)} s`;
    super(`${provider} circuit open, ${when} (after: ${why})`, lastError);
    this.name = "CircuitOpenError";
  }
}

type State = "closed" | "open" | "half-open";

export class CircuitBreakerProvider implements LastResortProvider {
  readonly name: string;
  private readonly failureThreshold: number;
  private readonly baseCooldownMs: number;
  private readonly minCooldownMs: number;
  private readonly maxCooldownMs: number;
  private readonly maxRetryAfterMs: number;
  private readonly now: () => number;

  private state: State = "closed";
  private consecutiveFailures = 0;
  private openUntil = 0;
  private openedAt = 0;
  /** Cooldown used for the most recent opening; doubles on a failed trial. */
  private lastCooldownMs = 0;
  private lastError: unknown;
  /** True while the circuit is open because the upstream said stop (429/403/401). */
  private openedByRejection = false;
  /** True while a last-resort call is out; at most one at a time. */
  private lastResortInFlight = false;

  constructor(
    private readonly inner: PositionProvider,
    private readonly options: CircuitBreakerOptions = {},
  ) {
    this.name = inner.name;
    this.failureThreshold = options.failureThreshold ?? 3;
    this.baseCooldownMs = options.baseCooldownMs ?? 30_000;
    this.minCooldownMs = options.minCooldownMs ?? 10_000;
    this.maxCooldownMs = options.maxCooldownMs ?? 10 * 60_000;
    this.maxRetryAfterMs = Math.max(this.maxCooldownMs, options.maxRetryAfterMs ?? 60 * 60_000);
    this.now = options.now ?? Date.now;
  }

  /** Current state, for /readyz-style reporting and tests. */
  get currentState(): State {
    if (this.state === "open" && this.now() >= this.openUntil) return "half-open";
    return this.state;
  }

  async aircraftInBbox(bbox: Bbox): Promise<ProviderSnapshot> {
    const now = this.now();
    if (this.state === "half-open") {
      // A trial is already in flight; everyone else keeps failing fast.
      throw new CircuitOpenError(this.name, undefined, this.lastError);
    }
    if (this.state === "open") {
      if (now < this.openUntil) {
        throw new CircuitOpenError(this.name, this.openUntil - now, this.lastError);
      }
      this.state = "half-open";
    }
    const trial = this.state === "half-open";

    let snapshot: ProviderSnapshot;
    try {
      snapshot = await this.inner.aircraftInBbox(bbox);
    } catch (err) {
      this.recordFailure(err, this.stillTrial(trial));
      throw err;
    }
    this.recordSuccess(this.stillTrial(trial));
    return snapshot;
  }

  /**
   * A last-resort call can settle the circuit while the trial is out (close it
   * on a success, reopen it on a 429). The trial's own result then counts as
   * an ordinary one: it must not reopen a circuit on one failure, nor close
   * one the upstream has just asked us to leave alone.
   */
  private stillTrial(trial: boolean): boolean {
    return trial && this.state === "half-open";
  }

  /**
   * Call the feed even though its circuit is open. For the caller that has
   * nothing else: the other feed failed too and the alternative is a 503.
   *
   * Refused (CircuitOpenError) while the circuit is open because the upstream
   * answered 429, 403 or 401: that is the upstream saying stop, adsb.fi counts
   * 4xx answers toward an IP ban and repeated 429s can revoke the re-api key.
   * A success closes the circuit. A failure leaves the cooldown as it was,
   * unless it is a rejection, which is recorded like any other.
   *
   * One at a time: while a last-resort call is out, others are refused. The
   * open circuit still has to keep a failing feed from being asked on every
   * request.
   */
  async aircraftInBboxLastResort(bbox: Bbox): Promise<ProviderSnapshot> {
    // Closed, or the cooldown has run out: the ordinary rules apply.
    if (this.state === "closed" || (this.state === "open" && this.now() >= this.openUntil)) {
      return this.aircraftInBbox(bbox);
    }
    if (this.openedByRejection || this.lastResortInFlight) {
      const retryInMs =
        this.state === "open" ? Math.max(0, this.openUntil - this.now()) : undefined;
      throw new CircuitOpenError(this.name, retryInMs, this.lastError);
    }
    let snapshot: ProviderSnapshot;
    this.lastResortInFlight = true;
    try {
      snapshot = await this.inner.aircraftInBbox(bbox);
    } catch (err) {
      if (isRejection(err)) this.recordFailure(err, false);
      else this.lastError = err;
      throw err;
    } finally {
      this.lastResortInFlight = false;
    }
    // An ordinary request may have closed the circuit while this one was out.
    this.recordSuccess((this.state as State) !== "closed");
    return snapshot;
  }

  private recordSuccess(trial: boolean): void {
    this.consecutiveFailures = 0;
    if (trial) {
      const openForMs = this.now() - this.openedAt;
      this.state = "closed";
      this.lastCooldownMs = 0;
      this.openedByRejection = false;
      try {
        this.options.onClose?.({ provider: this.name, openForMs });
      } catch {
        /* a broken listener must not fail a good response */
      }
    }
  }

  private recordFailure(err: unknown, trial: boolean): void {
    this.lastError = err;
    const rejected = isRejection(err);
    this.consecutiveFailures++;
    if (!trial && !rejected && this.consecutiveFailures < this.failureThreshold) return;

    const asked =
      err instanceof UpstreamError && err.retryAfterSeconds !== undefined
        ? err.retryAfterSeconds * 1000
        : undefined;
    const backoff =
      trial && this.lastCooldownMs > 0 ? this.lastCooldownMs * 2 : this.baseCooldownMs;
    const ceiling = rejected && asked !== undefined ? this.maxRetryAfterMs : this.maxCooldownMs;
    const cooldownMs = clamp(asked ?? backoff, this.minCooldownMs, ceiling);

    const now = this.now();
    // A request that was already in flight when the circuit opened can fail
    // afterwards. It must not SHORTEN the cooldown (a late timeout after a
    // 10-minute Retry-After would otherwise re-probe after 30 s) and is not a
    // new opening worth announcing; it may only extend the current one.
    if (this.state === "open" && !trial) {
      if (rejected) this.openedByRejection = true;
      if (now + cooldownMs > this.openUntil) {
        this.openUntil = now + cooldownMs;
        this.lastCooldownMs = cooldownMs;
      }
      return;
    }
    if (this.state === "closed") this.openedAt = now;
    this.state = "open";
    this.openedByRejection = rejected;
    this.openUntil = now + cooldownMs;
    this.lastCooldownMs = cooldownMs;
    try {
      this.options.onOpen?.({ provider: this.name, cooldownMs, error: err, rejected });
    } catch {
      /* a broken listener must not mask the upstream error */
    }
  }
}

/**
 * True when the upstream itself said stop. 401 joins 429/403 for the keyed
 * adsb.lol re-api: a bad or revoked key is a refusal to stop asking about,
 * and it should page, not count down.
 */
function isRejection(err: unknown): boolean {
  const status = err instanceof UpstreamError ? err.status : undefined;
  return status === 429 || status === 403 || status === 401;
}

function clamp(v: number, lo: number, hi: number): number {
  return Math.min(hi, Math.max(lo, v));
}
