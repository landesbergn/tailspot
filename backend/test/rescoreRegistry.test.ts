/**
 * Rescore after a registry correction or change (scoring v15): targeting by
 * hex, per-catch-time resolution across a change, the first-of-type refreeze
 * (one test per rule), and the v14→v15 zero-delta.
 */

import { eq } from "drizzle-orm";
import { beforeEach, describe, expect, it } from "vitest";
import { CURRENT_SCORING_VERSION } from "../src/catches/points.js";
import { formatReport, parseRescoreArgs, rescoreCatches } from "../src/catches/rescore.js";
import type { Database } from "../src/db/client.js";
import { catches, devices, registry, typecodes } from "../src/db/schema.js";
import { changeEntry, correctEntry } from "../src/registry/entries.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const MERIDIAN = "a00001"; // N901DM, stored PA46 (common), really P46T (rare)
const JET = "a00002"; // stored P46T (rare), really PA46 (common): a correction DOWN
const OTHER_PA46 = "a00003";
const OTHER_P46T = "a00004";
const CESSNA = "a00005";
const HMO = "c013c3"; // Bell 206 B06 (uncommon) → A220 BCS3 (common) at CHANGE_AT

const CHANGE_AT = new Date("2026-09-01T00:00:00Z");
// created_at instants, in order (t(0) is the earliest used).
const t = (n: number) => new Date(Date.parse("2026-07-01T00:00:00Z") + n * 86_400_000);

