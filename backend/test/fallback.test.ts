import { describe, expect, it } from "vitest";
import { AdsbFiProvider } from "../src/providers/adsbfi.js";
import { AirplanesLiveProvider } from "../src/providers/airplaneslive.js";
import { CircuitOpenError } from "../src/providers/circuitBreaker.js";
import { FallbackProvider } from "../src/providers/fallback.js";
import { chainIncludesAdsbLol, selectProvider } from "../src/providers/index.js";
import {
  type Bbox,
  type PositionProvider,
  type ProviderSnapshot,
  UpstreamError,
} from "../src/providers/types.js";

const BBOX: Bbox = { lamin: 37.0, lomin: -123.0, lamax: 38.0, lomax: -122.0 };

/** A canned snapshot distinguishable by fetchedAt. */
function snapshot(fetchedAt: number): ProviderSnapshot {
  return { fetchedAt, aircraft: [] };
}

/** Stub provider: returns `result`, or throws it if it's an Error. Counts calls. */
function stub(name: string, result: ProviderSnapshot | Error) {
  const calls: Bbox[] = [];
  const provider: PositionProvider = {
    name,
    async aircraftInBbox(bbox: Bbox) {
      calls.push(bbox);
      if (result instanceof Error) throw result;
      return result;
    },
  };
  return { provider, calls };
}

describe("FallbackProvider", () => {
  it("serves the primary and never touches the secondary on success", async () => {
    const primary = stub("p", snapshot(111));
    const secondary = stub("s", snapshot(222));
    const fallback = new FallbackProvider(primary.provider, secondary.provider);

    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap.fetchedAt).toBe(111);
    expect(primary.calls).toEqual([BBOX]);
    expect(secondary.calls).toEqual([]);
  });

  it("serves the secondary when the primary throws, and reports via onFallback", async () => {
    const boom = new UpstreamError("p exploded");
    const primary = stub("p", boom);
    const secondary = stub("s", snapshot(222));
    const seen: unknown[] = [];
    const fallback = new FallbackProvider(primary.provider, secondary.provider, {
      onFallback: (err) => seen.push(err),
    });

    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap.fetchedAt).toBe(222);
    expect(secondary.calls).toEqual([BBOX]);
    expect(seen).toEqual([boom]);
  });

  it("does NOT fall back on an empty-but-successful primary response", async () => {
    // Zero aircraft is a legitimate answer (shared coverage deserts exist);
    // only a THROW engages the secondary.
    const primary = stub("p", snapshot(111)); // empty aircraft list
    const secondary = stub("s", snapshot(222));
    const fallback = new FallbackProvider(primary.provider, secondary.provider);

    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap.fetchedAt).toBe(111);
    expect(secondary.calls).toEqual([]);
  });

  it("throws an UpstreamError naming both feeds when both fail", async () => {
    const primary = stub("p", new UpstreamError("p down"));
    const secondary = stub("s", new UpstreamError("s down"));
    const fallback = new FallbackProvider(primary.provider, secondary.provider);

    const err = await fallback.aircraftInBbox(BBOX).then(
      () => null,
      (e: unknown) => e,
    );

    expect(err).toBeInstanceOf(UpstreamError);
    const message = (err as UpstreamError).message;
    expect(message).toContain("p down");
    expect(message).toContain("s down");
  });

  it("reports onBothFailed with the composite error, and only then", async () => {
    // The hard-outage edge: with both feeds dead the phone gets a 503 once the
    // tile cache's last-good window closes. This is the signal the outage
    // alerter in app.ts turns into "OUTAGE: no live plane data".
    const primary = stub("p", new UpstreamError("p down"));
    const secondary = stub("s", new UpstreamError("s down"));
    const both: UpstreamError[] = [];
    const served: number[] = [];
    const fallback = new FallbackProvider(primary.provider, secondary.provider, {
      onBothFailed: (err) => both.push(err),
      onSecondaryServed: () => served.push(1),
    });

    const thrown = await fallback.aircraftInBbox(BBOX).then(
      () => null,
      (e: unknown) => e,
    );

    expect(both).toHaveLength(1);
    expect(both[0]).toBe(thrown);
    expect(both[0].message).toContain("p down");
    expect(both[0].message).toContain("s down");
    expect(served).toEqual([]);
  });

  it("reports onSecondaryServed when the backup feed carries the request (the all-clear for an outage)", async () => {
    const primary = stub("p", new UpstreamError("p down"));
    const secondary = stub("s", snapshot(222));
    const both: unknown[] = [];
    const served: number[] = [];
    const fallback = new FallbackProvider(primary.provider, secondary.provider, {
      onBothFailed: (err) => both.push(err),
      onSecondaryServed: () => served.push(1),
    });

    await fallback.aircraftInBbox(BBOX);
    await fallback.aircraftInBbox(BBOX);

    expect(served).toEqual([1, 1]); // level-triggered: every served request
    expect(both).toEqual([]);
  });

  it("never reports onSecondaryServed or onBothFailed while the primary is healthy", async () => {
    const primary = stub("p", snapshot(111));
    const secondary = stub("s", snapshot(222));
    const calls: string[] = [];
    const fallback = new FallbackProvider(primary.provider, secondary.provider, {
      onBothFailed: () => calls.push("both"),
      onSecondaryServed: () => calls.push("secondary"),
    });

    await fallback.aircraftInBbox(BBOX);

    expect(calls).toEqual([]);
  });

  it("composes its name from both providers (drives the route-enricher gate)", () => {
    const fallback = new FallbackProvider(
      stub("adsblol", snapshot(1)).provider,
      stub("airplaneslive", snapshot(2)).provider,
    );
    // app.ts enables adsb.lol route enrichment when "adsblol" is any member
    // of the "+"-joined composite name (it is the FALLBACK half by default).
    expect(fallback.name).toBe("adsblol+airplaneslive");
    expect(fallback.name.split("+").includes("adsblol")).toBe(true);
    expect("adsbfi+adsblol".split("+").includes("adsblol")).toBe(true);
    expect("adsbfi+adsbone".split("+").includes("adsblol")).toBe(false);
  });
});

