/**
 * The re-score's cost and its bulk resolver (src/catches/rescore.ts).
 *
 * The first production dry run of the registry import (2026-12-13) was
 * stopped after 11 minutes: the re-score sent one query per catch, and the
 * import ran through a proxied connection while its transaction held row
 * locks. These tests fail if the number of queries grows with the number of
 * catches again, and if the in-memory resolver ever disagrees with
 * `DrizzleCatchStore.resolveRarity`, the one the upload path uses.
 */

import { eq } from "drizzle-orm";
import { describe, expect, it } from "vitest";
import { LEGENDARY_AIRFRAMES } from "../src/catches/legendaryAirframes.js";
import { CURRENT_SCORING_VERSION } from "../src/catches/points.js";
import { rescoreCatches } from "../src/catches/rescore.js";
import type { Database } from "../src/db/client.js";
import { catches, devices, registry, registryHistory, typecodes } from "../src/db/schema.js";
import { DrizzleCatchStore } from "../src/identity/store.js";
import { changeEntry } from "../src/registry/entries.js";
import { applyPlan } from "../src/registry/importApply.js";
import { planCounts, planOnly, runImport } from "../src/registry/importCli.js";
import type { ImportPlan } from "../src/registry/importPlan.js";
import { reviewListJson } from "../src/registry/importReport.js";
import { seedRegistryImportFixture } from "../src/tools/seed-registry-import-fixture.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const hex = (n: number) => `a1${n.toString(16).padStart(4, "0")}`;
const day = (n: number) => new Date(Date.parse("2026-07-01T00:00:00Z") + n * 86_400_000);

/**
 * `planes` planes stored as PA46 (common), one catch each, shared by two
 * devices; every plane is then corrected to P46T (rare) without a re-score.
 */
async function seed(planes: number, onQuery?: (sql: string) => void): Promise<Database> {
  const db = await makeTestDb({ onQuery: onQuery ? (q) => onQuery(q) : undefined });
  await db.insert(typecodes).values([
    { typecode: "PA46", manufacturer: "Piper", model: "PA-46", type: "ga", rarity: "common" },
    { typecode: "P46T", manufacturer: "Piper", model: "Meridian", type: "ga", rarity: "rare" },
  ]);
  const devs = await db
    .insert(devices)
    .values([{ tokenHash: "bulk-1" }, { tokenHash: "bulk-2" }])
    .returning({ id: devices.id });
  const ids = Array.from({ length: planes }, (_, i) => hex(i));
  await db
    .insert(registry)
    .values(ids.map((icao24) => ({ icao24, typecode: "PA46", source: "faa" })));
  await db.insert(catches).values(
    ids.map((icao24, i) => ({
      catchUuid: `00000000-0000-4000-9000-${String(i).padStart(12, "0")}`,
      deviceId: devs[i % 2].id,
      icao24,
      typecode: "PA46",
      rarity: "common",
      points: 10,
      scoringVersion: CURRENT_SCORING_VERSION,
      firstOfType: i < 2,
      caughtAt: day(i),
      createdAt: day(i),
      observerLat: 37.8,
      observerLon: -122.3,
    })),
  );
  await db.update(registry).set({ typecode: "P46T" });
  return db;
}

