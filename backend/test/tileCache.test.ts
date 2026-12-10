import { describe, expect, it } from "vitest";
import { QuotaExceededError, REAPI_LIMITS } from "../src/providers/backupQuota.js";
import {
  type Bbox,
  type PositionProvider,
  type ProviderSnapshot,
  UpstreamError,
} from "../src/providers/types.js";
import {
  DEFAULT_TILE_CONFIG,
  MAX_TILE_ENTRIES,
  TileCache,
  type UpstreamFetchEvent,
} from "../src/routes/tileCache.js";

/**
 * Regression tests for the tile-fetch/cache-key agreement.
 *
 * The cache keys on the quantized tile, so the FETCH must cover the full
 * tile too. If it fetched only the raw requested bbox, the first caller's
 * bbox would define the data every later same-tile caller receives —
 * silently dropping aircraft near the edges of their (different) bbox.
 */

function recordingProvider(): { provider: PositionProvider; calls: Bbox[] } {
  const calls: Bbox[] = [];
  const provider: PositionProvider = {
    name: "stub",
    async aircraftInBbox(bbox: Bbox): Promise<ProviderSnapshot> {
      calls.push(bbox);
      return { fetchedAt: 1_750_000_000, aircraft: [] };
    },
  };
  return { provider, calls };
}

describe("TileCache tile-fetch agreement", () => {
  // Berkeley-ish bbox, deliberately NOT grid-aligned.
  const bboxA: Bbox = { lamin: 37.61, lomin: -122.51, lamax: 38.11, lomax: -121.99 };
  // A different observer a few km away — same 0.25° tile, different bounds.
  const bboxB: Bbox = { lamin: 37.64, lomin: -122.53, lamax: 38.14, lomax: -121.96 };

  it("fetches the expanded tile bounds, not the raw request", async () => {
    const { provider, calls } = recordingProvider();
    const cache = new TileCache(provider, {}, () => 0);

    await cache.get(bboxA);

    expect(calls).toHaveLength(1);
    const fetched = calls[0];
    expect(fetched).toEqual(cache.tileBbox(bboxA));
    // The tile must fully contain the request.
    expect(fetched.lamin).toBeLessThanOrEqual(bboxA.lamin);
    expect(fetched.lomin).toBeLessThanOrEqual(bboxA.lomin);
    expect(fetched.lamax).toBeGreaterThanOrEqual(bboxA.lamax);
    expect(fetched.lomax).toBeGreaterThanOrEqual(bboxA.lomax);
    // Grid-aligned to the configured tile size.
    const g = DEFAULT_TILE_CONFIG.tileSizeDeg;
    for (const v of [fetched.lamin, fetched.lomin, fetched.lamax, fetched.lomax]) {
      expect(Math.abs(v / g - Math.round(v / g))).toBeLessThan(1e-9);
    }
  });

  it("a same-tile request from a different observer is a cache hit whose data covers it", async () => {
    const { provider, calls } = recordingProvider();
    const cache = new TileCache(provider, {}, () => 0);

    expect(cache.tileKey(bboxA)).toBe(cache.tileKey(bboxB)); // same tile by construction

    await cache.get(bboxA);
    await cache.get(bboxB); // within TTL → must NOT refetch

    expect(calls).toHaveLength(1);
    // The single fetch must cover BOTH observers' bboxes.
    const fetched = calls[0];
    for (const b of [bboxA, bboxB]) {
      expect(fetched.lamin).toBeLessThanOrEqual(b.lamin);
      expect(fetched.lomin).toBeLessThanOrEqual(b.lomin);
      expect(fetched.lamax).toBeGreaterThanOrEqual(b.lamax);
      expect(fetched.lomax).toBeGreaterThanOrEqual(b.lomax);
    }
  });

  it("clamps expanded tiles at the poles/antimeridian", async () => {
    const { provider, calls } = recordingProvider();
    const cache = new TileCache(provider, {}, () => 0);

    await cache.get({ lamin: 89.9, lomin: 179.9, lamax: 90, lomax: 180 });
    expect(calls[0].lamax).toBe(90);
    expect(calls[0].lomax).toBe(180);
  });
});

/**
 * Memory bounds (hardening, 2026-09-06). The tile key comes from a
 * client-supplied bbox, so the number of distinct entries is chosen by the
 * caller — ~1.04M tiles at the default 0.25° grid, each holding a whole
 * snapshot, on a 256 MB VM. Both bounds are applied on insert, and both are
 * driven here with the injected clock.
 */