/** A provider whose single call is settled by hand, to script slow feeds. */
function deferred(name: string) {
  let calls = 0;
  let resolve!: (snapshot: ProviderSnapshot) => void;
  let reject!: (err: Error) => void;
  const pending = new Promise<ProviderSnapshot>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  const provider: PositionProvider = {
    name,
    aircraftInBbox() {
      calls++;
      return pending;
    },
  };
  return { provider, resolve, reject, calls: () => calls };
}

const tick = (ms: number) => new Promise((r) => setTimeout(r, ms));

describe("FallbackProvider hedging a slow primary", () => {
  // Real timers with a short hedge: the cases are about ordering, and each
  // waits for the hedge to fire before settling anything.
  const HEDGE_MS = 15;

  function hedged(primary: PositionProvider, secondary: PositionProvider) {
    const events: string[] = [];
    const fallback = new FallbackProvider(primary, secondary, {
      hedgeAfterMs: HEDGE_MS,
      onFallback: (err) => events.push(`fallback:${(err as Error).message}`),
      onRecovered: () => events.push("recovered"),
      onSecondaryServed: () => events.push("secondary"),
      onBothFailed: () => events.push("bothFailed"),
    });
    return { fallback, events };
  }

  it("leaves the secondary alone when the primary answers before the hedge", async () => {
    const primary = stub("p", snapshot(111));
    const secondary = stub("s", snapshot(222));
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    const snap = await fallback.aircraftInBbox(BBOX);
    await tick(HEDGE_MS * 2);

    expect(snap.fetchedAt).toBe(111);
    expect(secondary.calls).toEqual([]);
    expect(events).toEqual([]);
  });

  it("goes straight to the secondary when the primary fails before the hedge", async () => {
    const primary = stub("p", new UpstreamError("p exploded"));
    const secondary = stub("s", snapshot(222));
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap.fetchedAt).toBe(222);
    expect(secondary.calls).toEqual([BBOX]);
    expect(events).toEqual(["fallback:p exploded", "secondary"]);
  });

  it("serves the secondary without waiting for a slow primary", async () => {
    const primary = deferred("p");
    const secondary = stub("s", snapshot(222));
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    // The primary never settles: before hedging this request hung until the
    // primary's own 8 s timeout.
    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap).toMatchObject({ fetchedAt: 222, provider: "s" });
    expect(primary.calls()).toBe(1);
    expect(events).toEqual([
      `fallback:p slow: no answer in ${HEDGE_MS} ms, hedging with s`,
      "secondary",
    ]);
  });

  it("serves a slow primary that still beats the secondary, and counts it as a recovery", async () => {
    const primary = deferred("p");
    const secondary = deferred("s");
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    const served = fallback.aircraftInBbox(BBOX);
    await tick(HEDGE_MS * 2);
    expect(secondary.calls()).toBe(1);
    primary.resolve(snapshot(111));

    expect(await served).toMatchObject({ fetchedAt: 111, provider: "p" });
    expect(events).toEqual([
      `fallback:p slow: no answer in ${HEDGE_MS} ms, hedging with s`,
      "recovered",
    ]);
  });

  it("keeps a slow primary's answer when the hedged secondary fails", async () => {
    // The case a plain cutoff gets wrong: the backup is unavailable (circuit
    // open, quota spent) and the primary is slow but good.
    const primary = deferred("p");
    const secondary = stub("s", new UpstreamError("s circuit open"));
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    const served = fallback.aircraftInBbox(BBOX);
    await tick(HEDGE_MS * 2);
    primary.resolve(snapshot(111));

    expect(await served).toMatchObject({ fetchedAt: 111, provider: "p" });
    expect(events).not.toContain("bothFailed");
  });

  it("serves the secondary when the slow primary then fails", async () => {
    const primary = deferred("p");
    const secondary = deferred("s");
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    const served = fallback.aircraftInBbox(BBOX);
    await tick(HEDGE_MS * 2);
    primary.reject(new UpstreamError("p timed out"));
    secondary.resolve(snapshot(222));

    expect(await served).toMatchObject({ fetchedAt: 222, provider: "s" });
    expect(events.at(-1)).toBe("secondary");
  });

  it("reports both failed once, naming the primary's real error, when a hedged request finds no feed", async () => {
    const primary = deferred("p");
    const secondary = stub("s", new UpstreamError("s exploded"));
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    const served = fallback.aircraftInBbox(BBOX);
    const outcome = expect(served).rejects.toThrow(
      "both providers failed: p (p timed out); s (s exploded)",
    );
    await tick(HEDGE_MS * 2);
    primary.reject(new UpstreamError("p timed out"));

    await outcome;
    expect(events.filter((e) => e === "bothFailed")).toHaveLength(1);
  });

  it("reports a slow primary's real failure after the secondary has already served", async () => {
    const primary = deferred("p");
    const secondary = stub("s", snapshot(222));
    const { fallback, events } = hedged(primary.provider, secondary.provider);

    await fallback.aircraftInBbox(BBOX);
    primary.reject(new UpstreamError("p timed out"));
    await tick(1);

    expect(events).toEqual([
      `fallback:p slow: no answer in ${HEDGE_MS} ms, hedging with s`,
      "secondary",
      "fallback:p timed out",
    ]);
  });

  it("reports recovery again after a hedged primary fails late, past an earlier recovery", async () => {
    // Request A hedges and is served by the secondary; request B then gets a
    // fast primary answer ("recovered"); A's primary fails afterwards. The
    // next primary success must report recovery again, or the alerter stays
    // engaged against a healthy feed.
    const slowCall = deferred("p");
    let calls = 0;
    const primary: PositionProvider = {
      name: "p",
      aircraftInBbox: (bbox) =>
        calls++ === 0 ? slowCall.provider.aircraftInBbox(bbox) : Promise.resolve(snapshot(111)),
    };
    const { fallback, events } = hedged(primary, stub("s", snapshot(222)).provider);

    await fallback.aircraftInBbox(BBOX); // A: hedged, secondary serves
    await fallback.aircraftInBbox(BBOX); // B: primary serves
    slowCall.reject(new UpstreamError("p timed out"));
    await tick(1);
    await fallback.aircraftInBbox(BBOX); // C: primary serves

    expect(events.slice(2)).toEqual(["recovered", "fallback:p timed out", "recovered"]);
  });

  it("does not let concurrent slow requests walk past the daily cap", async () => {
    const capReached: number[] = [];
    const slow: PositionProvider = { name: "p", aircraftInBbox: () => new Promise(() => {}) };
    const secondary = stub("s", snapshot(222));
    const fallback = new FallbackProvider(slow, secondary.provider, {
      hedgeAfterMs: HEDGE_MS,
      maxHedgesPerDay: 2,
      onHedgeCapReached: (cap) => capReached.push(cap),
    });

    for (let i = 0; i < 5; i++) void fallback.aircraftInBbox(BBOX);
    await tick(HEDGE_MS * 3);

    expect(secondary.calls).toHaveLength(2);
    expect(capReached).toEqual([2]);
  });

  it("does not count a hedge the secondary's open circuit never sent", async () => {
    const slow: PositionProvider = { name: "p", aircraftInBbox: () => new Promise(() => {}) };
    let open = true;
    let sent = 0;
    const secondary: PositionProvider = {
      name: "s",
      async aircraftInBbox() {
        if (open) throw new CircuitOpenError("s", 1000, new Error("down"));
        sent++;
        return snapshot(222);
      },
    };
    const fallback = new FallbackProvider(slow, secondary, {
      hedgeAfterMs: HEDGE_MS,
      maxHedgesPerDay: 1,
    });

    for (let i = 0; i < 3; i++) void fallback.aircraftInBbox(BBOX);
    await tick(HEDGE_MS * 3);
    open = false;

    expect((await fallback.aircraftInBbox(BBOX)).fetchedAt).toBe(222);
    expect(sent).toBe(1);
  });

  it("stops hedging at the daily cap, says so once, and starts again the next UTC day", async () => {
    let nowMs = Date.UTC(2026, 11, 3, 12);
    const capReached: number[] = [];
    const slow: PositionProvider = { name: "p", aircraftInBbox: () => new Promise(() => {}) };
    const secondary = stub("s", snapshot(222));
    const fallback = new FallbackProvider(slow, secondary.provider, {
      hedgeAfterMs: HEDGE_MS,
      maxHedgesPerDay: 2,
      now: () => nowMs,
      onHedgeCapReached: (cap) => capReached.push(cap),
    });

    await fallback.aircraftInBbox(BBOX);
    await fallback.aircraftInBbox(BBOX);
    expect(secondary.calls).toHaveLength(2);

    // Over the cap: the slow primary is waited for, the backup is left alone.
    for (let i = 0; i < 2; i++) {
      void fallback.aircraftInBbox(BBOX);
      await tick(HEDGE_MS * 2);
    }
    expect(secondary.calls).toHaveLength(2);
    expect(capReached).toEqual([2]);

    nowMs += 86_400_000;
    await fallback.aircraftInBbox(BBOX);
    expect(secondary.calls).toHaveLength(3);
  });

  it("treats a provider that throws synchronously as a failed feed", async () => {
    const throws = (name: string): PositionProvider => ({
      name,
      aircraftInBbox() {
        throw new Error(`${name} threw`);
      },
    });
    const viaSecondary = new FallbackProvider(throws("p"), stub("s", snapshot(222)).provider, {
      hedgeAfterMs: HEDGE_MS,
    });
    expect((await viaSecondary.aircraftInBbox(BBOX)).fetchedAt).toBe(222);

    const neither = new FallbackProvider(throws("p"), throws("s"), { hedgeAfterMs: HEDGE_MS });
    await expect(neither.aircraftInBbox(BBOX)).rejects.toThrow(
      "both providers failed: p (p threw); s (s threw)",
    );
  });

  it("does not hedge when hedgeAfterMs is 0 or unset", async () => {
    for (const hedgeAfterMs of [0, undefined]) {
      const primary = deferred("p");
      const secondary = stub("s", snapshot(222));
      const fallback = new FallbackProvider(primary.provider, secondary.provider, { hedgeAfterMs });

      const served = fallback.aircraftInBbox(BBOX);
      await tick(HEDGE_MS * 2);
      expect(secondary.calls).toEqual([]);
      primary.resolve(snapshot(111));
      expect((await served).fetchedAt).toBe(111);
    }
  });
});

