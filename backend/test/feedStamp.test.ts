import { describe, expect, it } from "vitest";
import type { Database } from "../src/db/client.js";
import { registry } from "../src/db/schema.js";
import type { NormalizedAircraft, ProviderSnapshot } from "../src/providers/types.js";
import { type FeedStampStats, makeFeedStamper, stampSnapshot } from "../src/registry/feedStamp.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

function ac(partial: Partial<NormalizedAircraft> & { icao24: string }): NormalizedAircraft {
  return {
    callsign: null,
    originCountry: null,
    longitude: 0,
    latitude: 0,
    altitudeMeters: 0,
    velocityMps: null,
    trackDeg: null,
    onGround: false,
    positionTimestamp: null,
    ...partial,
  };
}

function snap(aircraft: NormalizedAircraft[]): ProviderSnapshot {
  return { fetchedAt: 1_700_000_000, aircraft, provider: "adsbfi" };
}

describe("stampSnapshot (pure)", () => {
  it("replaces a different feed type, fills a missing one, passes through the rest", () => {
    const input = snap([
      ac({ icao24: "a00001", typecode: "B738", registration: "N1" }), // replaced
      ac({ icao24: "a00002" }), // filled
      ac({ icao24: "a00003", typecode: "A320" }), // agrees
      ac({ icao24: "a00004", typecode: "E175" }), // not in registry
    ]);
    const rows = new Map([
      ["a00001", { typecode: "B38M", registration: "N1" }],
      ["a00002", { typecode: "C172", registration: null }],
      ["a00003", { typecode: "a320", registration: null }],
    ]);
    const { snapshot, stats } = stampSnapshot(input, rows);
    expect(snapshot.aircraft.map((a) => a.typecode)).toEqual(["B38M", "C172", "A320", "E175"]);
    expect(stats).toMatchObject({ seen: 4, replaced: 1, filled: 1, unchanged: 2, skipped: false });
    // The input objects are untouched.
    expect(input.aircraft[0].typecode).toBe("B738");
    expect(input.aircraft[1].typecode).toBeUndefined();
    expect(snapshot.provider).toBe("adsbfi");
  });

  it("a null or blank registry typecode never blanks a feed type", () => {
    const { snapshot, stats } = stampSnapshot(
      snap([
        ac({ icao24: "a00001", typecode: "B738" }),
        ac({ icao24: "a00002", typecode: "A320" }),
      ]),
      new Map([
        ["a00001", { typecode: null, registration: null }],
        ["a00002", { typecode: "  ", registration: null }],
      ]),
    );
    expect(snapshot.aircraft.map((a) => a.typecode)).toEqual(["B738", "A320"]);
    expect(stats).toMatchObject({ replaced: 0, filled: 0, unchanged: 2 });
  });

  it("stamps the registration where the registry has one and keeps the feed's otherwise", () => {
    const { snapshot, stats } = stampSnapshot(
      snap([
        ac({ icao24: "a00001", registration: "N-FEED" }),
        ac({ icao24: "a00002", registration: "N-KEEP" }),
        ac({ icao24: "a00003" }),
      ]),
      new Map([
        ["a00001", { typecode: null, registration: "N-REG" }],
        ["a00002", { typecode: "B738", registration: null }],
        ["a00003", { typecode: null, registration: "N-NEW" }],
      ]),
    );
    expect(snapshot.aircraft.map((a) => a.registration)).toEqual(["N-REG", "N-KEEP", "N-NEW"]);
    expect(stats.registrationsStamped).toBe(2);
  });

  it("leaves category and every other field alone", () => {
    const input = ac({ icao24: "a00001", typecode: "B738", category: "A3", callsign: "UAL1" });
    const { snapshot } = stampSnapshot(
      snap([input]),
      new Map([["a00001", { typecode: "B38M", registration: null }]]),
    );
    expect(snapshot.aircraft[0]).toEqual({ ...input, typecode: "B38M" });
  });
});

