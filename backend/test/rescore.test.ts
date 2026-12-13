/**
 * Re-scoring: the "points are a re-derivable projection" lever.
 *
 * Exercises the two ways a catch's projection goes stale — reference DATA growth
 * (a foreign airframe the registry learned after upload) and a scoring-LOGIC
 * version bump — plus the dry-run/apply/idempotency contract, against a real
 * PGlite Postgres so the registry→typecode join and the UPDATE run for real.
 */

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { eq, sql } from "drizzle-orm";
import { beforeEach, describe, expect, it } from "vitest";
import { CURRENT_SCORING_VERSION } from "../src/catches/points.js";
import { rescoreCatches } from "../src/catches/rescore.js";
import type { Database } from "../src/db/client.js";
import { catches, devices, registry, typecodes } from "../src/db/schema.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

describe("rescoreCatches", () => {
  let db: Database;
  let deviceId: string;

  // A foreign widebody the registry learned AFTER these catches were frozen at
  // the unknown floor; and a US airframe that scored correctly from the start.
  const FOREIGN = "aaa111";
  const KNOWN = "bbb222";

  let uuidSeq = 0;
  let caughtSeq = 0;
  const uuid = () => `00000000-0000-4000-8000-${String(++uuidSeq).padStart(12, "0")}`;

  async function insertCatch(opts: {
    icao24: string;
    typecode?: string | null;
    rarity?: string | null;
    points: number;
    scoringVersion?: number;
    firstOfType?: boolean;
    guessKind?: string | null;
    guessCorrect?: boolean;
    /** Frozen press size (defaults to the column default: a lone catch). */
    pressSize?: number;
    /** The callsign frozen on the row at catch time (default: none). */
    callsign?: string | null;
    /** Defaults PRE the 2026-08-13 route re-balance cutover (legacy +10% era). */
    caughtAt?: Date;
  }): Promise<string> {
    const rows = await db
      .insert(catches)
      .values({
        catchUuid: uuid(),
        deviceId,
        icao24: opts.icao24,
        callsign: opts.callsign ?? null,
        typecode: opts.typecode ?? null,
        rarity: opts.rarity ?? null,
        points: opts.points,
        scoringVersion: opts.scoringVersion ?? CURRENT_SCORING_VERSION,
        // Default false: these are FROZEN historical rows, not first-of-type
        // (the column default + the "no historical bonus" semantics).
        firstOfType: opts.firstOfType ?? false,
        // Frozen guess verdict (defaults mirror the columns: no guess).
        guessKind: opts.guessKind ?? null,
        guessCorrect: opts.guessCorrect ?? false,
        pressSize: opts.pressSize ?? 1,
        // Staggered a second apart: the rescore re-counts presses, and two
        // airframes sharing a (device, instant) would read as a double.
        caughtAt:
          opts.caughtAt ?? new Date(Date.parse("2026-06-11T00:00:00Z") + ++caughtSeq * 1000),
        observerLat: 37.8,
        observerLon: -122.3,
      })
      .returning({ id: catches.id });
    return rows[0].id;
  }

  beforeEach(async () => {
    uuidSeq = 0;
    db = await makeTestDb();
    await db.insert(typecodes).values([
      { typecode: "C172", manufacturer: "Cessna", model: "172", type: "ga", rarity: "common" },
      { typecode: "A388", manufacturer: "Airbus", model: "A-380", type: "wide", rarity: "epic" },
    ]);
    await db.insert(registry).values([
      { icao24: KNOWN, typecode: "C172", source: "faa" },
      { icao24: FOREIGN, typecode: "A388", source: "faa" },
    ]);
    const dev = await db
      .insert(devices)
      .values({ tokenHash: "hash-1" })
      .returning({ id: devices.id });
    deviceId = dev[0].id;
  });

  it("re-resolves a catch frozen at the unknown floor (reference data grew)", async () => {
    const id = await insertCatch({ icao24: FOREIGN, rarity: null, typecode: null, points: 10 });

    // Dry run: full delta computed, nothing written.
    const dry = await rescoreCatches(db, { dryRun: true });
    expect(dry.scanned).toBe(1);
    expect(dry.changed).toBe(1);
    expect(dry.pointsBefore).toBe(10);
    expect(dry.pointsAfter).toBe(100);
    expect(dry.applied).toBe(false);
    expect(dry.transitions).toEqual([{ from: "unknown", to: "epic", catches: 1, pointsDelta: 90 }]);
    const untouched = await db.select().from(catches).where(eq(catches.id, id));
    expect(untouched[0].points).toBe(10);
    expect(untouched[0].rarity).toBeNull();

    // Apply: new projection persisted.
    const applied = await rescoreCatches(db, {});
    expect(applied.changed).toBe(1);
    expect(applied.written).toBe(1);
    expect(applied.applied).toBe(true);
    const after = await db.select().from(catches).where(eq(catches.id, id));
    expect(after[0].points).toBe(100);
    expect(after[0].rarity).toBe("epic");
    expect(after[0].typecode).toBe("A388");
    expect(after[0].scoringVersion).toBe(CURRENT_SCORING_VERSION);
  });

  describe("Legendary airframes (scoring v13)", () => {
    // The 747-8 two players caught as AF1 on 2026-12-12.
    const AF1 = "af83f3";

    beforeEach(async () => {
      await db.insert(typecodes).values([
        {
          typecode: "B748",
          manufacturer: "Boeing",
          model: "747-8",
          type: "wide",
          rarity: "epic",
        },
      ]);
    });

    it("lifts a past Air Force One catch from Epic to Legendary, bonuses scaling with it", async () => {
      await db.insert(registry).values([{ icao24: AF1, typecode: "B748", source: "faa" }]);
      // As scored on the day: 100 base + 50 first-of-type + 25 type guess + 50 notable.
      const id = await insertCatch({
        icao24: AF1,
        typecode: "B748",
        rarity: "epic",
        points: 225,
        scoringVersion: 12,
        firstOfType: true,
        guessKind: "type",
        guessCorrect: true,
        caughtAt: new Date("2026-12-12T18:31:28Z"),
      });
      await db
        .update(catches)
        .set({ notableKind: "government", notableName: "US Government" })
        .where(eq(catches.id, id));

      const report = await rescoreCatches(db, {});
      expect(report.transitions).toEqual([
        { from: "epic", to: "legendary", catches: 1, pointsDelta: 900 },
      ]);
      const after = await db.select().from(catches).where(eq(catches.id, id));
      // 500 base + 250 first-of-type + 125 type guess + 250 notable.
      expect(after[0].points).toBe(1125);
      expect(after[0].rarity).toBe("legendary");
      expect(after[0].typecode).toBe("B748");
      expect(after[0].scoringVersion).toBe(CURRENT_SCORING_VERSION);
    });

    it("is Legendary even when the registry has no typecode for the airframe", async () => {
      const id = await insertCatch({ icao24: AF1, points: 10, scoringVersion: 12 });
      await rescoreCatches(db, {});
      const after = await db.select().from(catches).where(eq(catches.id, id));
      expect(after[0].points).toBe(500);
      expect(after[0].rarity).toBe("legendary");
      expect(after[0].typecode).toBeNull();
    });

    it("leaves another airframe of the same type at its type's tier", async () => {
      await db.insert(registry).values([{ icao24: "ccc333", typecode: "B748", source: "faa" }]);
      const id = await insertCatch({ icao24: "ccc333", points: 10, scoringVersion: 12 });
      await rescoreCatches(db, {});
      const after = await db.select().from(catches).where(eq(catches.id, id));
      expect(after[0].points).toBe(100);
      expect(after[0].rarity).toBe("epic");
    });
  });

  describe("Legendary callsigns (scoring v14)", () => {
    // KNOWN resolves to C172 → common (base 10): any plane can fly as AF2.
    it("lifts a past catch flown as AF2 to Legendary and leaves the airframe's other catches alone", async () => {
      const af2 = await insertCatch({
        icao24: KNOWN,
        callsign: "AF2",
        typecode: "C172",
        rarity: "common",
        points: 15,
        scoringVersion: 13,
        firstOfType: true,
      });
      const ordinary = await insertCatch({
        icao24: KNOWN,
        callsign: "SAM123",
        typecode: "C172",
        rarity: "common",
        points: 10,
        scoringVersion: 13,
      });

      const report = await rescoreCatches(db, {});
      expect(report.transitions).toEqual([
        { from: "common", to: "legendary", catches: 1, pointsDelta: 735 },
      ]);
      const [lifted] = await db.select().from(catches).where(eq(catches.id, af2));
      // 500 base + 250 first-of-type. The typecode stays the plane's own.
      expect(lifted).toMatchObject({ points: 750, rarity: "legendary", typecode: "C172" });
      const [same] = await db.select().from(catches).where(eq(catches.id, ordinary));
      expect(same).toMatchObject({ points: 10, rarity: "common" });
    });

    it("counts AF1 on any airframe, whatever the case or padding", async () => {
      const id = await insertCatch({
        icao24: KNOWN,
        callsign: " af1 ",
        points: 10,
        scoringVersion: 13,
      });
      await rescoreCatches(db, {});
      const [after] = await db.select().from(catches).where(eq(catches.id, id));
      expect(after).toMatchObject({ points: 500, rarity: "legendary" });
    });

    it("does not match a longer callsign that only starts with AF2", async () => {
      const id = await insertCatch({
        icao24: KNOWN,
        callsign: "AF21",
        points: 10,
        scoringVersion: 13,
      });
      await rescoreCatches(db, {});
      const [after] = await db.select().from(catches).where(eq(catches.id, id));
      expect(after).toMatchObject({ points: 10, rarity: "common" });
    });
  });

  describe("multi-catch bonus (scoring v10, retroactive)", () => {
    const PRESS = new Date("2026-07-04T18:00:00Z");

    it("pays a stored press size on the v9→v10 rescore and leaves lone catches of the same airframe alone", async () => {
      // KNOWN resolves to C172 → common (base 10); FOREIGN to A388 → epic (100).
      const double = await insertCatch({
        icao24: FOREIGN,
        typecode: "A388",
        rarity: "epic",
        points: 100,
        scoringVersion: 9,
        pressSize: 2,
        caughtAt: PRESS,
      });
      const triple = await insertCatch({
        icao24: FOREIGN,
        typecode: "A388",
        rarity: "epic",
        points: 150,
        scoringVersion: 9,
        pressSize: 3,
        firstOfType: true,
      });
      const lone = await insertCatch({
        icao24: FOREIGN,
        typecode: "A388",
        rarity: "epic",
        points: 100,
        scoringVersion: 9,
      });

      const dry = await rescoreCatches(db, { dryRun: true });
      expect(dry.scanned).toBe(3);
      expect(dry.changed).toBe(2);
      expect(dry.pointsAfter - dry.pointsBefore).toBe(25 + 50);

      await rescoreCatches(db, {});
      const pts = async (id: string) =>
        (await db.select().from(catches).where(eq(catches.id, id)))[0];
      expect((await pts(double)).points).toBe(125); // 100 + round(100*0.25)
      expect((await pts(triple)).points).toBe(200); // 100 + first-of-type 50 + round(100*0.5)
      expect((await pts(lone)).points).toBe(100);
      expect((await pts(lone)).scoringVersion).toBe(CURRENT_SCORING_VERSION);
      expect((await pts(double)).pressSize).toBe(2); // no sibling row: the stored size stands
    });

    it("re-counts a press the insert missed (uploaded between the migration and the deploy) and never lowers one", async () => {
      // Two airframes at one instant, both still press_size 1 at v9.
      const a = await insertCatch({
        icao24: FOREIGN,
        typecode: "A388",
        rarity: "epic",
        points: 100,
        scoringVersion: 9,
        caughtAt: PRESS,
      });
      const b = await insertCatch({
        icao24: KNOWN,
        typecode: "C172",
        rarity: "common",
        points: 10,
        scoringVersion: 9,
        caughtAt: PRESS,
      });
      // A stored triple whose siblings were deleted keeps its size.
      const survivor = await insertCatch({
        icao24: FOREIGN,
        typecode: "A388",
        rarity: "epic",
        points: 150,
        scoringVersion: 9,
        pressSize: 3,
      });

      const dry = await rescoreCatches(db, { dryRun: true });
      expect(dry.pointsAfter - dry.pointsBefore).toBe(25 + 3);
      const row = async (id: string) =>
        (await db.select().from(catches).where(eq(catches.id, id)))[0];
      expect((await row(a)).pressSize).toBe(1); // a dry run writes nothing

      await rescoreCatches(db, {});
      expect((await row(a)).pressSize).toBe(2);
      expect((await row(a)).points).toBe(125);
      expect((await row(b)).pressSize).toBe(2);
      expect((await row(b)).points).toBe(13); // 10 + round(10*0.25)
      expect((await row(survivor)).pressSize).toBe(3);
      expect((await row(survivor)).points).toBe(150);
    });

    it("migration 0013's backfill counts distinct airframes per (device, instant)", async () => {
      // A real double, a restored duplicate row (same airframe, same instant),
      // and a lone catch, all as they sit before the migration: press_size 1.
      const a = await insertCatch({ icao24: FOREIGN, points: 100, caughtAt: PRESS });
      const b = await insertCatch({ icao24: KNOWN, points: 10, caughtAt: PRESS });
      const dupInstant = new Date("2026-07-05T18:00:00Z");
      const d1 = await insertCatch({ icao24: KNOWN, points: 10, caughtAt: dupInstant });
      const d2 = await insertCatch({ icao24: KNOWN, points: 10, caughtAt: dupInstant });
      const lone = await insertCatch({ icao24: KNOWN, points: 10 });

      const migration = readFileSync(
        join(dirname(fileURLToPath(import.meta.url)), "../drizzle/0013_press-size.sql"),
        "utf8",
      );
      const backfill = migration.split("--> statement-breakpoint")[1];
      expect(backfill).toContain("UPDATE");
      await db.execute(sql.raw(backfill));

      const size = async (id: string) =>
        (await db.select().from(catches).where(eq(catches.id, id)))[0].pressSize;
      expect(await size(a)).toBe(2);
      expect(await size(b)).toBe(2);
      expect(await size(d1)).toBe(1);
      expect(await size(d2)).toBe(1);
      expect(await size(lone)).toBe(1);
    });
  });

  it("re-scores a STORED first-of-type catch to base + 50% (the bonus floats with the re-derived base)", async () => {
    // A first-of-type catch frozen at the unknown floor. Re-score resolves it to
    // epic (base 100) and adds the +50% first-of-type bonus → 150. The stored
    // flag is READ off the row, never recomputed from history.
    const id = await insertCatch({
      icao24: FOREIGN,
      rarity: null,
      typecode: null,
      points: 10,
      firstOfType: true,
    });
    const applied = await rescoreCatches(db, {});
    expect(applied.changed).toBe(1);
    expect(applied.pointsAfter).toBe(150); // 100 base + round(100*0.5) bonus
    const after = await db.select().from(catches).where(eq(catches.id, id));
    expect(after[0].points).toBe(150);
    expect(after[0].rarity).toBe("epic");
    expect(after[0].firstOfType).toBe(true); // flag preserved, not recomputed
    expect(after[0].scoringVersion).toBe(CURRENT_SCORING_VERSION);
  });

  it("re-scores a catch with a STORED correct guess from the frozen flags (verdict frozen, amount floats)", async () => {
    // A correct TYPE guess frozen at the unknown floor. Re-score resolves the
    // base to epic (100) and re-applies the +25% type-guess bonus → 125. The
    // verdict is READ off the row — never re-verified against live route/
    // registry truth — while the AMOUNT floats with the re-derived base.
    const id = await insertCatch({
      icao24: FOREIGN,
      rarity: null,
      typecode: null,
      points: 13, // unknown floor 10 + round(10*0.25)=3 as scored at upload
      guessKind: "type",
      guessCorrect: true,
    });
    const applied = await rescoreCatches(db, {});
    expect(applied.changed).toBe(1);
    const after = await db.select().from(catches).where(eq(catches.id, id));
    expect(after[0].points).toBe(125); // 100 base + round(100*0.25)
    expect(after[0].guessKind).toBe("type"); // frozen, not rewritten
    expect(after[0].guessCorrect).toBe(true);
    expect(after[0].scoringVersion).toBe(CURRENT_SCORING_VERSION);
  });

  it("a stored ROUTE guess re-scores at its ERA's fraction — the 2026-08-13 re-balance never lifts old rows", async () => {
    // Caught 2026-06-11 (the fixture default), PRE the +10% → +25% cutover:
    // the re-derived bonus stays at the legacy +10%, stacked on first-of-type.
    const preId = await insertCatch({
      icao24: FOREIGN,
      rarity: null,
      typecode: null,
      points: 10,
      firstOfType: true,
      guessKind: "route",
      guessCorrect: true,
    });
    // Same airframe, same frozen verdict, caught AFTER the cutover: +25%.
    // Sharing the pre-cutover row's memoized score would be the era bug —
    // this pair pins the (…, era) memo key.
    const postId = await insertCatch({
      icao24: FOREIGN,
      rarity: null,
      typecode: null,
      points: 10,
      firstOfType: true,
      guessKind: "route",
      guessCorrect: true,
      caughtAt: new Date("2026-09-01T00:00:00Z"),
    });
    await rescoreCatches(db, {});
    const pre = await db.select().from(catches).where(eq(catches.id, preId));
    expect(pre[0].points).toBe(160); // 100 base + 50 first-of-type + round(100*0.1)=10
    const post = await db.select().from(catches).where(eq(catches.id, postId));
    expect(post[0].points).toBe(175); // 100 base + 50 first-of-type + round(100*0.25)=25
  });

  it("a stored INCORRECT guess earns nothing on re-score", async () => {
    const id = await insertCatch({
      icao24: FOREIGN,
      rarity: null,
      typecode: null,
      points: 10,
      guessKind: "type",
      guessCorrect: false,
    });
    await rescoreCatches(db, {});
    const after = await db.select().from(catches).where(eq(catches.id, id));
    expect(after[0].points).toBe(100); // base only — the frozen verdict says wrong
  });

  it("v2→v3 regime bump is a ZERO-DELTA: pre-guess rows restamp without moving a point", async () => {
    // Rows scored under regime 2 with their v2-correct points (no guesses exist
    // pre-v3 — guess_correct defaults false). The version bump makes them stale;
    // re-scoring must move ZERO points and only restamp the version. This is
    // the property the prod rollout dry-run (`rescore -- --all --dry-run`)
    // verifies before applying.
    const plain = await insertCatch({
      icao24: KNOWN,
      typecode: "C172",
      rarity: "common",
      points: 10,
      scoringVersion: 2,
    });
    const bonused = await insertCatch({
      icao24: FOREIGN,
      typecode: "A388",
      rarity: "epic",
      points: 150, // epic 100 + first-of-type 50, correct under v2 AND v3
      scoringVersion: 2,
      firstOfType: true,
    });
    const report = await rescoreCatches(db, {});
    expect(report.scanned).toBe(2); // both stale by version
    expect(report.changed).toBe(0); // …but no projection moved
    expect(report.written).toBe(2); // version restamps only
    expect(report.pointsAfter).toBe(report.pointsBefore);
    for (const id of [plain, bonused]) {
      const after = await db.select().from(catches).where(eq(catches.id, id));
      expect(after[0].scoringVersion).toBe(CURRENT_SCORING_VERSION);
    }
  });

  it("is idempotent — a second run over settled data changes nothing", async () => {
    await insertCatch({ icao24: FOREIGN, rarity: null, points: 10 });
    await rescoreCatches(db, {});
    const second = await rescoreCatches(db, {});
    expect(second.scanned).toBe(0); // resolved + current → no longer stale
    expect(second.changed).toBe(0);
  });

  it("leaves correctly-scored, current rows untouched in the default scope", async () => {
    const id = await insertCatch({ icao24: KNOWN, typecode: "C172", rarity: "common", points: 10 });
    const report = await rescoreCatches(db, {});
    expect(report.scanned).toBe(0); // rarity set + version current → not stale
    const after = await db.select().from(catches).where(eq(catches.id, id));
    expect(after[0].points).toBe(10);
  });

  it("--all re-scans resolved rows but reports no change when scoring is unchanged", async () => {
    await insertCatch({ icao24: KNOWN, typecode: "C172", rarity: "common", points: 10 });
    const report = await rescoreCatches(db, { all: true });
    expect(report.scanned).toBe(1);
    expect(report.changed).toBe(0);
    expect(report.written).toBe(0);
  });

  it("restamps an older-regime row whose points don't change", async () => {
    // scoringVersion 0 < CURRENT → selected as stale; re-resolves to the same
    // common/10, so the projection is identical but the version is restamped.
    const id = await insertCatch({
      icao24: KNOWN,
      typecode: "C172",
      rarity: "common",
      points: 10,
      scoringVersion: 0,
    });
    const report = await rescoreCatches(db, {});
    expect(report.scanned).toBe(1);
    expect(report.changed).toBe(0); // projection identical
    expect(report.written).toBe(1); // but a version restamp was written
    const after = await db.select().from(catches).where(eq(catches.id, id));
    expect(after[0].scoringVersion).toBe(CURRENT_SCORING_VERSION);
  });

  it("resolves each airframe once and batches its catches", async () => {
    await insertCatch({ icao24: FOREIGN, rarity: null, points: 10 });
    await insertCatch({ icao24: FOREIGN, rarity: null, points: 10 });
    const report = await rescoreCatches(db, {});
    expect(report.scanned).toBe(2);
    expect(report.distinctIcaos).toBe(1);
    expect(report.changed).toBe(2);
    expect(report.pointsAfter).toBe(200);
    expect(report.transitions[0]).toEqual({
      from: "unknown",
      to: "epic",
      catches: 2,
      pointsDelta: 180,
    });
  });
});
