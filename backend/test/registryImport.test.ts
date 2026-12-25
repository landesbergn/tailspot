/**
 * The registry import applier and the whole run (src/registry/importApply.ts,
 * importCli.ts `runImport`, undo.ts) against PGlite: corrections re-score up
 * and down with first-of-type moves, changes move no points, the dry run is
 * exact, the brake, the change log, idempotence, undo, C-FHMO end to end,
 * the download guards and the ingest:faa refusal.
 */

import { appendFileSync, copyFileSync, mkdtempSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { eq, sql } from "drizzle-orm";
import { beforeEach, describe, expect, it } from "vitest";
import { CURRENT_SCORING_VERSION } from "../src/catches/points.js";
import { rescoreCatches } from "../src/catches/rescore.js";
import type { Database } from "../src/db/client.js";
import {
  catches,
  registry,
  registryChangeLog,
  registryHistory,
  registryReviewRuns,
  typecodes,
} from "../src/db/schema.js";
import { DrizzleCatchStore } from "../src/identity/store.js";
import { refuseNonEmptyRegistry } from "../src/ingest/faa.js";
import { loadTypecodeMap } from "../src/ingest/typecodeMap.js";
import { correctEntry } from "../src/registry/entries.js";
import { applyPlan } from "../src/registry/importApply.js";
import { runImport } from "../src/registry/importCli.js";
import {
  loadDriftCoverage,
  readFaaPlanes,
  readTar1090Planes,
} from "../src/registry/importInput.js";
import { type FaaPlane, type TarPlane, planImport } from "../src/registry/importPlan.js";
import { NEEDS_REVIEW_MARKER } from "../src/registry/importReport.js";
import { parseReviewDecisions } from "../src/registry/reviewDecisions.js";
import type { ReviewRunBody } from "../src/registry/reviewRunTypes.js";
import { undoRun } from "../src/registry/undo.js";
import { seedRegistryImportFixture } from "../src/tools/seed-registry-import-fixture.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const FIXTURES = join(__dirname, "fixtures/registry-import");
const DATA = join(__dirname, "../data");
const NOW = new Date("2026-12-13T12:00:00Z");

async function fixtureSources() {
  const faa = await readFaaPlanes(FIXTURES, loadTypecodeMap(), 1);
  const tar = await readTar1090Planes(join(FIXTURES, "aircraft.csv"), 1);
  return { faa: faa.planes, tar: tar.planes };
}

const coverage = () =>
  loadDriftCoverage(
    join(DATA, "registry-drift-accepted.json"),
    join(DATA, "registry-drift-baseline.json"),
  );

async function snapshot(db: Database) {
  const reg = await db.select().from(registry).orderBy(registry.icao24);
  const cat = await db.select().from(catches).orderBy(catches.catchUuid);
  const hist = await db.select().from(registryHistory);
  const log = await db.select().from(registryChangeLog);
  return {
    reg: reg.map(({ updatedAt, ...r }) => r),
    cat: cat.map((c) => ({ ...c })),
    hist: hist.length,
    log: log.length,
  };
}

const catchOf = async (db: Database, icao24: string, at: string) =>
  (await db.select().from(catches).where(eq(catches.icao24, icao24))).find(
    (c) => c.caughtAt.toISOString() === new Date(at).toISOString(),
  );

describe("registry import against the fixture", () => {
  let db: Database;
  let dev1: string;
  let sources: { faa: Map<string, FaaPlane>; tar: Map<string, TarPlane> };

  beforeEach(async () => {
    db = await makeTestDb();
    ({ dev1 } = await seedRegistryImportFixture(db));
    sources = await fixtureSources();
  });

  const run = (extra: Partial<Parameters<typeof runImport>[1]> = {}) =>
    runImport(db, {
      ...sources,
      driftCovered: coverage(),
      now: NOW,
      allowLarge: true,
      ...extra,
    });

  it("plans the fixture the way the rules say", async () => {
    const { plan } = await run({ dryRun: true });
    const byHex = new Map(plan.actions.map((a) => [a.icao24, a]));
    expect(byHex.get("ac733a")).toMatchObject({ kind: "correction", fields: { typecode: "P46T" } });
    expect(byHex.get("a01820")).toMatchObject({ kind: "correction", fields: { typecode: "B38M" } });
    expect(byHex.get("a00005")).toMatchObject({ kind: "change", rules: ["3b"] });
    expect(byHex.get("a00006")).toMatchObject({ kind: "insert" });
    expect(byHex.get("a00007")).toMatchObject({ kind: "fill", fields: { typecode: "C172" } });
    expect(byHex.get("400001")).toMatchObject({ kind: "change", rules: ["4a"] });
    expect(byHex.get("400002")).toMatchObject({ kind: "insert" });
    expect(byHex.has("c013c3")).toBe(false);
    expect(plan.review.map((l) => [l.icao24, l.rule]).sort()).toEqual([
      ["400001", "4a"],
      ["a0000a", "3f"],
      ["c013c3", "4b"],
    ]);
    expect(plan.counts["3f-covered"]).toBe(1); // a00008, 182S, in the accepted file
  });

  it("a correction re-scores past catches up and moves first-of-type; a change moves nothing", async () => {
    const before = await catchOf(db, "ac733a", "2026-11-27T20:00:00Z");
    expect(before).toMatchObject({ typecode: "PA46", rarity: "common", firstOfType: true });
    const { result } = await run();
    expect(result.dryRun).toBe(false);
    const after = await catchOf(db, "ac733a", "2026-11-27T20:00:00Z");
    expect(after).toMatchObject({ typecode: "P46T", rarity: "uncommon", firstOfType: true });
    expect(after?.points).toBeGreaterThan(before?.points ?? 0);
    // The MAX: same tier, re-typed.
    expect(await catchOf(db, "a01820", "2026-12-07T15:00:00Z")).toMatchObject({ typecode: "B38M" });
    // The change (400001, dated NOW) left its earlier catch alone.
    expect(await catchOf(db, "400001", "2026-10-01T12:00:00Z")).toMatchObject({ typecode: "C172" });
    const all = await rescoreCatches(db, { all: true, dryRun: true });
    expect(all.changed).toBe(0);
    // A catch made after the change scores as the new aircraft.
    const fresh = await new DrizzleCatchStore(db).scoreCatch("400001", {
      caughtAt: new Date(Date.now() + 86_400_000),
    });
    expect(fresh.typecode).toBe("P28A");
    expect(result.rescoredPlanes.sort()).toEqual(["a01820", "ac733a"]);
  });

  it("the old type gets its flag back in the same pass: one flag on each type", async () => {
    // dev1's flagged "PA46" is N901DM (really a P46T); dev1 also holds a
    // later real PA46, unflagged because N901DM was counted as the first.
    await db.insert(registry).values({ icao24: "a0000b", registration: "N11TS", typecode: "PA46" });
    await db.insert(catches).values({
      catchUuid: "00000000-0000-4000-8000-000000000999",
      deviceId: dev1,
      icao24: "a0000b",
      typecode: "PA46",
      rarity: "common",
      points: 10,
      scoringVersion: CURRENT_SCORING_VERSION,
      firstOfType: false,
      caughtAt: new Date("2026-12-10T12:00:00Z"),
      createdAt: new Date("2026-12-10T12:01:00Z"),
      observerLat: 37.8,
      observerLon: -122.3,
    });
    const { result } = await run();
    expect(await catchOf(db, "ac733a", "2026-11-27T20:00:00Z")).toMatchObject({
      typecode: "P46T",
      firstOfType: true,
    });
    expect(await catchOf(db, "a0000b", "2026-12-10T12:00:00Z")).toMatchObject({
      typecode: "PA46",
      firstOfType: true,
    });
    expect(result.rescore?.flagMoves).toEqual(
      expect.arrayContaining([expect.objectContaining({ icao24: "a0000b", to: true })]),
    );
    const mine = await db.select().from(catches).where(eq(catches.deviceId, dev1));
    const flags = mine.filter(
      (c) => c.firstOfType && (c.typecode === "PA46" || c.typecode === "P46T"),
    );
    expect(flags.map((c) => c.typecode).sort()).toEqual(["P46T", "PA46"]);
  });

  it("a correction down clears and grants first-of-type flags correctly", async () => {
    // dev1 already has a real PA46 flagged first (a fresh hex), and the
    // registry's N901DM is stored as an uncommon P46T: the FAA's PA46 moves it down.
    await db
      .update(registry)
      .set({ typecode: "P46T", modelRaw: "PA46-350P" })
      .where(eq(registry.icao24, "ac733a"));
    await rescoreCatches(db, { icao24s: ["ac733a"] });
    const mine = { ...sources.faa.get("ac733a") } as FaaPlane;
    mine.typecode = "PA46";
    mine.typecodeWithoutSerial = "PA46";
    mine.modelRaw = "PA46-350P";
    sources.faa.set("ac733a", mine);
    const before = await catchOf(db, "ac733a", "2026-11-27T20:00:00Z");
    expect(before).toMatchObject({ typecode: "P46T", rarity: "uncommon" });
    const { result } = await run();
    const after = await catchOf(db, "ac733a", "2026-11-27T20:00:00Z");
    expect(after).toMatchObject({ typecode: "PA46", rarity: "common", firstOfType: true });
    expect(after?.points).toBeLessThan(before?.points ?? 0);
    expect(result.rescore?.transitions).toEqual(
      expect.arrayContaining([expect.objectContaining({ from: "uncommon", to: "common" })]),
    );
  });

  it("the dry run writes nothing and reports exactly what the apply then does", async () => {
    const start = await snapshot(db);
    const dry = await run({ dryRun: true });
    expect(await snapshot(db)).toEqual(start);
    const real = await run();
    expect(real.result.written).toEqual(dry.result.written);
    expect(real.result.rescore?.pointsBefore).toBe(dry.result.rescore?.pointsBefore);
    expect(real.result.rescore?.pointsAfter).toBe(dry.result.rescore?.pointsAfter);
    expect(real.result.rescore?.transitions).toEqual(dry.result.rescore?.transitions);
    expect(real.result.rescore?.flagMoves.length).toBe(dry.result.rescore?.flagMoves.length);
    expect([...real.result.reviewEffects]).toEqual([...dry.result.reviewEffects]);
    expect(dry.report).toContain("dry run, nothing written");
  });

  it("the brake refuses a large run, writes nothing, and --allow-large lets it through", async () => {
    const start = await snapshot(db);
    const refused = await run({ allowLarge: false, limits: { maxCaught: 1, maxRows: 2000 } });
    expect(refused.result.refused).toBe(true);
    expect(refused.result.brake.reasons[0]).toMatch(/caught planes/);
    expect(await snapshot(db)).toEqual(start);
    expect(refused.report).toContain("REFUSED by the brake");
    const rows = await run({ allowLarge: false, limits: { maxCaught: 25, maxRows: 3 } });
    expect(rows.result.refused).toBe(true);
    expect(rows.result.brake.reasons[0]).toMatch(/registry rows/);
    const dry = await run({
      dryRun: true,
      allowLarge: false,
      limits: { maxCaught: 1, maxRows: 2000 },
    });
    expect(dry.result.refused).toBe(true);
    expect(dry.result.rescore).not.toBeNull(); // the effect is still computed
    const ok = await run({ allowLarge: true, limits: { maxCaught: 1, maxRows: 3 } });
    expect(ok.result.refused).toBe(false);
    expect(ok.result.logLines).toBeGreaterThan(3);
  });

  it("logs one change-log line per written row, with before and after", async () => {
    const { result, plan } = await run();
    const log = await db
      .select()
      .from(registryChangeLog)
      .where(eq(registryChangeLog.runId, result.runId));
    expect(log).toHaveLength(plan.actions.length);
    const byHex = new Map(log.map((l) => [l.icao24, l]));
    expect(byHex.get("ac733a")).toMatchObject({
      kind: "correction",
      before: expect.objectContaining({ typecode: "PA46", serial: null }),
      after: expect.objectContaining({ typecode: "P46T", serial: "4697051" }),
    });
    expect(byHex.get("a00006")).toMatchObject({ kind: "insert", before: null });
    const change = byHex.get("a00005");
    expect(change).toMatchObject({ kind: "change", rule: "3b" });
    const hist = await db
      .select()
      .from(registryHistory)
      .where(eq(registryHistory.icao24, "a00005"));
    expect(hist).toHaveLength(1);
    expect((change?.after as { historyId: string }).historyId).toBe(hist[0].id);
  });

  it("a second run right after is a no-op", async () => {
    await run();
    const start = await snapshot(db);
    const again = await run();
    expect(again.plan.actions).toEqual([]);
    expect(again.result.logLines).toBe(0);
    expect(again.result.rescore).toBeNull();
    const { log, ...rest } = await snapshot(db);
    const { log: _l, ...restStart } = start;
    expect(rest).toEqual(restStart);
  });

  it("C-FHMO: a review line first; answered as a back-dated change it re-types only the May catch", async () => {
    const first = await run();
    expect(first.plan.review.find((l) => l.icao24 === "c013c3")).toMatchObject({ rule: "4b" });
    expect(first.report).toContain("c013c3");
    expect(first.result.reviewEffects.get("c013c3")).toBeDefined();
    const decisions = parseReviewDecisions(
      JSON.stringify({
        c013c3: {
          ours: { registration: "C-FHMO", typecode: "B06" },
          theirs: { source: "tar1090", registration: "C-FHMO", typecode: "BCS3" },
          answer: "take_theirs_as_change",
          changeDate: "2026-05-01T00:00:00Z",
          reason: "Caught flying as ACA573; the mark moved to an Air Canada A220",
          by: "test",
          at: "2026-12-14",
        },
      }),
    );
    const second = await run({ decisions });
    expect(second.plan.decisions[0].state).toBe("applied");
    expect(second.plan.review.find((l) => l.icao24 === "c013c3")).toBeUndefined();
    expect(await catchOf(db, "c013c3", "2026-03-01T18:00:00Z")).toMatchObject({ typecode: "B06" });
    expect(await catchOf(db, "c013c3", "2026-05-24T17:30:00Z")).toMatchObject({
      typecode: "BCS3",
      rarity: "uncommon",
    });
    const third = await run({ decisions });
    expect(third.plan.actions).toEqual([]);
    expect(third.plan.decisions[0].state).toBe("quiet");
  });

  it("prints a report with the review list and the marker the workflow greps for", async () => {
    const { report, plan } = await run({ dryRun: true });
    expect(plan.review.length).toBeGreaterThan(0);
    expect(report).toContain("## Review list");
    expect(report).toContain('"c013c3": {"ours"');
    expect(NEEDS_REVIEW_MARKER).toBe("NEEDS_REVIEW");
  });

  it("the report lists each plane whose catches change tier, largest loss first", async () => {
    // Make one plane lose a tier too: a01820 stored as an epic type it never was.
    await db.insert(typecodes).values({
      typecode: "A388",
      manufacturer: "Airbus",
      model: "A380",
      type: "wide",
      rarity: "epic",
    });
    await db.update(registry).set({ typecode: "A388" }).where(eq(registry.icao24, "a01820"));
    await rescoreCatches(db, { icao24s: ["a01820"], refreezeFirstOfType: true });
    const { result, report } = await run({ dryRun: true });
    const moves = result.rescore?.tierMoves ?? [];
    expect(moves[0]).toMatchObject({
      icao24: "a01820",
      typecodeFrom: "A388",
      typecodeTo: "B38M",
      from: "epic",
      devices: 1,
    });
    expect(moves[0].pointsDelta).toBeLessThan(0);
    expect(moves.find((m) => m.icao24 === "ac733a")).toMatchObject({
      typecodeFrom: "PA46",
      typecodeTo: "P46T",
      from: "common",
      to: "uncommon",
    });
    expect(moves.map((m) => m.pointsDelta)).toEqual(
      [...moves.map((m) => m.pointsDelta)].sort((x, y) => x - y),
    );
    expect(report).toMatch(/Planes whose catches change tier: \d+ \(1 lose points\)/);
    expect(report).toMatch(/\| a01820 \| N\S+ \| A388 → B38M \| epic → /);
    // Untargeted runs do not collect them.
    expect((await rescoreCatches(db, { all: true, dryRun: true })).tierMoves).toEqual([]);
  });

  it("undo puts a run back: fields, inserts, changes, and the points", async () => {
    const start = await snapshot(db);
    const { result } = await run();
    const dry = await undoRun(db, result.runId, { dryRun: true });
    expect(dry.applied).toBe(false);
    expect(dry.conflicts).toEqual([]);
    // Both parts of the run are in its change log, and undo takes both back.
    expect(result.parts.noPoints).toBeGreaterThan(0);
    expect(result.parts.points).toBeGreaterThan(0);
    const undone = await undoRun(db, result.runId);
    expect(undone.applied).toBe(true);
    expect(undone.restored).toMatchObject({ deleted: 2, changes: 2 });
    const end = await snapshot(db);
    expect(end.reg).toEqual(start.reg);
    expect(end.hist).toBe(0);
    expect(end.cat.map((c) => [c.icao24, c.typecode, c.points, c.firstOfType])).toEqual(
      start.cat.map((c) => [c.icao24, c.typecode, c.points, c.firstOfType]),
    );
    await expect(undoRun(db, result.runId)).rejects.toThrow(/already been undone/);
  });

  it("splits the run: uncaught writes outside the points transaction, the rest inside", async () => {
    const { result } = await run();
    // No-points: the a00006 and 400002 inserts, the a00007 type fill (not
    // caught), the serial fills of a00008 and a0000a (caught, but a serial
    // moves no points). Points: the two caught type corrections, two changes.
    expect(result.parts).toEqual({ noPoints: 5, points: 4 });
    const log = await db.select().from(registryChangeLog);
    expect(new Set(log.map((l) => l.runId))).toEqual(new Set([result.runId]));
    expect(log).toHaveLength(result.logLines);
    // A dry run counts the no-points part without writing it.
    const fresh = await makeTestDb();
    await seedRegistryImportFixture(fresh);
    const dry = await runImport(fresh, {
      ...sources,
      driftCovered: coverage(),
      now: NOW,
      allowLarge: true,
      dryRun: true,
    });
    expect(dry.result.written).toEqual(result.written);
    expect(await fresh.select().from(registryChangeLog)).toEqual([]);
  });

  it("a plane caught between plan and apply is not corrected as uncaught; next run plans it as caught", async () => {
    const registryNow = new Map(
      (await db.select().from(registry)).map((r) => [r.icao24, r] as const),
    );
    const p = planImport({
      registry: registryNow,
      faa: sources.faa,
      tar: sources.tar,
      caught: new Map(), // planned as if nothing were caught
      now: NOW,
    });
    expect(p.actions.find((a) => a.icao24 === "a00007")).toMatchObject({ caught: false });
    await db.insert(catches).values({
      catchUuid: "00000000-0000-4000-8000-0000000000aa",
      deviceId: dev1,
      icao24: "a00007",
      typecode: null,
      points: 0,
      scoringVersion: CURRENT_SCORING_VERSION,
      firstOfType: false,
      caughtAt: new Date("2026-12-10T12:00:00Z"),
      observerLat: 37.8,
      observerLon: -122.3,
    });
    const result = await applyPlan(db, p, { runId: "race", allowLarge: true });
    expect(result.skipped.map((s) => s.icao24)).toContain("a00007");
    const row = (await db.select().from(registry).where(eq(registry.icao24, "a00007")))[0];
    expect(row.typecode).toBeNull();
    // The next run sees it caught and plans the fill (a points write).
    const next = await run({ dryRun: true });
    expect(next.plan.actions.find((a) => a.icao24 === "a00007")).toMatchObject({
      caught: true,
      fields: { typecode: "C172" },
    });
  });

  it("a change is dated at the transaction's start; a catch at or after it is re-scored", async () => {
    // Uploaded while the run was planning, after the change's date: scored
    // by the old entry (C172) on upload; the change makes it a P28A.
    await db.insert(catches).values({
      catchUuid: "00000000-0000-4000-8000-0000000000ab",
      deviceId: dev1,
      icao24: "400001",
      typecode: "C172",
      points: 0,
      scoringVersion: CURRENT_SCORING_VERSION,
      firstOfType: false,
      caughtAt: new Date(Date.now() + 3_600_000),
      observerLat: 37.8,
      observerLon: -122.3,
    });
    await rescoreCatches(db, { icao24s: ["400001"] });
    const { result } = await run();
    expect(result.changesAt).not.toBeNull();
    const hist = await db
      .select()
      .from(registryHistory)
      .where(eq(registryHistory.icao24, "400001"));
    expect(hist[0].validTo.getTime()).toBe(result.changesAt?.getTime());
    expect(result.rescoredPlanes).toContain("400001");
    const rows = await db.select().from(catches).where(eq(catches.icao24, "400001"));
    const byTime = rows.sort((a, b) => a.caughtAt.getTime() - b.caughtAt.getTime());
    expect(byTime.map((c) => c.typecode)).toEqual(["C172", "P28A"]);
  });

  it("measures each review line on its own, after the commit, and says when capped", async () => {
    const { result, report } = await run();
    expect(result.reviewEffectsTotal).toBe(2); // a0000a 3f and c013c3 4b
    for (const [hex, theirs] of [
      ["a0000a", "PA46"],
      ["c013c3", "BCS3"],
    ] as const) {
      // The same plane measured alone, by hand.
      let alone = 0;
      await db
        .transaction(async (tx) => {
          await correctEntry(tx, hex, { typecode: theirs });
          const r = await rescoreCatches(tx, {
            icao24s: [hex],
            refreezeFirstOfType: true,
            dryRun: true,
          });
          alone = r.pointsAfter - r.pointsBefore;
          throw new Error("rollback");
        })
        .catch(() => {});
      expect(result.reviewEffects.get(hex)?.pointsDelta).toBe(alone);
    }
    expect(report).not.toContain("(the cap)");
    // Measuring changed nothing.
    expect((await rescoreCatches(db, { all: true, dryRun: true })).changed).toBe(0);
    const capped = await run({ reviewEffectLimit: 1, dryRun: true });
    expect(capped.result.reviewEffectsMeasured).toBe(1);
    expect(capped.report).toContain("first 1 of 2 lines (the cap)");
  });

  it("undo refuses, and writes nothing, when a row changed after the run", async () => {
    const { result } = await run();
    await db.update(registry).set({ typecode: "C172" }).where(eq(registry.icao24, "ac733a"));
    const before = await snapshot(db);
    const r = await undoRun(db, result.runId);
    expect(r.applied).toBe(false);
    expect(r.conflicts.map((c) => c.icao24)).toEqual(["ac733a"]);
    expect(await snapshot(db)).toEqual(before);
  });

  it("a real run stores the review list, with its evidence, for the reviewer", async () => {
    const said: string[] = [];
    const decisions = parseReviewDecisions(
      JSON.stringify({
        a0000a: {
          ours: { registration: "N10TS", typecode: "C172" },
          theirs: { source: "tar1090", registration: "N10TS", typecode: "PA46" },
          answer: "keep_ours",
          reason: "an answer to a line that has since changed",
          by: "test",
          at: "2026-12-01",
        },
      }),
    );
    const { plan, result, reviewRunSaved } = await run({
      decisions,
      gitSha: "abc123",
      sources: ["the fixture"],
      onProgress: (m) => said.push(m),
    });
    expect(reviewRunSaved).toBe(true);
    expect(said).toContain(`saved the review list (${plan.review.length} lines) for the reviewer`);
    const rows = await db.select().from(registryReviewRuns);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      runId: result.runId,
      status: "applied",
      reviewLines: plan.review.length,
    });
    const body = rows[0].body as ReviewRunBody;
    expect(body).toMatchObject({
      runId: result.runId,
      status: "applied",
      at: NOW.toISOString(),
      gitSha: "abc123",
      sources: ["the fixture"],
      written: result.written,
      changesAt: result.changesAt?.toISOString(),
      rescore: { planes: 2 },
    });
    expect(body.review?.map((l) => l.icao24)).toEqual(plan.review.map((l) => l.icao24));
    const cfhmo = body.review?.find((l) => l.icao24 === "c013c3");
    expect(cfhmo).toMatchObject({
      rule: "4b",
      tiers: { ours: "uncommon", theirs: "uncommon" },
      catches: 2,
      devices: 2,
      alreadyAnswered: false,
      effect: result.reviewEffects.get("c013c3"),
      effectNote: null,
      evidence: {
        firstCaughtAt: "2026-03-01T18:00:00.000Z",
        lastCaughtAt: "2026-05-24T17:30:00.000Z",
        callsigns: ["ACA573"],
      },
    });
    expect(cfhmo?.evidence.recent.map((c) => [c.callsign, c.caughtAt, c.typecode])).toEqual([
      ["ACA573", "2026-05-24T17:30:00.000Z", "B06"],
      [null, "2026-03-01T18:00:00.000Z", "B06"],
    ]);
    expect(body.review?.find((l) => l.icao24 === "400001")).toMatchObject({
      info: true,
      effect: null,
      effectNote: "information line",
      changedAt: result.changesAt?.toISOString(),
    });
    expect(body.review?.find((l) => l.icao24 === "a0000a")?.alreadyAnswered).toBe(true);
    // No device id reaches the row.
    expect(JSON.stringify(body)).not.toContain(dev1);
    // The next run is stored beside it.
    await run();
    expect(await db.select().from(registryReviewRuns)).toHaveLength(2);
  });

  it("a dry run stores nothing", async () => {
    const said: string[] = [];
    const dry = await run({ dryRun: true, onProgress: (m) => said.push(m) });
    expect(dry.reviewRunSaved).toBe(false);
    expect(said.filter((m) => m.includes("review list"))).toEqual([]);
    expect(await db.select().from(registryReviewRuns)).toEqual([]);
    // Nor does a dry run the brake would refuse.
    await run({ dryRun: true, allowLarge: false, limits: { maxCaught: 1, maxRows: 2000 } });
    expect(await db.select().from(registryReviewRuns)).toEqual([]);
  });

  it("a real run the brake refuses is stored as refused", async () => {
    const limits = { maxCaught: 1, maxRows: 2000 };
    const refused = await run({ allowLarge: false, limits });
    expect(refused.result.refused).toBe(true);
    expect(refused.reviewRunSaved).toBe(true);
    const rows = await db.select().from(registryReviewRuns);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      runId: refused.result.runId,
      status: "refused",
      reviewLines: refused.plan.review.length,
    });
    const body = rows[0].body as ReviewRunBody;
    expect(body.brake).toMatchObject({ tripped: true, limits });
    expect(body.changesAt).toBeNull();
    expect(body.review?.find((l) => l.icao24 === "c013c3")).toMatchObject({
      effect: null,
      effectNote: "the run was refused",
    });
  });

  it("without migration 0018 a real run still applies, and says the list was not saved", async () => {
    await db.execute(sql`drop table registry_review_runs`);
    const said: string[] = [];
    const { result, reviewRunSaved } = await run({ onProgress: (m) => said.push(m) });
    expect(reviewRunSaved).toBe(false);
    expect(said).toContain("review list not saved: migration 0018 is not applied");
    expect(result.refused).toBe(false);
    expect(result.logLines).toBeGreaterThan(0);
    expect(await catchOf(db, "ac733a", "2026-11-27T20:00:00Z")).toMatchObject({ typecode: "P46T" });
  });

  it("a failed save does not fail the run, and the log line carries no error text", async () => {
    // The table is there but cannot take the row.
    await db.execute(sql`alter table registry_review_runs drop column body`);
    const said: string[] = [];
    const { result, reviewRunSaved } = await run({ onProgress: (m) => said.push(m) });
    expect(reviewRunSaved).toBe(false);
    expect(said.filter((m) => m.includes("review list"))).toEqual([
      "review list not saved: the write failed",
    ]);
    expect(result.logLines).toBeGreaterThan(0);
    expect(await catchOf(db, "ac733a", "2026-11-27T20:00:00Z")).toMatchObject({ typecode: "P46T" });
  });
});