describe("selectProvider hedge setting", () => {
  it("accepts unset, blank, 0 and a whole number of milliseconds", () => {
    for (const value of [undefined, "", " ", "0", "1500", "8000"]) {
      expect(() => selectProvider({ FEED_HEDGE_AFTER_MS: value })).not.toThrow();
    }
  });

  it("fails the boot on a malformed value instead of quietly not hedging", () => {
    // 8001 is past the feeds' own timeout; the last would overflow Node's
    // timer and hedge every request after 1 ms.
    for (const value of ["2s", "-1", "1.5", "fast", "8001", "99999999999"]) {
      expect(() => selectProvider({ FEED_HEDGE_AFTER_MS: value })).toThrow(/FEED_HEDGE_AFTER_MS/);
    }
  });
});

describe("AirplanesLiveProvider", () => {
  it("hits api.airplanes.live with the same /v2/point shape as adsb.lol", async () => {
    const urls: string[] = [];
    const fetchFn = (async (url: RequestInfo | URL) => {
      urls.push(String(url));
      return new Response(JSON.stringify({ ac: [], now: 1_781_116_526_502, total: 0 }), {
        status: 200,
        headers: { "content-type": "application/json" },
      });
    }) as typeof fetch;

    const provider = new AirplanesLiveProvider({ fetchFn });
    const snap = await provider.aircraftInBbox(BBOX);

    expect(provider.name).toBe("airplaneslive");
    expect(urls).toHaveLength(1);
    expect(urls[0]).toMatch(/^https:\/\/api\.airplanes\.live\/v2\/point\/[\d.-]+\/[\d.-]+\/\d+$/);
    expect(snap.fetchedAt).toBe(Math.floor(1_781_116_526_502 / 1000));
  });

  it("names its errors after itself, not adsb.lol", async () => {
    const fetchFn = (async () => new Response("nope", { status: 500 })) as typeof fetch;
    const provider = new AirplanesLiveProvider({ fetchFn });

    await expect(provider.aircraftInBbox(BBOX)).rejects.toThrow(/airplaneslive returned HTTP 500/);
  });
});