describe("rescore by hex and the first-of-type refreeze", () => {
  let db: Database;
  let dev: string;
  let dev2: string;
  let seq = 0;

  async function insertCatch(o: {
    icao24: string;
    typecode: string | null;
    rarity: string | null;
    points: number;
    firstOfType?: boolean;
    createdAt: Date;
    caughtAt?: Date;
    deviceId?: string;
    scoringVersion?: number;
  }): Promise<string> {
    seq += 1;
    const rows = await db
      .insert(catches)
      .values({
        catchUuid: `00000000-0000-4000-8000-${String(seq).padStart(12, "0")}`,
        deviceId: o.deviceId ?? dev,
        icao24: o.icao24,
        typecode: o.typecode,
        rarity: o.rarity,
        points: o.points,
        scoringVersion: o.scoringVersion ?? CURRENT_SCORING_VERSION,
        firstOfType: o.firstOfType ?? false,
        // Distinct instants so no two rows read as one shutter press.
        caughtAt: o.caughtAt ?? new Date(o.createdAt.getTime() - seq * 1000),
        createdAt: o.createdAt,
        observerLat: 37.8,
        observerLon: -122.3,
      })
      .returning({ id: catches.id });
    return rows[0].id;
  }

  const row = async (id: string) => (await db.select().from(catches).where(eq(catches.id, id)))[0];

  beforeEach(async () => {
    seq = 0;
    db = await makeTestDb();
    await db.insert(typecodes).values([
      { typecode: "PA46", manufacturer: "Piper", model: "PA-46", type: "ga", rarity: "common" },
      { typecode: "P46T", manufacturer: "Piper", model: "Meridian", type: "ga", rarity: "rare" },
      { typecode: "C172", manufacturer: "Cessna", model: "172", type: "ga", rarity: "common" },
      { typecode: "B06", manufacturer: "Bell", model: "206", type: "heli", rarity: "uncommon" },
      { typecode: "BCS3", manufacturer: "Airbus", model: "A220", type: "narrow", rarity: "common" },
    ]);
    await db.insert(registry).values([
      { icao24: MERIDIAN, registration: "N901DM", typecode: "PA46", source: "faa" },
      { icao24: JET, typecode: "P46T", source: "faa" },
      { icao24: OTHER_PA46, typecode: "PA46", source: "faa" },
      { icao24: OTHER_P46T, typecode: "P46T", source: "faa" },
      { icao24: CESSNA, typecode: "C172", source: "faa" },
      { icao24: HMO, registration: "C-FHMO", typecode: "B06", source: "faa" },
    ]);
    const ids = await db
      .insert(devices)
      .values([{ tokenHash: "h1" }, { tokenHash: "h2" }])
      .returning({ id: devices.id });
    dev = ids[0].id;
    dev2 = ids[1].id;
  });

  describe("rescoreCatches({ icao24s })", () => {
    it("re-scores every catch of the hexes, current or not, up AND down", async () => {
      // Both current-version and resolved: the default stale pass skips them.
      const up = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(1),
      });
      const down = await insertCatch({
        icao24: JET,
        typecode: "P46T",
        rarity: "rare",
        points: 50,
        createdAt: t(2),
      });
      const untouched = await insertCatch({
        icao24: CESSNA,
        typecode: "C172",
        rarity: "common",
        points: 10,
        createdAt: t(3),
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });
      await correctEntry(db, JET, { typecode: "PA46" });

      expect((await rescoreCatches(db, {})).scanned).toBe(0);

      const report = await rescoreCatches(db, { icao24s: [MERIDIAN, JET.toUpperCase()] });
      expect(report.scanned).toBe(2);
      expect(report.changed).toBe(2);
      expect(report.pointsBefore).toBe(60);
      expect(report.pointsAfter).toBe(60);
      expect(report.transitions).toEqual(
        expect.arrayContaining([
          { from: "common", to: "rare", catches: 1, pointsDelta: 40 },
          { from: "rare", to: "common", catches: 1, pointsDelta: -40 },
        ]),
      );
      expect(await row(up)).toMatchObject({ typecode: "P46T", rarity: "rare", points: 50 });
      expect(await row(down)).toMatchObject({ typecode: "PA46", rarity: "common", points: 10 });
      expect(await row(untouched)).toMatchObject({ points: 10 });
    });

    it("leaves catches on the far side of a change untouched, and splits the memo by entry", async () => {
      const pre = await insertCatch({
        icao24: HMO,
        typecode: "B06",
        rarity: "uncommon",
        points: 20,
        createdAt: t(1),
        caughtAt: new Date("2026-07-01T00:00:00Z"),
      });
      const post = await insertCatch({
        icao24: HMO,
        typecode: null,
        rarity: null,
        points: 10,
        createdAt: new Date("2026-09-02T00:00:00Z"),
        caughtAt: new Date("2026-09-02T00:00:00Z"),
      });
      await changeEntry(db, HMO, { typecode: "BCS3", source: "manual" }, CHANGE_AT);

      // A targeted pass, a full pass and a default pass all agree.
      for (const opts of [{ icao24s: [HMO] }, { all: true }, {}]) {
        await rescoreCatches(db, opts);
        expect(await row(pre)).toMatchObject({ typecode: "B06", rarity: "uncommon", points: 20 });
        expect(await row(post)).toMatchObject({ typecode: "BCS3", rarity: "common", points: 10 });
      }
      const again = await rescoreCatches(db, { icao24s: [HMO], dryRun: true });
      expect(again.changed).toBe(0);
    });

    it("refuses refreeze without icao24s, and icao24s with all", async () => {
      await expect(rescoreCatches(db, { refreezeFirstOfType: true })).rejects.toThrow();
      await expect(rescoreCatches(db, { all: true, icao24s: [HMO] })).rejects.toThrow();
    });
  });

  describe("refreezeFirstOfType", () => {
    it("two or more flagged: keeps the earliest flagged and clears the rest", async () => {
      // dev's first P46T (another hex), then the Meridian flagged as a PA46.
      const firstP46T = await insertCatch({
        icao24: OTHER_P46T,
        typecode: "P46T",
        rarity: "rare",
        points: 75,
        firstOfType: true,
        createdAt: t(1),
      });
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });

      const dry = await rescoreCatches(db, {
        icao24s: [MERIDIAN],
        refreezeFirstOfType: true,
        dryRun: true,
      });
      expect(dry.flagMoves).toEqual([
        {
          catchId: meridian,
          deviceId: dev,
          icao24: MERIDIAN,
          typecode: "P46T",
          from: true,
          to: false,
          pointsDelta: -25,
        },
      ]);
      // 15 → 50: rare base, no bonus (without the refreeze it would be 75).
      expect(dry.pointsAfter - dry.pointsBefore).toBe(35);
      expect(formatReport(dry, { icao24s: [MERIDIAN], refreezeFirstOfType: true })).toContain(
        "0 granted, 1 cleared  (flag Δ -25",
      );
      expect((await row(meridian)).firstOfType).toBe(true); // dry run wrote nothing

      await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      expect(await row(meridian)).toMatchObject({
        typecode: "P46T",
        points: 50,
        firstOfType: false,
      });
      expect(await row(firstP46T)).toMatchObject({ points: 75, firstOfType: true });
    });

    it("none flagged: flags the earliest, which can be on another hex", async () => {
      // The flag sat on the Meridian (dev's first "PA46"); dev's later real
      // PA46 has none. After the correction the real one is the first PA46.
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      const realPA46 = await insertCatch({
        icao24: OTHER_PA46,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(3),
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });

      const report = await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      expect(report.flagMoves).toEqual([
        expect.objectContaining({ catchId: realPA46, from: false, to: true, pointsDelta: 5 }),
      ]);
      expect(report.scanned).toBe(2); // the other hex joins because its flag moved
      // The Meridian keeps its flag: it is now dev's only (so first) P46T.
      expect(await row(meridian)).toMatchObject({ points: 75, firstOfType: true });
      expect(await row(realPA46)).toMatchObject({ points: 15, firstOfType: true });
    });

    it("none flagged: never hands a flag to a catch older than the feature", async () => {
      // dev2's flagged catch marks when first-of-type began (t(5)).
      await insertCatch({
        icao24: CESSNA,
        typecode: "C172",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(5),
        deviceId: dev2,
      });
      // dev's P46T (really a PA46, flagged as P46T) and an older real PA46.
      const oldPA46 = await insertCatch({
        icao24: OTHER_PA46,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(1),
      });
      const jet = await insertCatch({
        icao24: JET,
        typecode: "P46T",
        rarity: "rare",
        points: 75,
        firstOfType: true,
        createdAt: t(6),
      });
      await correctEntry(db, JET, { typecode: "PA46" });

      const report = await rescoreCatches(db, { icao24s: [JET], refreezeFirstOfType: true });
      // Group (dev, PA46): old (t1, unflagged) + jet (t6, flagged) = one flag,
      // left alone. Group (dev, P46T): empty. So nothing moves...
      expect(report.flagMoves).toEqual([]);
      expect(await row(jet)).toMatchObject({ typecode: "PA46", points: 15, firstOfType: true });

      // Unflag the jet: the flag goes to the earliest catch at or after the
      // floor (the jet, t6), never to the older PA46 (t1).
      await db.update(catches).set({ firstOfType: false }).where(eq(catches.id, jet));
      const second = await rescoreCatches(db, { icao24s: [JET], refreezeFirstOfType: true });
      expect(second.flagMoves).toEqual([
        expect.objectContaining({ catchId: jet, from: false, to: true }),
      ]);
      expect((await row(oldPA46)).firstOfType).toBe(false);

      // A pair whose only catch predates the feature gets no flag at all.
      await correctEntry(db, OTHER_PA46, { typecode: "C172" });
      const third = await rescoreCatches(db, {
        icao24s: [OTHER_PA46],
        refreezeFirstOfType: true,
      });
      expect(third.flagMoves).toEqual([]);
      expect(await row(oldPA46)).toMatchObject({ typecode: "C172", firstOfType: false });
    });

    it("exactly one flagged but on a later catch: the flag moves to the earliest", async () => {
      // dev's earlier real P46T was uploaded unflagged (e.g. while the hex was
      // mistyped elsewhere); the Meridian correction puts both in one pair.
      const earlier = await insertCatch({
        icao24: OTHER_P46T,
        typecode: "P46T",
        rarity: "rare",
        points: 50,
        createdAt: t(3),
      });
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "P46T",
        rarity: "rare",
        points: 75,
        firstOfType: true,
        createdAt: t(4),
      });
      await insertCatch({
        icao24: CESSNA,
        typecode: "C172",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(1),
        deviceId: dev2,
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });
      const r = await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      expect(r.flagMoves.map((m) => [m.catchId, m.to])).toEqual(
        expect.arrayContaining([
          [earlier, true],
          [meridian, false],
        ]),
      );
      expect(await row(earlier)).toMatchObject({ points: 75, firstOfType: true });
      expect(await row(meridian)).toMatchObject({ points: 50, firstOfType: false });
    });

    it("groups other hexes by their RE-DERIVED type, so the decision and the write agree", async () => {
      // Z (another hex) is stored PA46, unflagged, but its registry row now
      // says C172 (an edit the default rescore never revisited).
      const z = await insertCatch({
        icao24: OTHER_PA46,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(3),
      });
      await db.update(registry).set({ typecode: "C172" }).where(eq(registry.icao24, OTHER_PA46));
      // dev's only flagged PA46 is the Meridian; the correction moves it away.
      await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });

      const r = await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      // Z is not a PA46 any more, so it is not "first of PA46" written as C172.
      expect(r.flagMoves).toEqual([]);
      expect(r.outOfScopeTypeChanges).toEqual([]);
      expect(await row(z)).toMatchObject({ typecode: "PA46", firstOfType: false, points: 10 });
    });

    it("an out-of-scope catch whose flag moves is written with its re-derived type, and reported", async () => {
      // The floor comes from dev2 (t0); Z (t1) is dev's earliest real C172.
      await insertCatch({
        icao24: CESSNA,
        typecode: "C172",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(0),
        deviceId: dev2,
      });
      const z = await insertCatch({
        icao24: OTHER_PA46,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(1),
      });
      await db.update(registry).set({ typecode: "C172" }).where(eq(registry.icao24, OTHER_PA46));
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      await correctEntry(db, MERIDIAN, { typecode: "C172" });

      const dry = await rescoreCatches(db, {
        icao24s: [MERIDIAN],
        refreezeFirstOfType: true,
        dryRun: true,
      });
      expect(dry.outOfScopeTypeChanges).toEqual([
        { catchId: z, icao24: OTHER_PA46, from: "PA46", to: "C172" },
      ]);
      expect(formatReport(dry, { icao24s: [MERIDIAN], refreezeFirstOfType: true })).toContain(
        "out-of-scope type changes: 1 catch(es)",
      );
      await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      expect(await row(z)).toMatchObject({ typecode: "C172", firstOfType: true, points: 15 });
      expect(await row(meridian)).toMatchObject({
        typecode: "C172",
        firstOfType: false,
        points: 10,
      });
    });

    it("still finds the pairs after a plain rescore wrote the type, and a rerun changes nothing", async () => {
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      const realPA46 = await insertCatch({
        icao24: OTHER_PA46,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(3),
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });
      await rescoreCatches(db, { icao24s: [MERIDIAN] }); // wrote P46T, flags untouched
      // A catch uploaded between the correction and the refreeze (as P46T).
      const later = await insertCatch({
        icao24: MERIDIAN,
        typecode: "P46T",
        rarity: "rare",
        points: 75,
        firstOfType: true,
        createdAt: t(4),
      });

      const first = await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      // The P46T pair is found from the stored types and put right.
      expect(first.flagMoves.map((m) => [m.catchId, m.to])).toEqual([[later, false]]);
      expect(await row(meridian)).toMatchObject({ points: 75, firstOfType: true });
      expect(await row(later)).toMatchObject({ points: 50, firstOfType: false });
      // The OLD type (PA46) is no longer on any in-scope row, so that pair is
      // out of reach: run the refreeze in the same pass as the correction.
      expect(await row(realPA46)).toMatchObject({ points: 10, firstOfType: false });

      const second = await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      expect(second.flagMoves).toEqual([]);
      expect(second.written).toBe(0);
    });

    it("exactly one flagged: leaves it, and other devices and types are untouched", async () => {
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      const cessna = await insertCatch({
        icao24: CESSNA,
        typecode: "C172",
        rarity: "common",
        points: 10,
        createdAt: t(3),
      });
      // dev2 holds unflagged PA46 and P46T catches; it caught no Meridian.
      const dev2PA46 = await insertCatch({
        icao24: OTHER_PA46,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(4),
        deviceId: dev2,
      });
      const dev2P46T = await insertCatch({
        icao24: OTHER_P46T,
        typecode: "P46T",
        rarity: "rare",
        points: 50,
        createdAt: t(4),
        deviceId: dev2,
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });

      const report = await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      expect(report.flagMoves).toEqual([]);
      expect(await row(meridian)).toMatchObject({
        typecode: "P46T",
        points: 75,
        firstOfType: true,
      });
      expect(await row(cessna)).toMatchObject({ points: 10, firstOfType: false });
      expect(await row(dev2PA46)).toMatchObject({ points: 10, firstOfType: false });
      expect(await row(dev2P46T)).toMatchObject({ points: 50, firstOfType: false });
    });

    it("a catch whose type became null loses its flag", async () => {
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      await correctEntry(db, MERIDIAN, { typecode: null });
      const report = await rescoreCatches(db, { icao24s: [MERIDIAN], refreezeFirstOfType: true });
      expect(report.flagMoves).toEqual([
        expect.objectContaining({ catchId: meridian, to: false, typecode: null, pointsDelta: -5 }),
      ]);
      expect(await row(meridian)).toMatchObject({ typecode: null, points: 10, firstOfType: false });
    });

    it("the default rescore and --all never recompute a flag", async () => {
      const meridian = await insertCatch({
        icao24: MERIDIAN,
        typecode: "PA46",
        rarity: "common",
        points: 15,
        firstOfType: true,
        createdAt: t(2),
      });
      const realPA46 = await insertCatch({
        icao24: OTHER_PA46,
        typecode: "PA46",
        rarity: "common",
        points: 10,
        createdAt: t(3),
      });
      await correctEntry(db, MERIDIAN, { typecode: "P46T" });
      for (const opts of [{ all: true }, { icao24s: [MERIDIAN] }]) {
        const r = await rescoreCatches(db, opts);
        expect(r.flagMoves).toEqual([]);
      }
      expect(await row(meridian)).toMatchObject({ points: 75, firstOfType: true });
      expect(await row(realPA46)).toMatchObject({ points: 10, firstOfType: false });
    });
  });

  it("v14→v15 is a zero-delta with an empty registry_history", async () => {
    expect(CURRENT_SCORING_VERSION).toBe(16);
    const specs = [
      { icao24: MERIDIAN, typecode: "PA46", rarity: "common", points: 15, firstOfType: true },
      { icao24: JET, typecode: "P46T", rarity: "rare", points: 50, firstOfType: false },
      { icao24: HMO, typecode: "B06", rarity: "uncommon", points: 20, firstOfType: false },
      { icao24: "ffffff", typecode: null, rarity: null, points: 10, firstOfType: false },
    ];
    for (const [i, s] of specs.entries()) {
      await insertCatch({ ...s, createdAt: t(i + 1), scoringVersion: 14 });
    }
    const dry = await rescoreCatches(db, { all: true, dryRun: true });
    expect(dry.scanned).toBe(4);
    expect(dry.changed).toBe(0);
    expect(dry.pointsAfter - dry.pointsBefore).toBe(0);
    expect(dry.written).toBe(4); // version restamps only
    const applied = await rescoreCatches(db, { all: true });
    expect(applied.changed).toBe(0);
    const rows = await db.select().from(catches);
    expect(rows.every((r) => r.scoringVersion === CURRENT_SCORING_VERSION)).toBe(true);
    expect(rows.map((r) => r.points).sort((a, b) => a - b)).toEqual([10, 15, 20, 50]);
  });

  it("parses the CLI flags", () => {
    expect(parseRescoreArgs(["--all", "--dry-run"])).toMatchObject({ all: true, dryRun: true });
    expect(
      parseRescoreArgs(
        ["--icao24", "A00001,a00002", "--icao24-file", "f", "--refreeze-first-of-type"],
        () => "# corrected\nc013c3\n\n a00005 # comment\n",
      ),
    ).toMatchObject({
      icao24s: ["a00001", "a00002", "c013c3", "a00005"],
      refreezeFirstOfType: true,
    });
    expect(parseRescoreArgs(["--icao24=a00001"]).icao24s).toEqual(["a00001"]);
    expect(() => parseRescoreArgs(["--refreeze-first-of-type"])).toThrow();
    expect(() => parseRescoreArgs(["--all", "--icao24", "a00001"])).toThrow();
    expect(() => parseRescoreArgs(["--icao24", "nothex"])).toThrow();
    expect(() => parseRescoreArgs(["--icao24"])).toThrow();
  });
});
