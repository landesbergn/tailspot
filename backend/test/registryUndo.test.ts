/**
 * `registry:undo` at the size of a first run (src/registry/undo.ts).
 *
 * Undo used to walk the change log one line at a time inside one
 * transaction: three or more queries a line, so the first production run's
 * 334,000 lines could not be undone in any useful time through a proxy. It
 * is set-based now. These tests fail if its statement count grows with the
 * run again, and check each refusal and each kind of line against the state
 * before the run.
 */

import { join } from "node:path";
import { eq, ne, sql } from "drizzle-orm";
import { describe, expect, it } from "vitest";
import type { Database } from "../src/db/client.js";
import {
  REGISTRY_CATCH_LOG_MARKER,
  catches,
  registry,
  registryCatchLog,
  registryChangeLog,
  registryHistory,
} from "../src/db/schema.js";
import { loadTypecodeMap } from "../src/ingest/typecodeMap.js";
import { runImport } from "../src/registry/importCli.js";
import { readFaaPlanes, readTar1090Planes } from "../src/registry/importInput.js";
import type { TarPlane } from "../src/registry/importPlan.js";
import { parseReviewDecisions } from "../src/registry/reviewDecisions.js";
import { formatUndoReport, undoRun } from "../src/registry/undo.js";
import { seedRegistryImportFixture } from "../src/tools/seed-registry-import-fixture.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const FIXTURES = join(__dirname, "fixtures/registry-import");
const NOW = new Date("2026-12-13T12:00:00Z");

async function snapshot(db: Database) {
  const reg = await db.select().from(registry).orderBy(registry.icao24);
  const cat = await db.select().from(catches).orderBy(catches.catchUuid);
  const hist = await db.select().from(registryHistory).orderBy(registryHistory.id);
  return {
    reg: reg.map(({ updatedAt, ...r }) => r),
    cat: cat.map((c) => [c.icao24, c.typecode, c.rarity, c.points, c.firstOfType]),
    hist,
  };
}

async function fixtureRun(db: Database, extra: Partial<Parameters<typeof runImport>[1]> = {}) {
  const faa = await readFaaPlanes(FIXTURES, loadTypecodeMap(), 1);
  const tar = await readTar1090Planes(join(FIXTURES, "aircraft.csv"), 1);
  return runImport(db, { faa: faa.planes, tar: tar.planes, now: NOW, allowLarge: true, ...extra });
}