describe("AdsbFiProvider", () => {
  it("hits opendata.adsb.fi's v3 lat/lon/dist path and parses the shared readsb shape", async () => {
    const urls: string[] = [];
    const fetchFn = (async (url: RequestInfo | URL) => {
      urls.push(String(url));
      // The real v3 response, trimmed: same `ac` rows and ms `now` as adsb.lol.
      return new Response(
        JSON.stringify({
          ac: [
            {
              hex: "a0cb44",
              flight: "POD2    ",
              r: "N150MB",
              t: "CL30",
              category: "A2",
              alt_baro: 16325,
              alt_geom: 16500,
              gs: 333.5,
              track: 167.01,
              lat: 37.5,
              lon: -122.5,
              seen_pos: 0.452,
            },
          ],
          msg: "No error",
          now: 1_792_475_184_001,
          total: 1,
        }),
        { status: 200, headers: { "content-type": "application/json" } },
      );
    }) as typeof fetch;

    const provider = new AdsbFiProvider({ fetchFn });
    const snap = await provider.aircraftInBbox(BBOX);

    expect(provider.name).toBe("adsbfi");
    expect(urls).toHaveLength(1);
    expect(urls[0]).toMatch(
      /^https:\/\/opendata\.adsb\.fi\/api\/v3\/lat\/[\d.-]+\/lon\/[\d.-]+\/dist\/\d+$/,
    );
    expect(snap.fetchedAt).toBe(Math.floor(1_792_475_184_001 / 1000));
    expect(snap.aircraft).toHaveLength(1);
    expect(snap.aircraft[0]).toMatchObject({
      icao24: "a0cb44",
      callsign: "POD2",
      registration: "N150MB",
      typecode: "CL30",
      category: "A2",
    });
  });

  it("names its errors after itself", async () => {
    const fetchFn = (async () => new Response("nope", { status: 429 })) as typeof fetch;
    const provider = new AdsbFiProvider({ fetchFn });
    await expect(provider.aircraftInBbox(BBOX)).rejects.toThrow(/adsbfi returned HTTP 429/);
  });
});

