import { describe, expect, it } from "vitest";
import { FallbackProvider, SlowPrimaryError } from "../src/providers/fallback.js";
import {
  type SustainedFallbackAlert,
  SustainedFallbackAlerter,
} from "../src/providers/fallbackAlert.js";
import type { Bbox, PositionProvider, ProviderSnapshot } from "../src/providers/types.js";

const MINUTE = 60_000;

/**
 * The alerter has no timers — it evaluates on each event against an injected
 * clock — so every test here is just "move the clock, fire an event, assert".
 */
function harness(options: { sustainedForMs?: number; minIntervalMs?: number } = {}) {
  let now = 1_000_000;
  const alerts: SustainedFallbackAlert[] = [];
  const alerter = new SustainedFallbackAlerter({
    ...options,
    now: () => now,
    onAlert: (alert) => alerts.push(alert),
  });
  return {
    alerts,
    alerter,
    advance(ms: number) {
      now += ms;
    },
  };
}

describe("SustainedFallbackAlerter", () => {
  it("stays silent for a brief blip", () => {
    const { alerter, alerts, advance } = harness();
    alerter.recordFallback(new Error("boom"));
    advance(10_000);
    alerter.recordFallback(new Error("boom"));
    advance(10_000);
    alerter.recordRecovery();
    expect(alerts).toEqual([]);
  });

  it("alerts once the fallback has been engaged for more than 5 minutes", () => {
    const { alerter, alerts, advance } = harness();
    alerter.recordFallback(new Error("first"));
    advance(4 * MINUTE);
    alerter.recordFallback(new Error("still down"));
    expect(alerts).toEqual([]); // 4 min — not yet

    advance(2 * MINUTE);
    const err = new Error("still down at 6 min");
    alerter.recordFallback(err);
    expect(alerts).toHaveLength(1);
    expect(alerts[0]?.engagedForMs).toBe(6 * MINUTE);
    expect(alerts[0]?.primaryError).toBe(err); // the freshest error, for the alert body
  });

  it("rate-limits to one alert per hour through a long outage", () => {
    const { alerter, alerts, advance } = harness();
    alerter.recordFallback(new Error("down"));
    // Poll every 10 s for three hours, as the iOS clients actually would.
    for (let elapsed = 0; elapsed < 3 * 60 * MINUTE; elapsed += 10_000) {
      advance(10_000);
      alerter.recordFallback(new Error("down"));
    }
    expect(alerts).toHaveLength(3);
  });

  it("resets the clock once the primary has stayed healthy for the quiet window", () => {
    const { alerter, alerts, advance } = harness();
    alerter.recordFallback(new Error("down"));
    advance(4 * MINUTE);
    alerter.recordRecovery();
    advance(2 * MINUTE);

    // A new failure after a held recovery starts from zero — the earlier four
    // minutes must not accumulate into an alert two minutes later.
    alerter.recordFallback(new Error("down again"));
    advance(2 * MINUTE);
    alerter.recordFallback(new Error("down again"));
    expect(alerts).toEqual([]);
  });

  it("does not re-arm the hourly limit on recovery (one flapping incident, one alert)", () => {
    const { alerter, alerts, advance } = harness();
    // Sustain past the threshold to spend the first alert.
    alerter.recordFallback(new Error("down"));
    advance(6 * MINUTE);
    alerter.recordFallback(new Error("down"));
    expect(alerts).toHaveLength(1);

    // Now flap: recover, fail, sustain 6 min, repeatedly, all inside the hour.
    for (let i = 0; i < 5; i++) {
      alerter.recordRecovery();
      alerter.recordFallback(new Error("down"));
      advance(6 * MINUTE);
      alerter.recordFallback(new Error("down"));
    }
    expect(alerts).toHaveLength(1);
  });

  it("alerts on a flapping feed: stray successes don't restart the clock", () => {
    const { alerter, alerts, advance } = harness();
    // The 2026-10-17 shape: mostly failing, one success every ~40 s.
    for (let elapsed = 0; elapsed <= 6 * MINUTE; elapsed += 10_000) {
      if (elapsed % 40_000 === 0) alerter.recordRecovery();
      else alerter.recordFallback(new Error("flapping"));
      advance(10_000);
    }
    expect(alerts).toHaveLength(1);
  });

  it("stays silent for isolated blips spread out over time", () => {
    const { alerter, alerts, advance } = harness();
    for (let i = 0; i < 10; i++) {
      alerter.recordFallback(new Error("blip"));
      advance(10_000);
      alerter.recordRecovery();
      advance(10 * MINUTE);
    }
    expect(alerts).toEqual([]);
  });

  it("reports engagement state", () => {
    const { alerter } = harness();
    expect(alerter.isEngaged).toBe(false);
    alerter.recordFallback(new Error("down"));
    expect(alerter.isEngaged).toBe(true);
    alerter.recordRecovery();
    expect(alerter.isEngaged).toBe(false);
  });

  it("honours custom thresholds", () => {
    const { alerter, alerts, advance } = harness({ sustainedForMs: 1_000, minIntervalMs: 5_000 });
    alerter.recordFallback(new Error("down"));
    advance(1_500);
    alerter.recordFallback(new Error("down"));
    advance(1_500);
    alerter.recordFallback(new Error("down")); // inside the 5 s rate limit
    expect(alerts).toHaveLength(1);
    advance(5_000);
    alerter.recordFallback(new Error("down"));
    expect(alerts).toHaveLength(2);
  });

  it("names the real failure when a hedge crosses the threshold", () => {
    // 2026-12-14: each request reported "slow" at the hedge and the timeout
    // five seconds later; the alert fired on a hedge and said "slow".
    const { alerter, alerts, advance } = harness();
    const timeout = new Error("adsbfi request failed: This operation was aborted");
    for (let i = 0; i < 3; i++) {
      alerter.recordFallback(new SlowPrimaryError("adsbfi", "adsblolreapi", 2000));
      advance(5_000);
      if (i < 2) alerter.recordFallback(timeout);
      advance(3 * MINUTE - 5_000);
    }
    expect(alerts).toHaveLength(1);
    expect(alerts[0]?.primaryError).toBe(timeout);
  });

  it("still says slow when the primary has only been slow", () => {
    const { alerter, alerts, advance } = harness();
    const slow = new SlowPrimaryError("adsbfi", "adsblolreapi", 2000);
    alerter.recordFallback(slow);
    advance(6 * MINUTE);
    alerter.recordFallback(slow);
    expect(alerts[0]?.primaryError).toBe(slow);
  });

  it("forgets a failure once the primary has served again", () => {
    const { alerter, alerts, advance } = harness();
    alerter.recordFallback(new Error("HTTP 521"));
    advance(MINUTE);
    alerter.recordRecovery();
    advance(MINUTE);
    const slow = new SlowPrimaryError("adsbfi", "adsblolreapi", 2000);
    alerter.recordFallback(slow);
    advance(5 * MINUTE);
    alerter.recordFallback(slow);
    expect(alerts[0]?.primaryError).toBe(slow);
  });

  it("drops an old failure once the primary is only slow", () => {
    // Nothing reports a late answer from a primary that lost the hedge race,
    // so a hedge that no failure followed is the sign it has stopped failing.
    const { alerter, alerts, advance } = harness();
    const slow = () => new SlowPrimaryError("adsbfi", "adsblolreapi", 2000);
    alerter.recordFallback(slow());
    advance(5_000);
    alerter.recordFallback(new Error("HTTP 521"));
    for (let i = 0; i < 6; i++) {
      advance(MINUTE);
      alerter.recordFallback(slow());
    }
    expect(alerts).toHaveLength(1);
    expect(alerts[0]?.primaryError).toBeInstanceOf(SlowPrimaryError);
  });
});