describe("undo at scale", () => {
  const hex = (kind: number, n: number) => `4${kind}${n.toString(16).padStart(4, "0")}`;

  /** `n` planes of each kind: a registration change, a type fill, a new plane. */
  async function bigRun(n: number, onQuery?: () => void) {
    const db = await makeTestDb({ onQuery });
    const range = Array.from({ length: n }, (_, i) => i);
    await db.insert(registry).values([
      ...range.map((i) => ({
        icao24: hex(1, i),
        registration: `G-OLD${i}`,
        typecode: "C172",
        source: "tar1090",
      })),
      ...range.map((i) => ({
        icao24: hex(2, i),
        registration: `D-FIL${i}`,
        typecode: null,
        source: "tar1090",
      })),
    ]);
    const tar = new Map<string, TarPlane>([
      ...range.map((i): [string, TarPlane] => [
        hex(1, i),
        { icao24: hex(1, i), registration: `G-NEW${i}`, typecode: "P28A", military: false },
      ]),
      ...range.map((i): [string, TarPlane] => [
        hex(2, i),
        { icao24: hex(2, i), registration: `D-FIL${i}`, typecode: "C172", military: false },
      ]),
      ...range.map((i): [string, TarPlane] => [
        hex(3, i),
        { icao24: hex(3, i), registration: `F-NEW${i}`, typecode: "A320", military: false },
      ]),
    ]);
    const start = await snapshot(db);
    // Pacing off: its rests follow the batch's own duration, which would put
    // real waits inside this test's time limit.
    const { result } = await runImport(db, {
      faa: new Map(),
      tar,
      allowLarge: true,
      pace: false,
    });
    expect(result.written).toMatchObject({ change: n, fill: n, insert: n });
    return { db, start, runId: result.runId };
  }

  it("puts 3,600 lines back exactly, with the same number of statements as 15 lines", async () => {
    const count = async (n: number) => {
      let q = 0;
      let counting = false;
      const { db, start, runId } = await bigRun(n, () => {
        if (counting) q += 1;
      });
      counting = true;
      const report = await undoRun(db, runId);
      counting = false;
      expect(report.applied).toBe(true);
      expect(report.lines).toBe(3 * n);
      expect(report.restored).toEqual({ deleted: n, fields: n, changes: n, backdates: 0 });
      expect(await snapshot(db)).toEqual(start);
      const log = await db.select().from(registryChangeLog);
      expect(log.length).toBe(6 * n);
      const undoLine = log.find((l) => l.runId === report.undoRunId && l.icao24 === hex(3, 0));
      expect(undoLine).toMatchObject({ rule: `undo:${runId}:1-tar1090`, after: { deleted: true } });
      return q;
    };
    const small = await count(5);
    const large = await count(1200);
    expect(large).toBe(small);
    expect(small).toBeLessThanOrEqual(16);
  });

  it("a dry run reports the same and leaves everything as the run left it", async () => {
    const { db, runId } = await bigRun(40);
    const after = await snapshot(db);
    const messages: string[] = [];
    const dry = await undoRun(db, runId, { dryRun: true, onProgress: (m) => messages.push(m) });
    expect(dry.applied).toBe(false);
    expect(dry.restored).toEqual({ deleted: 40, fields: 40, changes: 40, backdates: 0 });
    expect(await snapshot(db)).toEqual(after);
    expect(await db.select().from(registryChangeLog)).toHaveLength(120);
    expect(messages[0]).toBe("locked the registry rows of 120 lines");
    expect(messages.at(-1)).toMatch(/^transaction ended after /);
    expect(formatUndoReport(dry)).toContain("nothing written");
  });
});

describe("undo refuses, with the reason, and writes nothing", () => {
  const cases: [string, string, (db: Database) => Promise<unknown>][] = [
    [
      "a row the run wrote is gone",
      "the row is gone",
      (db) => db.delete(registry).where(eq(registry.icao24, "a00007")),
    ],
    [
      "a row was edited after the run",
      "the row changed after this run",
      (db) => db.update(registry).set({ registration: "N0" }).where(eq(registry.icao24, "a00007")),
    ],
    [
      "an inserted plane has since been changed and changed back",
      "the inserted row has history since",
      (db) =>
        db.insert(registryHistory).values({
          icao24: "a00006",
          source: "faa",
          validTo: new Date("2026-12-20T00:00:00Z"),
          endedReason: "test",
        }),
    ],
    [
      "a change's start date was moved",
      "the entry's start date changed after this run",
      (db) =>
        db
          .update(registry)
          .set({ validFrom: new Date("2026-01-01T00:00:00Z") })
          .where(eq(registry.icao24, "400001")),
    ],
    [
      "the ended entry a change wrote is gone",
      "the ended entry this run wrote has moved or gone",
      (db) => db.delete(registryHistory).where(eq(registryHistory.icao24, "400001")),
    ],
  ];
  it.each(cases)("%s", async (_name, why, tamper) => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const { result } = await fixtureRun(db);
    await tamper(db);
    const before = await snapshot(db);
    const logBefore = (await db.select().from(registryChangeLog)).length;
    const r = await undoRun(db, result.runId);
    expect(r.applied).toBe(false);
    expect(r.conflictsTotal).toBe(1);
    expect(r.conflicts.map((c) => c.why)).toEqual([why]);
    expect(formatUndoReport(r)).toContain("REFUSED, nothing undone: 1 row(s)");
    expect(await snapshot(db)).toEqual(before);
    expect((await db.select().from(registryChangeLog)).length).toBe(logBefore);
    // Not marked as undone: it can be tried again once the row is put right.
    expect((await undoRun(db, result.runId, { dryRun: true })).conflictsTotal).toBe(1);
  });

  it("an unknown run, an undo run, and a run already undone", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    await expect(undoRun(db, "no-such-run")).rejects.toThrow(/no change-log lines/);
    const { result } = await fixtureRun(db);
    const undone = await undoRun(db, result.runId);
    expect(undone.applied).toBe(true);
    await expect(undoRun(db, result.runId)).rejects.toThrow(/already been undone/);
    await expect(undoRun(db, undone.undoRunId)).rejects.toThrow(/is itself an undo/);
  });
});