describe("download guards and the old full overwrite", () => {
  it("a hex on two MASTER.txt rows is ambiguous: left out and counted", async () => {
    const dir = mkdtempSync(join(tmpdir(), "faa-dup-"));
    for (const f of ["ACFTREF.txt", "MASTER.txt"]) copyFileSync(join(FIXTURES, f), join(dir, f));
    appendFileSync(
      join(dir, "MASTER.txt"),
      "999XX,1                            ,2072401,AC733A    ,\n",
    );
    const faa = await readFaaPlanes(dir, loadTypecodeMap(), 1);
    expect(faa.planes.has("ac733a")).toBe(false);
    expect([...faa.ambiguous]).toEqual(["ac733a"]);
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const tar = await readTar1090Planes(join(FIXTURES, "aircraft.csv"), 1);
    const { plan, report } = await runImport(db, {
      faa: faa.planes,
      faaAmbiguous: faa.ambiguous,
      tar: tar.planes,
      now: NOW,
      allowLarge: true,
      dryRun: true,
    });
    expect(plan.actions.find((a) => a.icao24 === "ac733a")).toBeUndefined();
    expect(plan.counts["faa-duplicate"]).toBe(1);
    expect(report).toMatch(/FAA hexes on more than one row, nothing written \| 1/);
  });

  it("refuses truncated source files", async () => {
    await expect(readFaaPlanes(FIXTURES, loadTypecodeMap())).rejects.toThrow(/truncated/);
    await expect(readTar1090Planes(join(FIXTURES, "aircraft.csv"))).rejects.toThrow(/truncated/);
  });

  it("ingest:faa refuses a registry that already has rows, unless forced", async () => {
    const db = await makeTestDb();
    await expect(refuseNonEmptyRegistry(db, false)).resolves.toBeUndefined();
    await db.insert(registry).values({ icao24: "a00001", source: "faa" });
    await expect(refuseNonEmptyRegistry(db, false)).rejects.toThrow(/registry:import/);
    await expect(refuseNonEmptyRegistry(db, true)).resolves.toBeUndefined();
  });
});
