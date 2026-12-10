import { describe, expect, it } from "vitest";
import { retryAfterSeconds } from "../src/providers/adsblol.js";
import {
  CircuitBreakerProvider,
  CircuitOpenError,
  type CircuitOpenEvent,
} from "../src/providers/circuitBreaker.js";
import { FallbackProvider } from "../src/providers/fallback.js";
import {
  type Bbox,
  type PositionProvider,
  type ProviderSnapshot,
  UpstreamError,
} from "../src/providers/types.js";

const BBOX: Bbox = { lamin: 37.5, lomin: -122.5, lamax: 38, lomax: -122 };

class ScriptedProvider implements PositionProvider {
  calls = 0;
  /** Each entry is the next outcome; the last repeats. */
  constructor(
    readonly name: string,
    private readonly outcomes: Array<"ok" | UpstreamError | Error>,
  ) {}
  async aircraftInBbox(): Promise<ProviderSnapshot> {
    const outcome = this.outcomes[Math.min(this.calls, this.outcomes.length - 1)];
    this.calls++;
    if (outcome === "ok") return { fetchedAt: 1, aircraft: [], provider: this.name };
    throw outcome;
  }
}

const http = (status: number, retryAfter?: number) =>
  new UpstreamError(`HTTP ${status}`, undefined, { status, retryAfterSeconds: retryAfter });

function harness(inner: ScriptedProvider, opts: { failureThreshold?: number } = {}) {
  let t = 0;
  const opened: CircuitOpenEvent[] = [];
  const closed: number[] = [];
  const breaker = new CircuitBreakerProvider(inner, {
    ...opts,
    now: () => t,
    onOpen: (e) => opened.push(e),
    onClose: (e) => closed.push(e.openForMs),
  });
  return {
    breaker,
    opened,
    closed,
    advance: (ms: number) => {
      t += ms;
    },
  };
}