describe("undo of each kind of line on the fixture", () => {
  it("a full run with caught planes: registry, history, types, points and flags all return", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const start = await snapshot(db);
    const { result } = await fixtureRun(db);
    expect(result.rescore?.changed).toBeGreaterThan(0);
    expect(await snapshot(db)).not.toEqual(start);
    const undone = await undoRun(db, result.runId);
    expect(undone.applied).toBe(true);
    // Every catch the run wrote is put back from the catch log; nothing is re-scored.
    expect(undone.catches).toEqual({
      logged: result.rescore?.written,
      restored: result.rescore?.written,
      changedSince: 0,
      madeSince: 0,
    });
    expect(undone.rescore).toBeNull();
    expect(await snapshot(db)).toEqual(start);
  });

  it("review decisions: a change dated in the past and a plain take-theirs both undo to the start", async () => {
    for (const answer of ["take_theirs_as_change", "take_theirs"] as const) {
      const db = await makeTestDb();
      await seedRegistryImportFixture(db);
      const start = await snapshot(db);
      const decisions = parseReviewDecisions(
        JSON.stringify({
          c013c3: {
            ours: { registration: "C-FHMO", typecode: "B06" },
            theirs: { source: "tar1090", registration: "C-FHMO", typecode: "BCS3" },
            answer,
            ...(answer === "take_theirs_as_change" ? { changeDate: "2026-05-01T00:00:00Z" } : {}),
            reason: "test",
            by: "test",
            at: "2026-12-14",
          },
        }),
      );
      const { result } = await fixtureRun(db, { decisions });
      expect(result.written.decision).toBe(1);
      const hmo = (await db.select().from(registry).where(eq(registry.icao24, "c013c3")))[0];
      expect(hmo.typecode).toBe("BCS3");
      const undone = await undoRun(db, result.runId);
      expect(undone.applied).toBe(true);
      expect(await snapshot(db)).toEqual(start);
    }
  });

  it("refuses a change line that lost its history id, and a run with two lines for one plane", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const { result } = await fixtureRun(db);
    const lines = await db
      .select()
      .from(registryChangeLog)
      .where(eq(registryChangeLog.icao24, "400001"));
    const { historyId: _gone, ...after } = lines[0].after as Record<string, unknown>;
    await db.update(registryChangeLog).set({ after }).where(eq(registryChangeLog.id, lines[0].id));
    const before = await snapshot(db);
    const r = await undoRun(db, result.runId);
    expect(r.applied).toBe(false);
    expect(r.conflicts).toEqual([
      {
        icao24: "400001",
        why: "the log line of a change has no history id; undo this plane by hand",
      },
    ]);
    expect(await snapshot(db)).toEqual(before);

    await db.insert(registryChangeLog).values({
      runId: result.runId,
      icao24: "400001",
      kind: "fill",
      rule: "2",
      before: lines[0].before,
      after: lines[0].after,
    });
    await expect(undoRun(db, result.runId)).rejects.toThrow(/more than one change-log line/);
    expect(await snapshot(db)).toEqual(before);
  });

  it("re-scores more target planes than one query can carry", async () => {
    const { rescoreCatches } = await import("../src/catches/rescore.js");
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const padding = Array.from({ length: 70_000 }, (_, i) => `f${i.toString(16).padStart(5, "0")}`);
    const all = await rescoreCatches(db, { all: true, dryRun: true });
    const targeted = await rescoreCatches(db, {
      icao24s: [...padding, "ac733a", "a01820"],
      dryRun: true,
    });
    expect(targeted.scanned).toBeGreaterThan(0);
    expect(targeted.scanned).toBeLessThanOrEqual(all.scanned);
    expect(targeted.distinctIcaos).toBe(2);
  });

  it("a back-date: the boundary returns to where the first run put it, and the catch to its type", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    await fixtureRun(db);
    const afterFirst = await snapshot(db);
    const decisions = parseReviewDecisions(
      JSON.stringify({
        "400001": {
          ours: { registration: "G-ABCD", typecode: "C172" },
          theirs: { source: "tar1090", registration: "G-WXYZ", typecode: "P28A" },
          answer: "take_theirs_as_change",
          changeDate: "2026-09-01T00:00:00Z",
          reason: "Re-registered in September",
          by: "test",
          at: "2026-12-14",
        },
      }),
    );
    const second = await fixtureRun(db, { decisions });
    expect(second.plan.actions).toEqual([expect.objectContaining({ op: "backdate" })]);
    // The October catch now belongs to the new aircraft.
    const moved = (await db.select().from(catches).where(eq(catches.icao24, "400001")))[0];
    expect(moved.typecode).toBe("P28A");
    const undone = await undoRun(db, second.result.runId);
    expect(undone.restored).toEqual({ deleted: 0, fields: 0, changes: 0, backdates: 1 });
    expect(await snapshot(db)).toEqual(afterFirst);
  });
});