describe("FallbackProvider feeding the alerter", () => {
  it("reports the timeout, not the hedge, for a primary that hangs and then fails", async () => {
    let now = 1_000_000;
    const alerts: SustainedFallbackAlert[] = [];
    const alerter = new SustainedFallbackAlerter({
      now: () => now,
      onAlert: (alert) => alerts.push(alert),
    });
    const timeout = new Error("primary timed out");
    const primary: PositionProvider = {
      name: "primary",
      aircraftInBbox: () =>
        new Promise<ProviderSnapshot>((_, reject) => setTimeout(() => reject(timeout), 30)),
    };
    const secondary: PositionProvider = {
      name: "secondary",
      async aircraftInBbox() {
        return { fetchedAt: 2, aircraft: [] };
      },
    };
    const fallback = new FallbackProvider(primary, secondary, {
      hedgeAfterMs: 5,
      onFallback: (error) => alerter.recordFallback(error),
      onRecovered: () => alerter.recordRecovery(),
    });
    for (let i = 0; i < 3; i++) {
      await fallback.aircraftInBbox(BBOX); // served by the secondary
      await new Promise((resolve) => setTimeout(resolve, 60)); // the primary fails late
      now += 3 * MINUTE;
    }
    expect(alerts).toHaveLength(1);
    expect(alerts[0]?.primaryError).toBe(timeout);
  });
});

/** Stub provider that flips between throwing and succeeding on demand. */
function flakyPrimary() {
  let failing = false;
  const provider: PositionProvider = {
    name: "primary",
    async aircraftInBbox(): Promise<ProviderSnapshot> {
      if (failing) throw new Error("primary down");
      return { fetchedAt: 1, aircraft: [] };
    },
  };
  return {
    provider,
    fail() {
      failing = true;
    },
    heal() {
      failing = false;
    },
  };
}

const BBOX: Bbox = { lamin: 37, lomin: -123, lamax: 38, lomax: -122 };

describe("FallbackProvider onRecovered", () => {
  const secondary: PositionProvider = {
    name: "secondary",
    async aircraftInBbox() {
      return { fetchedAt: 2, aircraft: [] };
    },
  };

  it("fires on the first primary success after a fallback, and only then", async () => {
    const primary = flakyPrimary();
    const events: string[] = [];
    const fallback = new FallbackProvider(primary.provider, secondary, {
      onFallback: () => events.push("fallback"),
      onRecovered: () => events.push("recovered"),
    });

    await fallback.aircraftInBbox(BBOX); // healthy — no events
    primary.fail();
    await fallback.aircraftInBbox(BBOX);
    await fallback.aircraftInBbox(BBOX);
    primary.heal();
    await fallback.aircraftInBbox(BBOX); // the recovery edge
    await fallback.aircraftInBbox(BBOX); // still healthy — silent

    expect(events).toEqual(["fallback", "fallback", "recovered"]);
  });

  it("never fires for a provider that has always been healthy", async () => {
    const events: string[] = [];
    const fallback = new FallbackProvider(flakyPrimary().provider, secondary, {
      onRecovered: () => events.push("recovered"),
    });
    await fallback.aircraftInBbox(BBOX);
    await fallback.aircraftInBbox(BBOX);
    expect(events).toEqual([]);
  });
});