describe("CircuitBreakerProvider", () => {
  it("passes successes through and keeps the inner name", async () => {
    const inner = new ScriptedProvider("adsbfi", ["ok"]);
    const { breaker } = harness(inner);
    expect(breaker.name).toBe("adsbfi");
    await breaker.aircraftInBbox(BBOX);
    await breaker.aircraftInBbox(BBOX);
    expect(inner.calls).toBe(2);
    expect(breaker.currentState).toBe("closed");
  });

  it("opens at once on a 429 and honours Retry-After", async () => {
    const inner = new ScriptedProvider("adsbfi", [http(429, 120), "ok"]);
    const { breaker, opened, advance } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow("HTTP 429");
    expect(opened).toHaveLength(1);
    expect(opened[0]?.rejected).toBe(true);
    expect(opened[0]?.cooldownMs).toBe(120_000);
    // While open, the feed is not called.
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(inner.calls).toBe(1);
    advance(119_999);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    advance(1);
    await breaker.aircraftInBbox(BBOX);
    expect(inner.calls).toBe(2);
    expect(breaker.currentState).toBe("closed");
  });

  it("opens on a 403 without a Retry-After using the base cooldown", async () => {
    const inner = new ScriptedProvider("airplaneslive", [http(403)]);
    const { breaker, opened } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    expect(opened[0]?.cooldownMs).toBe(30_000);
  });

  it("treats a 401 (bad or revoked re-api key) as a rejection", async () => {
    const inner = new ScriptedProvider("adsblolreapi", [http(401)]);
    const { breaker, opened } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow("HTTP 401");
    // Opens on the first answer, flagged so the feed-rejected alert pages.
    expect(opened[0]?.rejected).toBe(true);
  });

  it("clamps a day-long Retry-After to the one hour ceiling for rejections", async () => {
    const inner = new ScriptedProvider("adsblol", [http(429, 40_000)]);
    const { breaker, opened } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    expect(opened[0]?.cooldownMs).toBe(3_600_000);
  });

  it("waits out the whole Retry-After of a 429 (2026-12-08: 960 s, re-tried at 720 s)", async () => {
    const inner = new ScriptedProvider("adsblolreapi", [http(429, 960), "ok"]);
    const { breaker, opened, advance } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    expect(opened[0]?.cooldownMs).toBe(960_000);
    advance(959_000);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(inner.calls).toBe(1);
    advance(1000);
    await breaker.aircraftInBbox(BBOX);
    expect(inner.calls).toBe(2);
  });

  it("keeps the 10 minute ceiling for a Retry-After on an error that is not a rejection", async () => {
    const inner = new ScriptedProvider("adsbfi", [
      http(503, 7200),
      http(503, 7200),
      http(503, 7200),
    ]);
    const { breaker, opened } = harness(inner);
    for (let i = 0; i < 3; i++) await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    expect(opened[0]?.cooldownMs).toBe(600_000);
  });

  it("tolerates isolated timeouts and opens after three in a row", async () => {
    const timeout = new UpstreamError("adsbfi request failed");
    const inner = new ScriptedProvider("adsbfi", [timeout, "ok", timeout, timeout, timeout]);
    const { breaker, opened } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    await breaker.aircraftInBbox(BBOX); // resets the streak
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    expect(opened).toHaveLength(0);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow("request failed");
    expect(opened).toHaveLength(1);
    expect(opened[0]?.rejected).toBe(false);
  });

  it("lets exactly one trial through when half-open, and doubles the cooldown if it fails", async () => {
    let release: () => void = () => {};
    const gate = new Promise<void>((r) => {
      release = r;
    });
    const fails = http(500);
    let calls = 0;
    const inner: PositionProvider = {
      name: "adsbfi",
      async aircraftInBbox() {
        calls++;
        if (calls === 1) throw http(429);
        await gate;
        throw fails;
      },
    };
    let t = 0;
    const opened: CircuitOpenEvent[] = [];
    const breaker = new CircuitBreakerProvider(inner, {
      now: () => t,
      onOpen: (e) => opened.push(e),
    });
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    t += 30_000;
    const trial = breaker.aircraftInBbox(BBOX);
    // A second caller during the trial fails fast without calling the feed.
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(calls).toBe(2);
    release();
    await expect(trial).rejects.toThrow("HTTP 500");
    expect(opened.map((e) => e.cooldownMs)).toEqual([30_000, 60_000]);
  });

  it("a late failure from a request already in flight never shortens the cooldown", async () => {
    let releaseSlow: () => void = () => {};
    const slowGate = new Promise<void>((r) => {
      releaseSlow = r;
    });
    let calls = 0;
    const inner: PositionProvider = {
      name: "adsblol",
      async aircraftInBbox() {
        calls++;
        if (calls === 1) {
          await slowGate;
          throw new UpstreamError("adsblol request failed");
        }
        throw http(429, 600);
      },
    };
    let t = 0;
    const opened: CircuitOpenEvent[] = [];
    const breaker = new CircuitBreakerProvider(inner, {
      failureThreshold: 1,
      now: () => t,
      onOpen: (e) => opened.push(e),
    });
    const slow = breaker.aircraftInBbox(BBOX); // in flight before the 429
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow("HTTP 429");
    releaseSlow();
    await expect(slow).rejects.toThrow("request failed");
    // Still closed to traffic for the full 600 s, and only one opening announced.
    t += 31_000;
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(opened).toHaveLength(1);
    expect(calls).toBe(2);
  });

  it("says a trial is in flight rather than 'next try in 0 s'", async () => {
    let release: () => void = () => {};
    const gate = new Promise<void>((r) => {
      release = r;
    });
    let calls = 0;
    const inner: PositionProvider = {
      name: "adsbfi",
      async aircraftInBbox() {
        calls++;
        if (calls === 1) throw http(429);
        await gate;
        return { fetchedAt: 1, aircraft: [] };
      },
    };
    let t = 0;
    const breaker = new CircuitBreakerProvider(inner, { now: () => t });
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    t += 30_000;
    const trial = breaker.aircraftInBbox(BBOX);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow("trial request in flight");
    release();
    await trial;
  });

  it("reports how long it was open when a trial succeeds", async () => {
    const inner = new ScriptedProvider("adsbfi", [http(429), "ok"]);
    const { breaker, closed, advance } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    advance(45_000);
    await breaker.aircraftInBbox(BBOX);
    expect(closed).toEqual([45_000]);
  });

  it("sends the fallback straight to the secondary while the primary is open", async () => {
    const primary = new ScriptedProvider("adsbfi", [http(429)]);
    const secondary = new ScriptedProvider("adsblol", ["ok"]);
    const composite = new FallbackProvider(new CircuitBreakerProvider(primary), secondary);
    for (let i = 0; i < 5; i++) {
      const snap = await composite.aircraftInBbox(BBOX);
      expect(snap.provider).toBe("adsblol");
    }
    expect(primary.calls).toBe(1);
    expect(secondary.calls).toBe(5);
  });
});