describe("re-score cost", () => {
  for (const mode of ["dry run", "apply"] as const) {
    it(`a targeted re-score with the refreeze sends the same number of queries for 4 planes as for 400 (${mode})`, async () => {
      const count = async (planes: number) => {
        let n = 0;
        let counting = false;
        const db = await seed(planes, () => {
          if (counting) n += 1;
        });
        counting = true;
        const report = await rescoreCatches(db, {
          icao24s: Array.from({ length: planes }, (_, i) => hex(i)),
          refreezeFirstOfType: true,
          dryRun: mode === "dry run",
        });
        counting = false;
        expect(report.changed).toBe(planes);
        return n;
      };
      const small = await count(4);
      const large = await count(400);
      expect(large).toBe(small);
      expect(small).toBeLessThanOrEqual(12);
    });
  }

  it("the default and `all` modes do not query per catch either", async () => {
    for (const opts of [{ all: true }, {}] as const) {
      const count = async (planes: number) => {
        let n = 0;
        let counting = false;
        const db = await seed(planes, () => {
          if (counting) n += 1;
        });
        // Make every row stale so the default mode has work.
        await db.update(catches).set({ scoringVersion: CURRENT_SCORING_VERSION - 1 });
        counting = true;
        const report = await rescoreCatches(db, opts);
        counting = false;
        expect(report.written).toBe(planes);
        return n;
      };
      expect(await count(400)).toBe(await count(4));
    }
  });

  it("writes every row of a large apply (more than one batch)", async () => {
    const db = await seed(1203);
    const report = await rescoreCatches(db, { all: true });
    expect(report.written).toBe(1203);
    const rows = await db.select().from(catches);
    expect(rows.every((r) => r.typecode === "P46T" && r.rarity === "rare")).toBe(true);
    // The flags were read, never written, outside the refreeze.
    expect(rows.filter((r) => r.firstOfType).length).toBe(2);
    const again = await rescoreCatches(db, { all: true, dryRun: true });
    expect(again.changed).toBe(0);
    expect(again.written).toBe(0);
  });
});

describe("the bulk resolver agrees with resolveRarity", () => {
  it.each(["all", "targeted with the refreeze"] as const)(
    "for a current row, an ended entry, a missing row, an unknown typecode and a Legendary airframe (%s)",
    async (mode) => {
      const db = await seed(3);
      const legendary = [...LEGENDARY_AIRFRAMES][0];
      const [{ id: dev }] = await db
        .insert(devices)
        .values({ tokenHash: "bulk-3" })
        .returning({ id: devices.id });
      await db.insert(registry).values([
        { icao24: "c0ffee", typecode: "ZZZZ", source: "tar1090" }, // not in `typecodes`
        { icao24: "c0ffe0", typecode: null, source: "tar1090" },
        { icao24: legendary, typecode: "PA46", source: "faa" },
      ]);
      // hex(0) became another aircraft on day 10: a catch before resolves to
      // the ended entry (P46T), a catch after to the new one (PA46).
      await changeEntry(db, hex(0), { typecode: "PA46", source: "faa" }, day(10));
      const cases: [string, Date][] = [
        [hex(0), day(5)],
        [hex(0), day(20)],
        [hex(1), day(5)],
        ["c0ffee", day(5)],
        ["c0ffe0", day(5)],
        ["dead01", day(5)], // not in the registry at all
        [legendary, day(5)],
      ];
      await db.insert(catches).values(
        cases.map(([icao24, caughtAt], i) => ({
          catchUuid: `00000000-0000-4000-a000-${String(i).padStart(12, "0")}`,
          deviceId: dev,
          icao24,
          typecode: "XXXX",
          rarity: "epic",
          points: 1,
          scoringVersion: 1,
          caughtAt,
          createdAt: day(30 + i),
          observerLat: 0,
          observerLon: 0,
        })),
      );
      await rescoreCatches(
        db,
        mode === "all"
          ? { all: true }
          : { icao24s: cases.map(([icao24]) => icao24), refreezeFirstOfType: true },
      );
      const store = new DrizzleCatchStore(db);
      const rows = (await db.select().from(catches)).filter((r) => r.deviceId === dev);
      expect(rows.length).toBe(cases.length);
      for (const r of rows) {
        const want = await store.scoreCatch(r.icao24, {
          firstOfType: r.firstOfType,
          caughtAt: r.caughtAt,
          pressSize: r.pressSize,
          notable: r.notableKind !== null,
          callsign: r.callsign,
        });
        expect([r.icao24, r.typecode, r.rarity, r.points]).toEqual([
          r.icao24,
          want.typecode,
          want.rarity,
          want.points,
        ]);
      }
      // The two catches of hex(0) landed on different entries.
      const zero = rows
        .filter((r) => r.icao24 === hex(0))
        .sort((a, b) => +a.caughtAt - +b.caughtAt);
      expect(zero.map((r) => r.typecode)).toEqual(["P46T", "PA46"]);
    },
  );
});

