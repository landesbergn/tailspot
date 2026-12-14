/**
 * Import, undo, compare: the registry import applied for real to a THROWAWAY
 * Postgres, then undone, with the registry, its history and every catch's
 * score compared against the state before.
 *
 * Why it exists: the unit tests run on PGlite, in process. The import, the
 * re-score and the undo send raw SQL (`UPDATE ... FROM (VALUES ...)`,
 * data-modifying CTEs, jsonb joins on the change log) that production runs
 * through postgres.js against a real server, where parameter binding and
 * result shapes differ. The registry-import workflow runs this on its
 * Postgres service container after seeding the fixture.
 *
 * It refuses anything that is not a small local database: the host must be
 * localhost or 127.0.0.1 and the registry must hold fewer than 1,000 rows.
 *
 *   DATABASE_URL=postgres://fixture:fixture@localhost:5432/fixture \
 *     node dist/tools/registry-import-roundtrip.js <fixture dir>
 */

import { join } from "node:path";
import { sql } from "drizzle-orm";
import { type Database, closeDb, getDb } from "../db/client.js";
import { catches, registry, registryHistory } from "../db/schema.js";
import { loadTypecodeMap } from "../ingest/typecodeMap.js";
import { runImport } from "../registry/importCli.js";
import { readFaaPlanes, readTar1090Planes } from "../registry/importInput.js";
import { formatUndoReport, undoRun } from "../registry/undo.js";

async function snapshot(db: Database): Promise<string> {
  const reg = await db.select().from(registry).orderBy(registry.icao24);
  const cat = await db.select().from(catches).orderBy(catches.catchUuid);
  const hist = await db.select().from(registryHistory).orderBy(registryHistory.id);
  return JSON.stringify({
    reg: reg.map(({ updatedAt, ...r }) => r),
    cat: cat.map((c) => [c.catchUuid, c.typecode, c.rarity, c.points, c.firstOfType, c.pressSize]),
    hist,
  });
}

async function main(): Promise<number> {
  const dir = process.argv[2];
  if (!dir) throw new Error("usage: registry-import-roundtrip <fixture dir>");
  const host = new URL(process.env.DATABASE_URL ?? "").hostname;
  if (host !== "localhost" && host !== "127.0.0.1") {
    throw new Error(`refusing: the database host is ${host}, not localhost`);
  }
  const db = getDb();
  try {
    const [{ n }] = (await db.execute(sql`select count(*)::int as n from registry`)) as unknown as {
      n: number;
    }[];
    if (n >= 1000) throw new Error(`refusing: the registry has ${n} rows; this is not a fixture`);

    const faa = await readFaaPlanes(dir, loadTypecodeMap(), 1);
    const tar = await readTar1090Planes(join(dir, "aircraft.csv"), 1);
    const before = await snapshot(db);
    const { result } = await runImport(db, {
      faa: faa.planes,
      faaAmbiguous: faa.ambiguous,
      tar: tar.planes,
      allowLarge: true,
    });
    const w = result.written;
    console.log(
      `import applied: ${w.insert} inserted, ${w.fill} filled, ${w.correction} corrected, ${w.change} changed; ${result.rescore?.changed ?? 0} catches re-scored; ${result.reviewEffectsMeasured} review lines measured`,
    );
    const fail = (why: string) => {
      console.error(`ROUNDTRIP FAILED: ${why}`);
      return 1;
    };
    if (result.reviewEffectsError) return fail(`review effects: ${result.reviewEffectsError}`);
    if (w.change === 0 || w.correction === 0 || w.insert === 0 || !result.rescore?.changed) {
      return fail(
        "the fixture no longer exercises a change, a correction, an insert and a re-score",
      );
    }
    const applied = await snapshot(db);
    if (applied === before) return fail("the import changed nothing");

    const dry = await undoRun(db, result.runId, { dryRun: true });
    if (dry.conflictsTotal > 0 || (await snapshot(db)) !== applied) {
      return fail(`the undo dry run conflicted or wrote something\n${formatUndoReport(dry)}`);
    }
    const undone = await undoRun(db, result.runId);
    console.log(formatUndoReport(undone));
    if (!undone.applied) return fail("the undo did not apply");
    if ((await snapshot(db)) !== before) {
      return fail("the registry, history or catch scores differ from before the import");
    }
    console.log("ROUNDTRIP OK: import, undo, and the database is as it was.");
    return 0;
  } finally {
    await closeDb();
  }
}

main().then(
  (code) => process.exit(code),
  (err) => {
    console.error(err);
    process.exit(1);
  },
);