describe("CircuitBreakerProvider last resort", () => {
  const timeout = () => new UpstreamError("request failed");

  it("calls a feed whose circuit is open for timeouts, and a success closes the circuit", async () => {
    const inner = new ScriptedProvider("adsbfi", [timeout(), timeout(), timeout(), "ok"]);
    const { breaker, closed } = harness(inner);
    for (let i = 0; i < 3; i++) await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(inner.calls).toBe(3);

    const snap = await breaker.aircraftInBboxLastResort(BBOX);

    expect(snap.provider).toBe("adsbfi");
    expect(inner.calls).toBe(4);
    expect(breaker.currentState).toBe("closed");
    expect(closed).toHaveLength(1);
  });

  it("leaves the cooldown alone when the last-resort call fails too", async () => {
    const inner = new ScriptedProvider("adsbfi", [timeout()]);
    const { breaker, opened, advance } = harness(inner);
    for (let i = 0; i < 3; i++) await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    advance(20_000);

    await expect(breaker.aircraftInBboxLastResort(BBOX)).rejects.toThrow("request failed");

    expect(opened).toHaveLength(1);
    advance(9_999);
    expect(breaker.currentState).toBe("open");
    advance(1);
    expect(breaker.currentState).toBe("half-open");
  });

  it("refuses while the upstream has said stop (429, 403, 401)", async () => {
    for (const status of [429, 403, 401]) {
      const inner = new ScriptedProvider("adsblolreapi", [http(status, 600), "ok"]);
      const { breaker } = harness(inner);
      await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();

      await expect(breaker.aircraftInBboxLastResort(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
      expect(inner.calls).toBe(1);
    }
  });

  it("stops being a last resort once a last-resort call is itself rejected", async () => {
    const inner = new ScriptedProvider("adsbfi", [
      timeout(),
      timeout(),
      timeout(),
      http(429, 300),
      "ok",
    ]);
    const { breaker, advance } = harness(inner);
    for (let i = 0; i < 3; i++) await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();

    await expect(breaker.aircraftInBboxLastResort(BBOX)).rejects.toThrow("HTTP 429");
    await expect(breaker.aircraftInBboxLastResort(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(inner.calls).toBe(4);

    // And the 429's Retry-After (300 s) now governs the cooldown, not the 30 s.
    advance(299_000);
    expect(breaker.currentState).toBe("open");
  });

  it("is an ordinary call while the circuit is closed", async () => {
    const inner = new ScriptedProvider("adsbfi", ["ok"]);
    const { breaker } = harness(inner);
    expect((await breaker.aircraftInBboxLastResort(BBOX)).provider).toBe("adsbfi");
    expect(inner.calls).toBe(1);
  });

  it("serves through the pair when both circuits are open: the 2026-12-02 failure", async () => {
    // adsb.fi: three timeouts open it, then it answers. re-api: always times out.
    const fi = new ScriptedProvider("adsbfi", [timeout(), timeout(), timeout(), "ok"]);
    const reapi = new ScriptedProvider("adsblolreapi", [timeout()]);
    const pair = new FallbackProvider(
      new CircuitBreakerProvider(fi, { now: () => 0 }),
      new CircuitBreakerProvider(reapi, { now: () => 0 }),
    );
    for (let i = 0; i < 3; i++) await expect(pair.aircraftInBbox(BBOX)).rejects.toThrow();
    expect([fi.calls, reapi.calls]).toEqual([3, 3]);

    // Both circuits are now open. This request used to 503 without asking anyone.
    const snap = await pair.aircraftInBbox(BBOX);

    expect(snap.provider).toBe("adsbfi");
    // Both feeds are asked at once, so the request waits one timeout, not two.
    expect([fi.calls, reapi.calls]).toEqual([4, 4]);
  });

  /** An inner feed whose calls are settled by hand, in order. */
  function manual(name: string) {
    const pending: Array<{ ok: () => void; fail: (err: Error) => void }> = [];
    const provider: PositionProvider = {
      name,
      aircraftInBbox: () =>
        new Promise<ProviderSnapshot>((resolve, reject) => {
          pending.push({
            ok: () => resolve({ fetchedAt: 1, aircraft: [], provider: name }),
            fail: reject,
          });
        }),
    };
    return { provider, pending };
  }

  async function openByTimeouts(breaker: CircuitBreakerProvider, feed: ReturnType<typeof manual>) {
    for (let i = 0; i < 3; i++) {
      const call = breaker.aircraftInBbox(BBOX);
      feed.pending[i].fail(timeout());
      await expect(call).rejects.toThrow();
    }
  }

  it("allows one last-resort call at a time", async () => {
    const feed = manual("adsbfi");
    const breaker = new CircuitBreakerProvider(feed.provider, { now: () => 0 });
    await openByTimeouts(breaker, feed);

    const first = breaker.aircraftInBboxLastResort(BBOX);
    await expect(breaker.aircraftInBboxLastResort(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
    expect(feed.pending).toHaveLength(4);

    feed.pending[3].fail(timeout());
    await expect(first).rejects.toThrow("request failed");
    // The slot is free again.
    const next = breaker.aircraftInBboxLastResort(BBOX);
    feed.pending[4].ok();
    expect((await next).provider).toBe("adsbfi");
  });

  it("does not reopen on one failure when a last resort closed the circuit under a trial", async () => {
    let t = 0;
    const opened: CircuitOpenEvent[] = [];
    const feed = manual("adsbfi");
    const breaker = new CircuitBreakerProvider(feed.provider, {
      now: () => t,
      onOpen: (e) => opened.push(e),
    });
    await openByTimeouts(breaker, feed);
    t = 30_000;
    const trial = breaker.aircraftInBbox(BBOX); // half-open, trial out
    const lastResort = breaker.aircraftInBboxLastResort(BBOX);
    feed.pending[4].ok();
    await lastResort;
    expect(breaker.currentState).toBe("closed");

    feed.pending[3].fail(timeout());
    await expect(trial).rejects.toThrow();

    expect(breaker.currentState).toBe("closed");
    expect(opened).toHaveLength(1);
  });

  it("a trial's success does not close a circuit a last resort just had rejected", async () => {
    let t = 0;
    const feed = manual("adsbfi");
    const breaker = new CircuitBreakerProvider(feed.provider, { now: () => t });
    await openByTimeouts(breaker, feed);
    t = 30_000;
    const trial = breaker.aircraftInBbox(BBOX);
    const lastResort = breaker.aircraftInBboxLastResort(BBOX);
    feed.pending[4].fail(http(429, 300));
    await expect(lastResort).rejects.toThrow("HTTP 429");

    feed.pending[3].ok();
    await trial;

    expect(breaker.currentState).toBe("open");
    await expect(breaker.aircraftInBboxLastResort(BBOX)).rejects.toBeInstanceOf(CircuitOpenError);
  });

  it("follows the ordinary trial rules once the cooldown has run out", async () => {
    const inner = new ScriptedProvider("adsblolreapi", [http(429, 20), "ok"]);
    const { breaker, advance } = harness(inner);
    await expect(breaker.aircraftInBbox(BBOX)).rejects.toThrow();
    advance(20_000);

    expect((await breaker.aircraftInBboxLastResort(BBOX)).provider).toBe("adsblolreapi");
    expect(breaker.currentState).toBe("closed");
  });

  it("falls to the secondary's last resort, and names the real errors when that fails too", async () => {
    const fi = new ScriptedProvider("adsbfi", [timeout()]);
    const reapi = new ScriptedProvider("adsblolreapi", [timeout(), timeout(), timeout(), "ok"]);
    const pair = new FallbackProvider(
      new CircuitBreakerProvider(fi, { now: () => 0 }),
      new CircuitBreakerProvider(reapi, { now: () => 0 }),
    );
    for (let i = 0; i < 3; i++) await expect(pair.aircraftInBbox(BBOX)).rejects.toThrow();

    expect((await pair.aircraftInBbox(BBOX)).provider).toBe("adsblolreapi");

    const dead = new FallbackProvider(
      new CircuitBreakerProvider(new ScriptedProvider("adsbfi", [timeout()]), { now: () => 0 }),
      new CircuitBreakerProvider(new ScriptedProvider("adsblolreapi", [timeout()]), {
        now: () => 0,
      }),
    );
    for (let i = 0; i < 3; i++) await expect(dead.aircraftInBbox(BBOX)).rejects.toThrow();
    await expect(dead.aircraftInBbox(BBOX)).rejects.toThrow(
      "both providers failed: adsbfi (request failed); adsblolreapi (request failed)",
    );
  });

  it("does not ask a rejected feed even as a last resort", async () => {
    const fi = new ScriptedProvider("adsbfi", [http(429, 600), "ok"]);
    const reapi = new ScriptedProvider("adsblolreapi", [timeout()]);
    const pair = new FallbackProvider(
      new CircuitBreakerProvider(fi, { now: () => 0 }),
      new CircuitBreakerProvider(reapi, { now: () => 0 }),
    );
    await expect(pair.aircraftInBbox(BBOX)).rejects.toThrow();
    await expect(pair.aircraftInBbox(BBOX)).rejects.toThrow(/adsbfi circuit open/);
    expect(fi.calls).toBe(1);
  });
});

describe("retryAfterSeconds", () => {
  const h = (init: Record<string, string>) => new Headers(init);
  it("reads delta-seconds Retry-After", () => {
    expect(retryAfterSeconds(h({ "retry-after": "42" }))).toBe(42);
  });
  it("reads an HTTP-date Retry-After", () => {
    const now = Date.parse("2026-10-21T12:00:00Z");
    expect(retryAfterSeconds(h({ "retry-after": "Wed, 21 Oct 2026 12:01:30 GMT" }), now)).toBe(90);
  });
  it("falls back to the longest RateLimit reset", () => {
    expect(retryAfterSeconds(h({ "x-ratelimit-reset": "1, 60, 41000" }))).toBe(41000);
    expect(retryAfterSeconds(h({ "ratelimit-reset": "17" }))).toBe(17);
  });
  it("treats an epoch reset as a time to wait until", () => {
    const now = 1_792_000_000_000;
    expect(retryAfterSeconds(h({ "x-ratelimit-reset": "1792000300" }), now)).toBe(300);
  });
  it("is undefined when nothing usable is present", () => {
    expect(retryAfterSeconds(h({}))).toBeUndefined();
    expect(retryAfterSeconds(h({ "x-ratelimit-reset": "soon" }))).toBeUndefined();
  });
});