describe("the import keeps report-only work out of the points transaction", () => {
  it("ends the points transaction before measuring review lines, on a dry run too, and times each stage", async () => {
    const { readFaaPlanes, readTar1090Planes } = await import("../src/registry/importInput.js");
    const { loadTypecodeMap } = await import("../src/ingest/typecodeMap.js");
    const { join } = await import("node:path");
    const fixtures = join(__dirname, "fixtures/registry-import");
    const statements: string[] = [];
    const db = await makeTestDb({ onQuery: (q) => statements.push(q) });
    await seedRegistryImportFixture(db);
    const faa = await readFaaPlanes(fixtures, loadTypecodeMap(), 1);
    const tar = await readTar1090Planes(join(fixtures, "aircraft.csv"), 1);
    const messages: string[] = [];
    statements.length = 0;
    const { result, plan } = await runImport(db, {
      faa: faa.planes,
      tar: tar.planes,
      now: new Date("2026-12-13T12:00:00Z"),
      allowLarge: true,
      dryRun: true,
      onProgress: (m) => {
        messages.push(m);
        statements.push(`-- ${m}`);
      },
    });
    expect(result.reviewEffectsMeasured).toBeGreaterThan(0);
    const ended = messages.findIndex((m) => m.startsWith("points transaction ended"));
    const measuring = messages.findIndex((m) => m.startsWith("measuring"));
    expect(ended).toBeGreaterThan(-1);
    expect(measuring).toBeGreaterThan(ended);
    // No registry row is locked after the points transaction ended, except
    // inside the measurement's savepoints, which lock nothing FOR UPDATE.
    const after = statements.slice(statements.indexOf(`-- ${messages[ended]}`));
    expect(after.some((q) => /for update/i.test(q))).toBe(false);
    expect(result.timings.pointsTx).toBeGreaterThanOrEqual(0);
    expect(messages.some((m) => /^re-scoring the catches of \d+ planes$/.test(m))).toBe(true);

    // Plan only: reads, counts, opens no transaction and writes nothing.
    statements.length = 0;
    const counted = planCounts(
      await planOnly(db, {
        faa: faa.planes,
        tar: tar.planes,
        now: new Date("2026-12-13T12:00:00Z"),
      }),
    );
    expect(counted).toContain("PLAN ONLY");
    // The whole review list, however long, with each line ready for the decisions file.
    const full = await planOnly(db, {
      faa: faa.planes,
      tar: tar.planes,
      now: new Date("2026-12-13T12:00:00Z"),
    });
    const listed = JSON.parse(reviewListJson(full, "2026-12-13"));
    expect(listed).toHaveLength(full.review.length);
    expect(listed.find((l: { icao24: string }) => l.icao24 === "c013c3")).toMatchObject({
      rule: "4b",
      ours: { registration: "C-FHMO", typecode: "B06" },
      theirs: { source: "tar1090", typecode: "BCS3" },
      catches: 2,
      decision: { answer: "keep_ours", reason: "", by: "", at: "2026-12-13" },
    });
    expect(counted).toMatch(/Points transaction[^\n]*\n\s+\d+\s+update, caught, type changes/);
    expect(statements.every((q) => /^\s*select/i.test(q))).toBe(true);
    expect(plan.actions.length).toBeGreaterThan(0);
  });

  it("a dry run measures a review line from the type this run writes for that plane, as the real run does", async () => {
    // a0000a is a 3f line (FAA says P46T, tar1090 PA46). Stored as C172, the
    // run also corrects it to P46T, so "theirs" must be measured from P46T.
    const { readFaaPlanes, readTar1090Planes } = await import("../src/registry/importInput.js");
    const { loadTypecodeMap } = await import("../src/ingest/typecodeMap.js");
    const { join } = await import("node:path");
    const fixtures = join(__dirname, "fixtures/registry-import");
    const faa = await readFaaPlanes(fixtures, loadTypecodeMap(), 1);
    const tar = await readTar1090Planes(join(fixtures, "aircraft.csv"), 1);
    const effects = async (dryRun: boolean) => {
      const db = await makeTestDb();
      await seedRegistryImportFixture(db);
      await db.update(registry).set({ typecode: "C172" }).where(eq(registry.icao24, "a0000a"));
      await rescoreCatches(db, { icao24s: ["a0000a"], refreezeFirstOfType: true });
      const before = await db.select().from(catches).orderBy(catches.catchUuid);
      const { result, plan } = await runImport(db, {
        faa: faa.planes,
        tar: tar.planes,
        now: new Date("2026-12-13T12:00:00Z"),
        allowLarge: true,
        dryRun,
      });
      expect(plan.actions.find((a) => a.icao24 === "a0000a")).toMatchObject({
        kind: "correction",
        fields: { typecode: "P46T" },
      });
      if (dryRun)
        expect(await db.select().from(catches).orderBy(catches.catchUuid)).toEqual(before);
      return result.reviewEffects.get("a0000a");
    };
    const dry = await effects(true);
    expect(dry).toBeDefined();
    expect(dry?.pointsDelta).not.toBe(0);
    expect(dry).toEqual(await effects(false));
  });

  it("writes N registration changes with the same number of queries as 3, and each as changeEntry would", async () => {
    const nonUs = (n: number) => `40${n.toString(16).padStart(4, "0")}`;
    const run = async (planes: number, dryRun: boolean, future?: string) => {
      let n = 0;
      let counting = false;
      const db = await makeTestDb({
        onQuery: () => {
          if (counting) n += 1;
        },
      });
      const ids = Array.from({ length: planes }, (_, i) => nonUs(i));
      await db.insert(registry).values(
        ids.map((icao24, i) => ({
          icao24,
          registration: `G-OLD${i}`,
          typecode: "C172",
          source: "tar1090",
          // One row "already changed later": the batch must leave it alone.
          validFrom: icao24 === future ? new Date(Date.now() + 86_400_000) : null,
        })),
      );
      const tar = new Map(
        ids.map((icao24, i) => [
          icao24,
          { icao24, registration: `G-NEW${i}`, typecode: "P28A", military: false },
        ]),
      );
      counting = true;
      const out = await runImport(db, { faa: new Map(), tar, allowLarge: true, dryRun });
      counting = false;
      return { db, n, ...out };
    };
    expect((await run(300, true)).n).toBe((await run(3, true)).n);

    const { db, result } = await run(600, false, nonUs(7));
    expect(result.written.change).toBe(599);
    expect(result.skipped).toEqual([
      {
        icao24: nonUs(7),
        why: "change refused: it would overlap an entry that already starts or ends later",
      },
    ]);
    const at = result.changesAt as Date;
    const now = await db
      .select()
      .from(registry)
      .where(eq(registry.icao24, nonUs(5)));
    expect(now[0]).toMatchObject({ registration: "G-NEW5", typecode: "P28A", validFrom: at });
    const ended = await db
      .select()
      .from(registryHistory)
      .where(eq(registryHistory.icao24, nonUs(5)));
    expect(ended).toHaveLength(1);
    expect(ended[0]).toMatchObject({
      registration: "G-OLD5",
      typecode: "C172",
      validFrom: null,
      validTo: at,
      endedReason: "import 4a: new registration",
    });
    expect(await db.select().from(registryHistory)).toHaveLength(599);
    const untouched = await db
      .select()
      .from(registry)
      .where(eq(registry.icao24, nonUs(7)));
    expect(untouched[0].registration).toBe("G-OLD7");
    // The change log lets undo put every row back.
    const { undoRun } = await import("../src/registry/undo.js");
    await undoRun(db, result.runId, {});
    expect(await db.select().from(registryHistory)).toHaveLength(0);
    const back = await db
      .select()
      .from(registry)
      .where(eq(registry.icao24, nonUs(5)));
    expect(back[0]).toMatchObject({ registration: "G-OLD5", typecode: "C172", validFrom: null });
  });

  it("a refused real run opens no transaction and reports zero timings", async () => {
    const db = await makeTestDb();
    const plan = { actions: [], review: [], counts: {}, inputs: {} } as unknown as ImportPlan;
    const result = await applyPlan(db, plan, { runId: "t", limits: { maxCaught: 0, maxRows: -1 } });
    expect(result.refused).toBe(true);
    expect(result.timings).toEqual({ noPoints: 0, pointsTx: 0, reviewEffects: 0 });
  });
});