describe("TileCache memory bounds", () => {
  /** Spread-out bboxes, one distinct tile each. */
  function bboxAt(i: number): Bbox {
    const lat = -80 + (i % 150);
    const lon = -170 + Math.floor(i / 150);
    return { lamin: lat, lomin: lon, lamax: lat + 0.1, lomax: lon + 0.1 };
  }

  it("drops entries past staleMaxSeconds, which can never be served again", async () => {
    const { provider } = recordingProvider();
    let ms = 0;
    const cache = new TileCache(provider, { ttlSeconds: 10, staleMaxSeconds: 60 }, () => ms);

    await cache.get(bboxAt(0));
    await cache.get(bboxAt(1));
    expect(cache.size).toBe(2);

    // Past STALE_MAX an entry is un-servable — too old for a fresh hit (TTL)
    // AND too old for the last-good fallback — so keeping it is pure leak.
    ms = 120_000;
    await cache.get(bboxAt(2));
    expect(cache.size).toBe(1);
  });

  it("keeps an entry that is stale-but-still-servable", async () => {
    const { provider } = recordingProvider();
    let ms = 0;
    const cache = new TileCache(provider, { ttlSeconds: 10, staleMaxSeconds: 60 }, () => ms);

    await cache.get(bboxAt(0));
    ms = 30_000; // past the TTL, but INSIDE the last-good window
    await cache.get(bboxAt(1));
    expect(cache.size).toBe(2); // entry 0 is still a legal upstream-failure fallback
  });

  it("caps the map at MAX_TILE_ENTRIES under a bbox walk", async () => {
    const { provider } = recordingProvider();
    // Clock frozen: nothing ages out, so ONLY the hard cap can bound this.
    const cache = new TileCache(provider, { ttlSeconds: 10, staleMaxSeconds: 60 }, () => 0);

    for (let i = 0; i < MAX_TILE_ENTRIES + 50; i++) await cache.get(bboxAt(i));

    expect(cache.size).toBe(MAX_TILE_ENTRIES);
    // Eviction is least-recently-written first: the newest tile is still cached
    // (a fresh hit, no refetch) while the oldest ones are gone.
    const hit = await cache.get(bboxAt(MAX_TILE_ENTRIES + 49));
    expect(hit.stale).toBe(false);
    expect(cache.size).toBe(MAX_TILE_ENTRIES);
  });
});

describe("TileCache feed-health timestamps (what the readiness canary reads)", () => {
  const bbox: Bbox = { lamin: 37.61, lomin: -122.51, lamax: 38.11, lomax: -121.99 };

  it("records the last fresh fetch and the last failure, any tile", async () => {
    let nowMs = 1_000_000;
    let fail = false;
    const provider: PositionProvider = {
      name: "stub",
      async aircraftInBbox(): Promise<ProviderSnapshot> {
        if (fail) throw new Error("down");
        return { fetchedAt: 1, aircraft: [] };
      },
    };
    const cache = new TileCache(provider, {}, () => nowMs);
    expect(cache.lastFreshFetchAt).toBeUndefined();
    expect(cache.lastFailureAt).toBeUndefined();

    await cache.get(bbox);
    expect(cache.lastFreshFetchAt).toBe(1_000_000);
    expect(cache.lastFailureAt).toBeUndefined();

    // Past the TTL, upstream dead: last-good is served (stale) AND the failure
    // is recorded — the canary must not read "served stale" as "feed healthy".
    nowMs += 15_000;
    fail = true;
    const r = await cache.get(bbox);
    expect(r.stale).toBe(true);
    expect(cache.lastFailureAt).toBe(1_015_000);
    expect(cache.lastFreshFetchAt).toBe(1_000_000);

    // Recovery moves the fresh mark past the failure mark.
    nowMs += 15_000;
    fail = false;
    await cache.get(bbox);
    expect(cache.lastFreshFetchAt).toBe(1_030_000);
    expect(cache.lastFailureAt).toBe(1_015_000);
  });

  it("does not record a failure when the backup's budget only paced a recent tile", async () => {
    let nowMs = 1_000_000;
    let paced = false;
    const provider: PositionProvider = {
      name: "stub",
      async aircraftInBbox(): Promise<ProviderSnapshot> {
        if (paced) {
          throw new UpstreamError(
            "both providers failed",
            new QuotaExceededError("backup", "pace", 31, 31, REAPI_LIMITS),
          );
        }
        return { fetchedAt: 1, aircraft: [] };
      },
    };
    const cache = new TileCache(provider, {}, () => nowMs);
    await cache.get(bbox);
    nowMs += 15_000;
    paced = true;
    const r = await cache.get(bbox);
    // Last-good is served, and /readyz keeps trusting the phones' own fetches.
    expect(r.stale).toBe(true);
    expect(cache.lastFailureAt).toBeUndefined();
  });
});

