import type { FastifyInstance } from "fastify";
import { afterEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import type { Database } from "../src/db/client.js";
import { catches } from "../src/db/schema.js";
import { DrizzleCatchStore, DrizzleIdentityStore } from "../src/identity/store.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

/**
 * The leaderboard's weeks and months turn over at midnight US Eastern from
 * the week after Mon 2026-12-14 and the month after December 2026. End to end
 * over PGlite: the changeover week and month run five hours long, nothing is
 * counted twice or dropped, and later periods follow daylight saving.
 * (`leaderboardWindows.route.test.ts` covers the earlier 00:00 UTC periods.)
 */

/** A UTC instant, 1-based month. */
function utc(y: number, m1: number, d: number, h = 0, min = 0): Date {
  return new Date(Date.UTC(y, m1 - 1, d, h, min));
}

describe("GET /v1/leaderboard: midnight Eastern boundaries", () => {
  let current: FastifyInstance | undefined;
  let db: Database;
  let uuidSeq = 0;

  /** A fresh app + database whose clock reads `now`. */
  async function at(now: Date) {
    await current?.close();
    db = await makeTestDb();
    current = await buildApp({
      identityStore: new DrizzleIdentityStore(db),
      catchStore: new DrizzleCatchStore(db),
      nowSeconds: () => Math.floor(now.getTime() / 1000),
      rateLimitNow: () => 0,
    });
  }

  afterEach(async () => {
    await current?.close();
    current = undefined;
  });

  function app(): FastifyInstance {
    if (!current) throw new Error("call at() first");
    return current;
  }

  /** Register a device and claim `handle` for it. */
  async function player(handle: string): Promise<string> {
    const res = await app().inject({ method: "POST", url: "/v1/devices" });
    const { deviceId, deviceToken } = res.json();
    const claimed = await app().inject({
      method: "PUT",
      url: "/v1/devices/me/handle",
      headers: { authorization: `Bearer ${deviceToken}` },
      payload: { handle },
    });
    expect(claimed.statusCode).toBe(200);
    return deviceId;
  }

  async function seedCatch(deviceId: string, points: number, caughtAt: Date) {
    uuidSeq += 1;
    await db.insert(catches).values({
      catchUuid: `00000000-0000-4000-8000-${uuidSeq.toString(16).padStart(12, "0")}`,
      deviceId,
      icao24: "abc123",
      callsign: null,
      typecode: null,
      rarity: null,
      points,
      scoringVersion: 2,
      firstOfType: false,
      guessKind: null,
      guessValue: null,
      guessCorrect: false,
      caughtAt,
      observerLat: 37.8,
      observerLon: -122.27,
      headingDeg: null,
      elevationDeg: null,
      headingAccuracyDeg: null,
      aircraftLat: null,
      aircraftLon: null,
      aircraftAltitudeMeters: null,
      aircraftPositionTimestamp: null,
      validation: null,
    });
  }

  async function board(window: "week" | "month") {
    const res = await app().inject({ method: "GET", url: `/v1/leaderboard?window=${window}` });
    expect(res.statusCode).toBe(200);
    return res.json();
  }

  const points = (b: { entries: { handle: string; points: number }[] }) =>
    Object.fromEntries(b.entries.map((e) => [e.handle, e.points]));

  it("the changeover week keeps its 00:00 UTC start and ends at 00:00 Eastern", async () => {
    await at(utc(2026, 12, 16, 12)); // Wed
    const ann = await player("ann");
    const bob = await player("bob");
    await seedCatch(bob, 40, utc(2026, 12, 13, 23, 30)); // last week, before 00:00 UTC
    await seedCatch(ann, 10, utc(2026, 12, 14, 2)); // Sun 9 PM Eastern: still THIS week
    await seedCatch(ann, 5, utc(2026, 12, 15, 12));

    const week = await board("week");
    expect(week.resetsAt).toBe("2026-12-21T05:00:00.000Z");
    expect(points(week)).toEqual({ ann: 15 });
    expect(week.champions).toEqual([{ handle: "bob", points: 40, weekStart: "2026-12-07" }]);
  });

  it("Sunday 11:30 PM Eastern is still the changeover week", async () => {
    await at(utc(2026, 12, 21, 4, 30));
    const ann = await player("ann");
    await seedCatch(ann, 10, utc(2026, 12, 14, 0)); // the week's first instant
    await seedCatch(ann, 7, utc(2026, 12, 21, 2)); // inside the extra five hours

    const week = await board("week");
    expect(week.resetsAt).toBe("2026-12-21T05:00:00.000Z");
    expect(points(week)).toEqual({ ann: 17 });
    expect(week.champions).toEqual([]); // the week of Dec 7 had no catches
  });

  it("the changeover week's crown counts catches up to 00:00 Eastern, once", async () => {
    await at(utc(2026, 12, 21, 6)); // Mon 1 AM Eastern: the first Eastern week
    const ann = await player("ann");
    const bob = await player("bob");
    await seedCatch(ann, 10, utc(2026, 12, 18, 12));
    await seedCatch(bob, 8, utc(2026, 12, 18, 12));
    await seedCatch(bob, 5, utc(2026, 12, 21, 3)); // Sun 10 PM Eastern: wins it for bob
    await seedCatch(ann, 20, utc(2026, 12, 21, 5, 30)); // after midnight Eastern: new week

    const week = await board("week");
    expect(week.resetsAt).toBe("2026-12-28T05:00:00.000Z");
    expect(points(week)).toEqual({ ann: 20 });
    expect(week.champions).toEqual([{ handle: "bob", points: 13, weekStart: "2026-12-14" }]);
  });

  it("December 2026 ends at 00:00 Eastern on Jan 1", async () => {
    await at(utc(2026, 12, 31, 12));
    expect((await board("month")).resetsAt).toBe("2027-01-01T05:00:00.000Z");

    await at(utc(2027, 1, 1, 6));
    const ann = await player("ann");
    const bob = await player("bob");
    await seedCatch(ann, 10, utc(2026, 12, 1, 1)); // Dec 1 01:00 UTC: December, as it was
    await seedCatch(bob, 12, utc(2027, 1, 1, 2)); // Dec 31 9 PM Eastern: December
    await seedCatch(ann, 3, utc(2027, 1, 1, 5, 30)); // January

    const month = await board("month");
    expect(month.resetsAt).toBe("2027-02-01T05:00:00.000Z");
    expect(points(month)).toEqual({ ann: 3 });
    expect(month.monthlyChampions).toEqual([
      { handle: "bob", points: 12, monthStart: "2026-12-01" },
    ]);
  });

  it("in summer the week turns over at 04:00 UTC (00:00 EDT)", async () => {
    await at(utc(2027, 7, 14, 12)); // Wed
    const ann = await player("ann");
    const bob = await player("bob");
    await seedCatch(bob, 9, utc(2027, 7, 12, 3, 30)); // Sun 11:30 PM EDT: last week
    await seedCatch(ann, 4, utc(2027, 7, 12, 4, 30)); // Mon 12:30 AM EDT: this week

    const week = await board("week");
    expect(week.resetsAt).toBe("2027-07-19T04:00:00.000Z");
    expect(points(week)).toEqual({ ann: 4 });
    expect(week.champions).toEqual([{ handle: "bob", points: 9, weekStart: "2027-07-05" }]);

    const month = await board("month");
    expect(month.resetsAt).toBe("2027-08-01T04:00:00.000Z");
    expect(points(month)).toEqual({ ann: 4, bob: 9 });
  });

  it("backfills undecided weeks on both sides of the changeover with the right bounds", async () => {
    await at(utc(2027, 1, 6, 12)); // nobody opened the board since early December
    const ann = await player("ann");
    const bob = await player("bob");
    await seedCatch(ann, 5, utc(2026, 12, 8, 12)); // week of Dec 7 (UTC)
    await seedCatch(bob, 6, utc(2026, 12, 14, 1)); // week of Dec 14, not Dec 7
    await seedCatch(ann, 7, utc(2026, 12, 21, 4)); // week of Dec 14's last hour
    await seedCatch(bob, 9, utc(2026, 12, 28, 4)); // week of Dec 21's last hour
    await seedCatch(ann, 2, utc(2026, 12, 28, 6)); // week of Dec 28

    const week = await board("week");
    expect(week.champions).toEqual([{ handle: "ann", points: 2, weekStart: "2026-12-28" }]);
    const rows = await db.query.weeklyChampions.findMany();
    const byWeek = Object.fromEntries(rows.map((r) => [r.weekStart, r.points]));
    expect(byWeek).toEqual({
      "2026-12-07": 5,
      "2026-12-14": 7,
      "2026-12-21": 9,
      "2026-12-28": 2,
    });
  });
});
