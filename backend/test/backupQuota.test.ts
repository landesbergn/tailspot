import { describe, expect, it } from "vitest";
import {
  type BackupQuotaLimits,
  QuotaExceededError,
  type QuotaLimitedEvent,
  QuotaProvider,
  REAPI_LIMITS,
  isPacedRefusal,
} from "../src/providers/backupQuota.js";
import { CircuitBreakerProvider, CircuitOpenError } from "../src/providers/circuitBreaker.js";
import { FallbackProvider } from "../src/providers/fallback.js";
import { selectProvider } from "../src/providers/index.js";
import {
  type Bbox,
  type PositionProvider,
  type ProviderSnapshot,
  UpstreamError,
} from "../src/providers/types.js";

const BBOX: Bbox = { lamin: 37.0, lomin: -123.0, lamax: 38.0, lomax: -122.0 };
const HOUR = 3_600_000;
const MIN = 60_000;
/** 2026-12-08T21:00:00Z, the top of a clock hour. */
const T0 = Date.UTC(2026, 11, 8, 21, 0, 0);

/** A feed that answers, or throws whatever `next` holds. Counts real calls. */
function feed(name = "backup") {
  const state = { calls: 0, next: undefined as Error | undefined };
  const provider: PositionProvider = {
    name,
    async aircraftInBbox(): Promise<ProviderSnapshot> {
      state.calls++;
      if (state.next) throw state.next;
      return { fetchedAt: 1, aircraft: [] };
    },
  };
  return { provider, state };
}

function quota(limits: BackupQuotaLimits, inner: PositionProvider, startAt = T0) {
  const clock = { now: startAt };
  const events: QuotaLimitedEvent[] = [];
  const provider = new QuotaProvider(inner, {
    limits,
    now: () => clock.now,
    onLimited: (e) => events.push(e),
  });
  return { provider, clock, events };
}

/** Ask once; true when the request reached the feed. */
async function ask(provider: PositionProvider): Promise<boolean> {
  try {
    await provider.aircraftInBbox(BBOX);
    return true;
  } catch (err) {
    if (err instanceof QuotaExceededError) return false;
    throw err;
  }
}