describe("undo puts catches back exactly", () => {
  /** Every column a re-score writes, per catch. */
  async function catchState(db: Database) {
    const rows = await db.select().from(catches).orderBy(catches.id);
    return rows.map((c) => ({
      id: c.id,
      typecode: c.typecode,
      rarity: c.rarity,
      points: c.points,
      scoringVersion: c.scoringVersion,
      pressSize: c.pressSize,
      firstOfType: c.firstOfType,
    }));
  }

  /**
   * The fixture, with the caught Meridian's catch left the way an old upload
   * could have frozen it: a flag and a score no re-derivation would produce.
   * The first production undo dry run was 385 points off the exact inverse
   * because undo re-derived rows like this one.
   */
  async function frozenOddly() {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const [odd] = await db.select().from(catches).where(eq(catches.icao24, "ac733a"));
    await db
      .update(catches)
      .set({ firstOfType: !odd.firstOfType, points: odd.points + 7, scoringVersion: 3 })
      .where(eq(catches.id, odd.id));
    return { db, oddId: odd.id, start: await catchState(db) };
  }

  it("a catch frozen in a way no re-score would derive comes back as it was", async () => {
    const { db, oddId, start } = await frozenOddly();
    const { result } = await fixtureRun(db);
    const all = await db.select().from(registryCatchLog);
    // One marker row for the run, then one row per catch written.
    expect(all.filter((l) => l.catchId === REGISTRY_CATCH_LOG_MARKER)).toHaveLength(1);
    const log = all.filter((l) => l.catchId !== REGISTRY_CATCH_LOG_MARKER);
    expect(log.length).toBe(result.rescore?.written);
    expect(log.every((l) => l.runId === result.runId)).toBe(true);
    expect(log.find((l) => l.catchId === oddId)?.before).toMatchObject({
      typecode: "PA46",
      scoringVersion: 3,
    });
    expect(await catchState(db)).not.toEqual(start);

    const dry = await undoRun(db, result.runId, { dryRun: true });
    expect(dry.catches?.restored).toBe(log.length);
    expect(await catchState(db)).not.toEqual(start);

    const undone = await undoRun(db, result.runId);
    expect(undone.catches).toMatchObject({ restored: log.length, changedSince: 0, madeSince: 0 });
    expect(undone.rescore).toBeNull();
    expect(await catchState(db)).toEqual(start);
    expect(formatUndoReport(undone)).toContain(
      `catches put back exactly: ${log.length} of ${log.length} the run wrote`,
    );
  });

  it("a dry run of the import leaves no catch log", async () => {
    const { db } = await frozenOddly();
    await fixtureRun(db, { dryRun: true });
    expect(await db.select().from(registryCatchLog)).toHaveLength(0);
  });

  it("a catch that changed after the run, and one uploaded after it, are re-scored instead", async () => {
    const { db, oddId, start } = await frozenOddly();
    const { result } = await fixtureRun(db);
    // Something else re-pointed the odd catch after the run.
    await db.update(catches).set({ points: 1 }).where(eq(catches.id, oddId));
    // And the same plane was caught again, scored as the corrected type.
    const [template] = await db.select().from(catches).where(eq(catches.id, oddId));
    const { id: _id, catchUuid: _uuid, ...rest } = template;
    const later = new Date(Date.now() + 60_000);
    const [fresh] = await db
      .insert(catches)
      .values({
        ...rest,
        catchUuid: "00000000-0000-4000-8000-0000000000ff",
        caughtAt: later,
        createdAt: later,
        firstOfType: false,
      })
      .returning();
    expect(fresh.typecode).toBe("P46T");

    const undone = await undoRun(db, result.runId);
    expect(undone.catches).toMatchObject({ changedSince: 1, madeSince: 1 });
    expect(undone.catches?.restored).toBe((undone.catches?.logged ?? 0) - 1);
    expect(undone.rescore?.scanned).toBe(2);
    const end = await catchState(db);
    // Both follow the restored registry; every other catch is exactly as before.
    expect(end.find((c) => c.id === oddId)?.typecode).toBe("PA46");
    expect(end.find((c) => c.id === fresh.id)?.typecode).toBe("PA46");
    const others = (rows: typeof end) => rows.filter((c) => c.id !== oddId && c.id !== fresh.id);
    expect(others(end)).toEqual(others(start));
  });

  it("a run that wrote no catch is still undone from its log, not by re-deriving flags", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const { result } = await fixtureRun(db);
    // Leave only the run's marker, as a run whose re-score wrote nothing would.
    await db
      .delete(registryCatchLog)
      .where(ne(registryCatchLog.catchId, REGISTRY_CATCH_LOG_MARKER));
    const afterRun = await db.select().from(catches).orderBy(catches.id);
    const undone = await undoRun(db, result.runId);
    expect(undone.catches).toEqual({ logged: 0, restored: 0, changedSince: 0, madeSince: 0 });
    expect(undone.rescore).toBeNull();
    expect(await db.select().from(catches).orderBy(catches.id)).toEqual(afterRun);
  });

  it("on a database without the catch log table, undo re-scores as it used to", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const start = await snapshot(db);
    const { result } = await fixtureRun(db);
    await db.execute(sql`drop table registry_catch_log`);
    const undone = await undoRun(db, result.runId);
    expect(undone.applied).toBe(true);
    expect(undone.catches).toBeNull();
    expect(await snapshot(db)).toEqual(start);
  });

  it("a run from before the catch log is undone by re-scoring, as it used to be", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    const start = await snapshot(db);
    const { result } = await fixtureRun(db);
    await db.delete(registryCatchLog).where(eq(registryCatchLog.runId, result.runId));
    const undone = await undoRun(db, result.runId);
    expect(undone.catches).toBeNull();
    expect(undone.rescore?.changed).toBe(result.rescore?.changed);
    expect(await snapshot(db)).toEqual(start);
    expect(formatUndoReport(undone)).toContain("no catch log for this run");
  });
});

describe("the import needs the catch log table", () => {
  it("refuses before writing anything when migration 0017 has not been applied", async () => {
    const db = await makeTestDb();
    await seedRegistryImportFixture(db);
    await db.execute(sql`drop table registry_catch_log`);
    const before = await snapshot(db);
    await expect(fixtureRun(db)).rejects.toThrow(/apply migration 0017 first/);
    expect(await snapshot(db)).toEqual(before);
    expect(await db.select().from(registryChangeLog)).toHaveLength(0);
  });
});