/**
 * Which feed served, and when. Added after the 2026-10-20 outage, when the
 * only record of "are we on adsb.fi or adsb.lol right now?" was the absence of
 * fallback warnings in a log Fly keeps for minutes.
 */
describe("TileCache upstream fetch reporting", () => {
  const bbox: Bbox = { lamin: 37.61, lomin: -122.51, lamax: 38.11, lomax: -121.99 };

  function namedProvider(name: string, stamped?: string): PositionProvider {
    return {
      name,
      async aircraftInBbox(): Promise<ProviderSnapshot> {
        return {
          fetchedAt: 1_750_000_000,
          aircraft: [],
          ...(stamped !== undefined ? { provider: stamped } : {}),
        };
      },
    };
  }

  it("reports one event per genuine upstream fetch, naming the provider — none on a fresh hit", async () => {
    const events: UpstreamFetchEvent[] = [];
    let t = 1_000_000;
    const cache = new TileCache(
      namedProvider("stub"),
      {},
      () => t,
      undefined,
      (e) => events.push(e),
    );

    await cache.get(bbox);
    await cache.get(bbox); // inside the TTL → cache hit, no event
    expect(events).toHaveLength(1);
    expect(events[0]).toEqual({
      provider: "stub",
      tile: cache.tileKey(bbox),
      aircraft: 0,
      fetchedAt: 1_750_000_000,
      upstreamMs: 0,
    });

    t += 11_000; // past the TTL → refetch → second event
    await cache.get(bbox);
    expect(events).toHaveLength(2);
  });

  it("stamps the snapshot with the provider's name when the adapter didn't, and remembers it", async () => {
    const cache = new TileCache(namedProvider("stub"), {}, () => 0);
    expect(cache.lastFreshProvider).toBeUndefined();

    const { snapshot } = await cache.get(bbox);

    expect(snapshot.provider).toBe("stub");
    expect(cache.lastFreshProvider).toBe("stub");
  });

  it("keeps the adapter's own stamp (a composite's member, never the composite)", async () => {
    const events: UpstreamFetchEvent[] = [];
    const cache = new TileCache(
      namedProvider("adsbfi+adsblol", "adsblol"),
      {},
      () => 0,
      undefined,
      (e) => events.push(e),
    );

    const { snapshot } = await cache.get(bbox);

    expect(snapshot.provider).toBe("adsblol");
    expect(events[0]?.provider).toBe("adsblol");
    expect(cache.lastFreshProvider).toBe("adsblol");
  });

  it("a throwing report sink never breaks the fetch", async () => {
    const cache = new TileCache(
      namedProvider("stub"),
      {},
      () => 0,
      undefined,
      () => {
        throw new Error("log sink broke");
      },
    );

    await expect(cache.get(bbox)).resolves.toMatchObject({ stale: false });
  });
});

describe("TileCache upstream fetch reporting on failure", () => {
  const bbox: Bbox = { lamin: 37.61, lomin: -122.51, lamax: 38.11, lomax: -121.99 };

  it("a last-good (stale) serve emits NO fetch event — only genuine fetches count", async () => {
    let fail = false;
    const provider: PositionProvider = {
      name: "stub",
      async aircraftInBbox(): Promise<ProviderSnapshot> {
        if (fail) throw new Error("upstream down");
        return { fetchedAt: 1_750_000_000, aircraft: [] };
      },
    };
    const events: UpstreamFetchEvent[] = [];
    let t = 1_000_000;
    const cache = new TileCache(
      provider,
      {},
      () => t,
      undefined,
      (e) => events.push(e),
    );

    await cache.get(bbox); // genuine fetch → 1 event
    fail = true;
    t += 11_000; // past the TTL, inside the 60 s stale window
    const served = await cache.get(bbox);

    expect(served.stale).toBe(true);
    expect(served.snapshot.provider).toBe("stub"); // the ORIGINAL producer
    expect(events).toHaveLength(1);
    expect(cache.lastFreshProvider).toBe("stub");
  });
});