describe("QuotaProvider", () => {
  it("carries the portal's limits for the re-api key", () => {
    expect(REAPI_LIMITS).toMatchObject({ perHour: 300, perDay: 1000 });
  });

  it("lets the burst through at the top of the hour, then holds an even pace", async () => {
    const { provider: inner, state } = feed();
    const { provider, clock } = quota(
      { perHour: 300, perDay: 1000, hourBurst: 30, pacedRefreshMs: 30_000 },
      inner,
    );
    for (let i = 0; i < 30; i++) expect(await ask(provider)).toBe(true);
    expect(await ask(provider)).toBe(false);
    expect(state.calls).toBe(30);

    // 270 more over the hour is 4.5 a minute: ten minutes later, 45 more.
    clock.now = T0 + 10 * MIN;
    let granted = 0;
    for (let i = 0; i < 100; i++) if (await ask(provider)) granted++;
    expect(granted).toBe(45);
  });

  it("does not pace an outage that starts late in the hour", async () => {
    const { provider: inner } = feed();
    const { provider } = quota(REAPI_LIMITS, inner, T0 + 40 * MIN);
    // The unused share of the first 40 minutes is banked: 30 + 270 * 2/3 = 210.
    let granted = 0;
    for (let i = 0; i < 250; i++) if (await ask(provider)) granted++;
    expect(granted).toBe(210);
  });

  it("never sends more than the hourly limit, and starts again at the clock hour", async () => {
    const { provider: inner, state } = feed();
    const { provider, clock } = quota(REAPI_LIMITS, inner);
    // Hammer it every 5 s for the whole hour.
    for (let t = 0; t < HOUR; t += 5000) {
      clock.now = T0 + t;
      await ask(provider);
    }
    expect(state.calls).toBeLessThanOrEqual(300);
    expect(state.calls).toBeGreaterThan(290);

    clock.now = T0 + HOUR;
    expect(await ask(provider)).toBe(true);
    expect(provider.usage.hour).toBe(1);
  });

  it("replays 2026-12-08: 7 requests a minute from 21:01 never empties the hour", async () => {
    const { provider: inner, state } = feed();
    const { provider, clock } = quota(REAPI_LIMITS, inner);
    let longestGapMs = 0;
    let lastGrant = T0 + 108_000;
    // One request every 8.5 s from 21:01:48 to 22:00, as the backup saw that night.
    for (let t = 108_000; t < HOUR; t += 8500) {
      clock.now = T0 + t;
      if (await ask(provider)) {
        longestGapMs = Math.max(longestGapMs, clock.now - lastGrant);
        lastGrant = clock.now;
      }
    }
    // Unpaced, the 300th request went out at 21:43:49 and the next 16 minutes were dark.
    expect(state.calls).toBeLessThanOrEqual(300);
    expect(lastGrant).toBeGreaterThan(T0 + 59 * MIN);
    // A refresh is never further than two polls away, well inside the 60 s last-good window.
    expect(longestGapMs).toBeLessThanOrEqual(17_000);
  });

  it("stops at the daily limit until 00:00 UTC", async () => {
    const { provider: inner, state } = feed();
    // From 10:00 UTC, so the five hours stay inside one day.
    const start = T0 - 11 * HOUR;
    const { provider, clock, events } = quota(REAPI_LIMITS, inner, start);
    // Five hours of constant demand: three full hours, then what the day has left.
    for (let t = 0; t < 5 * HOUR; t += 2000) {
      clock.now = start + t;
      await ask(provider);
    }
    expect(state.calls).toBe(1000);
    expect(events.map((e) => e.reason)).toContain("day");

    clock.now = Date.UTC(2026, 11, 9, 0, 0, 0);
    expect(await ask(provider)).toBe(true);
    expect(provider.usage).toEqual({ hour: 1, day: 1 });
  });

  it("paces what the day has left when that is less than an hour's worth", async () => {
    const { provider: inner, state } = feed();
    const { provider, clock } = quota(
      { perHour: 300, perDay: 340, hourBurst: 30, pacedRefreshMs: 30_000 },
      inner,
    );
    for (let t = 0; t < HOUR; t += 2000) {
      clock.now = T0 + t;
      await ask(provider);
    }
    expect(state.calls).toBeGreaterThan(290);
    const usedBefore = state.calls;
    // The second hour has about 40 left: 30 at once, the rest spread to the end.
    clock.now = T0 + HOUR;
    let atOnce = 0;
    for (let i = 0; i < 60; i++) if (await ask(provider)) atOnce++;
    expect(atOnce).toBe(30);
    clock.now = T0 + HOUR + 59 * MIN;
    for (let i = 0; i < 60; i++) await ask(provider);
    expect(state.calls).toBeLessThanOrEqual(340);
    expect(state.calls - usedBefore).toBeGreaterThan(30);
  });

  it("when ahead of pace, still asks for a tile it has nothing recent for", async () => {
    const { provider: inner, state } = feed();
    const limits = { perHour: 100, perDay: 1000, hourBurst: 30, pacedRefreshMs: 30_000 };
    const { provider, clock } = quota(limits, inner);
    for (let i = 0; i < 40; i++) await ask(provider);
    expect(state.calls).toBe(30);
    // Another tile: a phone somewhere new must not be turned away by pacing.
    const elsewhere: Bbox = { lamin: 51, lomin: -1, lamax: 52, lomax: 0 };
    await provider.aircraftInBbox(elsewhere);
    await expect(provider.aircraftInBbox(elsewhere)).rejects.toMatchObject({ reason: "pace" });
    // The first tile again once its answer is 30 s old, and not before.
    clock.now = T0 + 29_000;
    expect(await ask(provider)).toBe(false);
    clock.now = T0 + 30_000;
    expect(await ask(provider)).toBe(true);
    expect(state.calls).toBe(32);
  });

  it("the hourly limit is hard even for tiles with nothing recent", async () => {
    const { provider: inner, state } = feed();
    const { provider } = quota(REAPI_LIMITS, inner);
    for (let i = 0; i < 400; i++) {
      const tile: Bbox = { lamin: i, lomin: 0, lamax: i + 1, lomax: 1 };
      await provider.aircraftInBbox(tile).catch(() => {});
    }
    expect(state.calls).toBe(300);
    await expect(provider.aircraftInBbox(BBOX)).rejects.toMatchObject({ reason: "hour" });
  });

  it("does not count a request the circuit breaker skipped", async () => {
    const inner: PositionProvider = {
      name: "backup",
      async aircraftInBbox() {
        throw new CircuitOpenError("backup", 30_000, new Error("down"));
      },
    };
    const { provider } = quota(REAPI_LIMITS, inner);
    await expect(provider.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(provider.usage).toEqual({ hour: 0, day: 0 });
  });

  it("counts a request that was sent and failed", async () => {
    const { provider: inner, state } = feed();
    state.next = new UpstreamError("backup request failed");
    const { provider } = quota(REAPI_LIMITS, inner);
    await expect(provider.aircraftInBbox(BBOX)).rejects.toThrow("backup request failed");
    expect(provider.usage).toEqual({ hour: 1, day: 1 });
  });

  it("takes a 429 as the hour being spent, whatever our own count says", async () => {
    const { provider: inner, state } = feed();
    const { provider, clock, events } = quota(REAPI_LIMITS, inner, T0 + 44 * MIN);
    state.next = new UpstreamError("backup returned HTTP 429", undefined, {
      status: 429,
      retryAfterSeconds: 960,
    });
    await expect(provider.aircraftInBbox(BBOX)).rejects.toThrow("429");
    state.next = undefined;

    clock.now = T0 + 50 * MIN;
    await expect(provider.aircraftInBbox(BBOX)).rejects.toMatchObject({ reason: "hour" });
    expect(state.calls).toBe(1);
    // The upstream's limit, already reported as a rejection: not ours to announce.
    expect(events).toEqual([]);

    clock.now = T0 + HOUR;
    expect(await ask(provider)).toBe(true);
  });

  it("waits exactly as long as a 429 asks, even a little past the hour", async () => {
    const { provider: inner, state } = feed();
    // 21:58, and the upstream asks for 10 minutes: not the daily limit.
    const { provider, clock } = quota(REAPI_LIMITS, inner, T0 + 58 * MIN);
    state.next = new UpstreamError("backup returned HTTP 429", undefined, {
      status: 429,
      retryAfterSeconds: 600,
    });
    await expect(provider.aircraftInBbox(BBOX)).rejects.toThrow("429");
    state.next = undefined;
    clock.now = T0 + 67 * MIN;
    expect(await ask(provider)).toBe(false);
    clock.now = T0 + 68 * MIN;
    expect(await ask(provider)).toBe(true);
  });

  it("a 429 with no Retry-After blocks until the clock hour ends", async () => {
    const { provider: inner, state } = feed();
    const { provider, clock } = quota(REAPI_LIMITS, inner, T0 + 20 * MIN);
    state.next = new UpstreamError("backup returned HTTP 429", undefined, { status: 429 });
    await expect(provider.aircraftInBbox(BBOX)).rejects.toThrow("429");
    state.next = undefined;
    clock.now = T0 + 59 * MIN;
    await expect(provider.aircraftInBbox(BBOX)).rejects.toMatchObject({ reason: "hour" });
    clock.now = T0 + HOUR;
    expect(await ask(provider)).toBe(true);
  });

  it("a request that failed does not make its tile recent", async () => {
    const { provider: inner, state } = feed();
    const { provider } = quota(REAPI_LIMITS, inner);
    const elsewhere: Bbox = { lamin: 51, lomin: -1, lamax: 52, lomax: 0 };
    for (let i = 0; i < 40; i++) await ask(provider);
    expect(state.calls).toBe(30);
    // Ahead of pace now. The backup times out for a tile it has never answered:
    // the cache has nothing, so the next poll must be allowed to try again.
    state.next = new UpstreamError("backup request failed");
    await expect(provider.aircraftInBbox(elsewhere)).rejects.toThrow("backup request failed");
    state.next = undefined;
    await provider.aircraftInBbox(elsewhere);
    await expect(provider.aircraftInBbox(elsewhere)).rejects.toMatchObject({ reason: "pace" });
  });

  it("takes a 429 whose Retry-After runs past the hour as the day being spent", async () => {
    const { provider: inner, state } = feed();
    const { provider, clock } = quota(REAPI_LIMITS, inner);
    state.next = new UpstreamError("backup returned HTTP 429", undefined, {
      status: 429,
      retryAfterSeconds: 3 * 3600,
    });
    await expect(provider.aircraftInBbox(BBOX)).rejects.toThrow("429");
    state.next = undefined;

    clock.now = T0 + HOUR;
    await expect(provider.aircraftInBbox(BBOX)).rejects.toMatchObject({ reason: "day" });
    clock.now = T0 + 2 * HOUR + 59 * MIN;
    expect(await ask(provider)).toBe(false);
    clock.now = Date.UTC(2026, 11, 9, 0, 0, 1);
    expect(await ask(provider)).toBe(true);
  });

  it("reports a refusal once per kind per clock hour", async () => {
    const { provider: inner } = feed();
    const { provider, clock, events } = quota(
      { perHour: 10, perDay: 100, hourBurst: 2, pacedRefreshMs: 30_000 },
      inner,
    );
    for (let i = 0; i < 6; i++) await ask(provider);
    expect(events.map((e) => e.reason)).toEqual(["pace"]);
    expect(events[0]).toMatchObject({ provider: "backup", usedThisHour: 2, usedToday: 2 });

    clock.now = T0 + HOUR;
    for (let i = 0; i < 6; i++) await ask(provider);
    expect(events.map((e) => e.reason)).toEqual(["pace", "pace"]);
  });

  it("a throwing listener does not change the error", async () => {
    const { provider: inner } = feed();
    const provider = new QuotaProvider(inner, {
      limits: { perHour: 10, perDay: 0, hourBurst: 0, pacedRefreshMs: 30_000 },
      now: () => T0,
      onLimited: () => {
        throw new Error("listener broke");
      },
    });
    await expect(provider.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(QuotaExceededError);
  });

  it("holds a last-resort call to the same budget and passes it to the breaker", async () => {
    const { provider: inner, state } = feed();
    const breaker = new CircuitBreakerProvider(inner, { now: () => T0 });
    const { provider } = quota(
      { perHour: 10, perDay: 100, hourBurst: 1, pacedRefreshMs: 30_000 },
      breaker,
    );
    await provider.aircraftInBboxLastResort(BBOX);
    expect(state.calls).toBe(1);
    await expect(provider.aircraftInBboxLastResort(BBOX)).rejects.toBeInstanceOf(
      QuotaExceededError,
    );
    expect(state.calls).toBe(1);
  });
});

describe("isPacedRefusal", () => {
  const limits = REAPI_LIMITS;
  const paced = new QuotaExceededError("s", "pace", 31, 31, limits);
  it("is true for a paced refusal, alone or behind a both-failed error", () => {
    expect(isPacedRefusal(paced)).toBe(true);
    expect(isPacedRefusal(new UpstreamError("both providers failed", paced))).toBe(true);
  });
  it("is false when the hour or day is spent, and for real feed failures", () => {
    expect(isPacedRefusal(new QuotaExceededError("s", "hour", 300, 300, limits))).toBe(false);
    expect(isPacedRefusal(new QuotaExceededError("s", "day", 0, 1000, limits))).toBe(false);
    expect(isPacedRefusal(new UpstreamError("both providers failed", new Error("x")))).toBe(false);
    expect(isPacedRefusal(undefined)).toBe(false);
  });
});

describe("FallbackProvider with a budgeted backup", () => {
  it("hands the hedge back when the backup's budget refused it", async () => {
    let releasePrimary: (s: ProviderSnapshot) => void = () => {};
    const primary: PositionProvider = {
      name: "p",
      aircraftInBbox: () =>
        new Promise<ProviderSnapshot>((resolve) => {
          releasePrimary = resolve;
        }),
    };
    const { provider: inner, state } = feed("s");
    const { provider: backup } = quota(
      { perHour: 10, perDay: 0, hourBurst: 0, pacedRefreshMs: 30_000 },
      inner,
    );
    let capReached = 0;
    const fallback = new FallbackProvider(primary, backup, {
      hedgeAfterMs: 5,
      maxHedgesPerDay: 1,
      now: () => T0,
      onHedgeCapReached: () => capReached++,
    });
    for (let i = 0; i < 3; i++) {
      const pending = fallback.aircraftInBbox(BBOX);
      await new Promise((r) => setTimeout(r, 20));
      releasePrimary({ fetchedAt: 7, aircraft: [] });
      expect((await pending).fetchedAt).toBe(7);
    }
    // Every hedge was refused by the budget, so none was spent.
    expect(state.calls).toBe(0);
    expect(capReached).toBe(0);
  });

  it("fails with both reasons when the primary is down and the budget refuses", async () => {
    const primary: PositionProvider = {
      name: "p",
      async aircraftInBbox() {
        throw new UpstreamError("p request failed");
      },
    };
    const { provider: inner } = feed("s");
    const { provider: backup } = quota(
      { perHour: 10, perDay: 0, hourBurst: 0, pacedRefreshMs: 30_000 },
      inner,
    );
    const fallback = new FallbackProvider(primary, backup);
    await expect(fallback.aircraftInBbox(BBOX)).rejects.toThrow(
      /both providers failed: p \(p request failed\); s \(s request budget: today's requests are spent/,
    );
  });
});

describe("selectProvider with a re-api key", () => {
  it("budgets the keyed feed when it is the only provider too", () => {
    const provider = selectProvider({ POSITION_PROVIDER: "adsblolreapi", ADSBLOL_REAPI_KEY: "k" });
    expect(provider).toBeInstanceOf(QuotaProvider);
    expect(provider.name).toBe("adsblolreapi");
  });

  it("puts the keyed backup behind the budget", async () => {
    const events: QuotaLimitedEvent[] = [];
    const provider = selectProvider(
      { ADSBLOL_REAPI_KEY: "k" },
      {},
      {},
      {
        limits: { perHour: 10, perDay: 0, hourBurst: 0, pacedRefreshMs: 30_000 },
        onLimited: (e) => events.push(e),
      },
    );
    expect(provider.name).toBe("adsbfi+adsblolreapi");
    const secondary = (provider as unknown as { secondary: PositionProvider }).secondary;
    expect(secondary).toBeInstanceOf(QuotaProvider);
    await expect(secondary.aircraftInBbox(BBOX)).rejects.toMatchObject({ reason: "day" });
    expect(events.map((e) => e.provider)).toEqual(["adsblolreapi"]);
  });

  it("leaves the public adsb.lol fallback as it was", () => {
    const provider = selectProvider({});
    const secondary = (provider as unknown as { secondary: PositionProvider }).secondary;
    expect(secondary).toBeInstanceOf(CircuitBreakerProvider);
  });
});