describe("makeFeedStamper", () => {
  it("stamps from the registry in one query", async () => {
    const queries: string[] = [];
    const db = await makeTestDb({ onQuery: (q) => queries.push(q) });
    await db.insert(registry).values([
      { icao24: "a00001", typecode: "B38M", registration: "N1", source: "faa" },
      { icao24: "a00002", typecode: null, registration: "N2", source: "faa" },
    ]);
    queries.length = 0;
    const seen: FeedStampStats[] = [];
    const stamp = makeFeedStamper({ getDb: () => db, onStats: (s) => seen.push(s) });
    const out = await stamp(
      snap([
        ac({ icao24: "a00001", typecode: "B738" }),
        ac({ icao24: "a00002", typecode: "A320" }),
        ac({ icao24: "a00003", typecode: "E175" }),
        ac({ icao24: "a00001", typecode: "B738" }), // duplicate hex
      ]),
    );
    expect(out.aircraft.map((a) => a.typecode)).toEqual(["B38M", "A320", "E175", "B38M"]);
    expect(out.aircraft[1].registration).toBe("N2");
    expect(queries.filter((q) => /from "registry"/i.test(q))).toHaveLength(1);
    expect(seen).toEqual([
      expect.objectContaining({ seen: 4, replaced: 2, filled: 0, skipped: false }),
    ]);
  });

  it("serves the snapshot unstamped, with one rate-limited warning, when the DB throws", async () => {
    const warns: unknown[] = [];
    const seen: FeedStampStats[] = [];
    let t = 0;
    const stamp = makeFeedStamper({
      getDb: () => {
        throw new Error("no database");
      },
      onWarn: (e) => warns.push(e),
      onStats: (s) => seen.push(s),
      now: () => t,
    });
    const input = snap([ac({ icao24: "a00001", typecode: "B738" })]);
    expect(await stamp(input)).toBe(input);
    expect(await stamp(input)).toBe(input);
    expect(warns).toHaveLength(1); // second one within the window is suppressed
    t += 61_000;
    await stamp(input);
    expect(warns).toHaveLength(2);
    expect(seen[0]).toMatchObject({ skipped: true });
  });

  it("serves unstamped when the query exceeds the timeout", async () => {
    const slowDb = {
      select: () => ({
        from: () => ({
          where: () => new Promise((resolve) => setTimeout(() => resolve([]), 500)),
        }),
      }),
    } as unknown as Database;
    const warns: unknown[] = [];
    const stamp = makeFeedStamper({
      getDb: () => slowDb,
      timeoutMs: 20,
      onWarn: (e) => warns.push(e),
    });
    const input = snap([ac({ icao24: "a00001", typecode: "B738" })]);
    const started = Date.now();
    expect(await stamp(input)).toBe(input);
    expect(Date.now() - started).toBeLessThan(400);
    expect(warns).toHaveLength(1);
  });

  it("does no query for an empty snapshot", async () => {
    let called = false;
    const stamp = makeFeedStamper({
      getDb: () => {
        called = true;
        throw new Error("should not be used");
      },
    });
    const input = snap([]);
    expect(await stamp(input)).toBe(input);
    expect(called).toBe(false);
  });

  /** A fake handle whose lookups the test settles by hand. */
  function manualDb() {
    const pending: ((rows: unknown[]) => void)[] = [];
    const failing: ((err: Error) => void)[] = [];
    let started = 0;
    const db = {
      select: () => ({
        from: () => ({
          where: () => {
            started += 1;
            return new Promise((resolve, reject) => {
              pending.push(resolve);
              failing.push(reject);
            });
          },
        }),
      }),
    } as unknown as Database;
    return {
      db,
      started: () => started,
      resolve: (rows: unknown[]) => pending.shift()?.(rows),
      fail: (e: Error) => failing.shift()?.(e),
    };
  }

  it("allows one lookup in flight: a lookup that never resolves starts no further queries", async () => {
    const m = manualDb();
    let t = 0;
    const seen: FeedStampStats[] = [];
    const stamp = makeFeedStamper({
      getDb: () => m.db,
      timeoutMs: 10,
      cooldownMs: 1_000,
      now: () => t,
      onStats: (x) => seen.push(x),
    });
    const input = snap([ac({ icao24: "a00001", typecode: "B738" })]);
    expect(await stamp(input)).toBe(input); // times out, query left hanging
    expect(m.started()).toBe(1);
    // Even after the cool-down passes, the hung query still holds the slot.
    t += 5_000;
    for (let i = 0; i < 5; i++) expect(await stamp(input)).toBe(input);
    expect(m.started()).toBe(1);
    expect(seen.every((x) => x.skipped)).toBe(true);
    // It finally settles; with the cool-down over, stamping resumes.
    m.resolve([]);
    await new Promise((r) => setTimeout(r, 0));
    const next = stamp(input);
    await new Promise((r) => setTimeout(r, 0));
    m.resolve([{ icao24: "a00001", typecode: "B38M", registration: null }]);
    expect((await next).aircraft[0].typecode).toBe("B38M");
    expect(m.started()).toBe(2);
  });

  it("pauses lookups for the cool-down after a timeout, then resumes", async () => {
    const m = manualDb();
    let t = 0;
    const stamp = makeFeedStamper({
      getDb: () => m.db,
      timeoutMs: 10,
      cooldownMs: 30_000,
      now: () => t,
    });
    const input = snap([ac({ icao24: "a00001", typecode: "B738" })]);
    await stamp(input); // timeout at t=0
    m.resolve([]); // the query settles, freeing the slot
    await new Promise((r) => setTimeout(r, 0));
    t = 29_000;
    expect(await stamp(input)).toBe(input); // still cooling down
    expect(m.started()).toBe(1);
    t = 31_000;
    const next = stamp(input);
    await new Promise((r) => setTimeout(r, 0));
    expect(m.started()).toBe(2);
    m.resolve([{ icao24: "a00001", typecode: "B38M", registration: null }]);
    expect((await next).aircraft[0].typecode).toBe("B38M");
  });

  it("an error starts the cool-down too", async () => {
    const m = manualDb();
    let t = 0;
    const stamp = makeFeedStamper({ getDb: () => m.db, cooldownMs: 30_000, now: () => t });
    const input = snap([ac({ icao24: "a00001", typecode: "B738" })]);
    const first = stamp(input);
    await new Promise((r) => setTimeout(r, 0));
    m.fail(new Error("boom"));
    expect(await first).toBe(input);
    t = 1_000;
    expect(await stamp(input)).toBe(input);
    expect(m.started()).toBe(1);
    t = 31_000;
    const again = stamp(input);
    await new Promise((r) => setTimeout(r, 0));
    expect(m.started()).toBe(2);
    m.resolve([]);
    await again;
  });
});