describe("selectProvider", () => {
  it("defaults to adsb.fi primary with adsb.lol as the fallback", () => {
    // adsb.lol caps a client at 500 requests a day (2026-10-20); one polling
    // phone exhausts that in ~80 minutes, so it can only ever be the backup.
    // airplanes.live refuses Fly's network outright (HTTP 403, policy).
    expect(selectProvider({}).name).toBe("adsbfi+adsblol");
  });

  it("still selects single providers explicitly", () => {
    expect(selectProvider({ POSITION_PROVIDER: "adsblol" }).name).toBe("adsblol");
    expect(selectProvider({ POSITION_PROVIDER: "adsbfi" }).name).toBe("adsbfi");
    expect(selectProvider({ POSITION_PROVIDER: "airplaneslive" }).name).toBe("airplaneslive");
  });

  it("swaps the fallback to the keyed adsb.lol re-api when the key is set", () => {
    expect(selectProvider({ ADSBLOL_REAPI_KEY: "k" }).name).toBe("adsbfi+adsblolreapi");
    // A blank secret is no key: keep the public adsb.lol fallback.
    expect(selectProvider({ ADSBLOL_REAPI_KEY: "  " }).name).toBe("adsbfi+adsblol");
  });

  it("selects re-api alone only with a key", () => {
    expect(selectProvider({ POSITION_PROVIDER: "adsblolreapi", ADSBLOL_REAPI_KEY: "k" }).name).toBe(
      "adsblolreapi",
    );
    expect(() => selectProvider({ POSITION_PROVIDER: "adsblolreapi" })).toThrow(
      /needs ADSBLOL_REAPI_KEY/,
    );
  });

  it("keeps route enrichment on whenever an adsb.lol feed is in the chain", () => {
    expect(chainIncludesAdsbLol("adsbfi+adsblol")).toBe(true);
    expect(chainIncludesAdsbLol("adsbfi+adsblolreapi")).toBe(true);
    expect(chainIncludesAdsbLol("adsblol")).toBe(true);
    expect(chainIncludesAdsbLol("adsbfi")).toBe(false);
    expect(chainIncludesAdsbLol("airplaneslive")).toBe(false);
    // Pinned to the real default names, so a rename can't silently drop routes.
    expect(chainIncludesAdsbLol(selectProvider({ ADSBLOL_REAPI_KEY: "k" }).name)).toBe(true);
    expect(chainIncludesAdsbLol(selectProvider({}).name)).toBe(true);
  });

  it("throws on an unknown provider instead of silently degrading", () => {
    expect(() => selectProvider({ POSITION_PROVIDER: "opensky" })).toThrow(
      /Unknown POSITION_PROVIDER "opensky"/,
    );
  });
});

describe("FallbackProvider names the member that served", () => {
  it("stamps the primary's name on a primary success", async () => {
    const primary = stub("p", snapshot(111));
    const secondary = stub("s", snapshot(222));
    const fallback = new FallbackProvider(primary.provider, secondary.provider);

    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap.provider).toBe("p");
  });

  it("stamps the secondary's name when the fallback serves — the member, not 'p+s'", async () => {
    const primary = stub("p", new UpstreamError("p exploded"));
    const secondary = stub("s", snapshot(222));
    const fallback = new FallbackProvider(primary.provider, secondary.provider);

    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap.provider).toBe("s");
    expect(fallback.name).toBe("p+s");
  });

  it("leaves an adapter's own stamp alone", async () => {
    const primary = stub("p", { ...snapshot(111), provider: "adsbfi" });
    const fallback = new FallbackProvider(primary.provider, stub("s", snapshot(222)).provider);

    const snap = await fallback.aircraftInBbox(BBOX);

    expect(snap.provider).toBe("adsbfi");
  });
});
