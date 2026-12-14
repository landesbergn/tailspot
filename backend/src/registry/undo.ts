/**
 * Undo one registry import run from its change log
 * (`npm run registry:undo -- --run <id> [--dry-run]`).
 *
 * For each line the run logged, in one transaction:
 *   - insert: delete the row (refused if the hex has history since);
 *   - fill / correction / decision correction: put the fields back to `before`;
 *   - change: delete the history row the change wrote and put the old entry
 *     back as the current one, with its old start;
 *   - back-date: move the boundary back to where it was.
 * Every line first checks that the row still looks the way the run left it.
 * If any line does not (a later run or a person changed it since), nothing is
 * undone: undo the later run first. Then the caught planes whose type moves
 * back are re-scored (with the first-of-type refreeze), in the same
 * transaction. `--dry-run` does all of it and rolls back.
 *
 * The undo logs its own lines (rule `undo:<run id>:<rule>`), so a run is
 * undone once; an undo run itself is not undoable this way (re-run the
 * import instead).
 */

import { randomUUID } from "node:crypto";
import { and, eq, like, sql } from "drizzle-orm";
import { type RescoreReport, formatReport, rescoreCatches } from "../catches/rescore.js";
import { type Database, closeDb, getDb } from "../db/client.js";
import { registry, registryChangeLog, registryHistory } from "../db/schema.js";

interface LoggedFields {
  registration: string | null;
  serial: string | null;
  manufacturerRaw: string | null;
  modelRaw: string | null;
  typecode: string | null;
  source: string;
  validFrom?: string | null;
  historyId?: string;
}

export interface UndoReport {
  runId: string;
  undoRunId: string;
  dryRun: boolean;
  lines: number;
  restored: { deleted: number; fields: number; changes: number; backdates: number };
  conflicts: { icao24: string; why: string }[];
  rescore: RescoreReport | null;
  /** False when nothing was undone (dry run, or a conflict). */
  applied: boolean;
}

class Rollback extends Error {}

const cols = (f: LoggedFields) => ({
  registration: f.registration,
  serial: f.serial,
  manufacturerRaw: f.manufacturerRaw,
  modelRaw: f.modelRaw,
  typecode: f.typecode,
  source: f.source,
});

const sameCols = (a: LoggedFields, b: ReturnType<typeof cols>) =>
  a.registration === b.registration &&
  a.serial === b.serial &&
  a.manufacturerRaw === b.manufacturerRaw &&
  a.modelRaw === b.modelRaw &&
  a.typecode === b.typecode &&
  a.source === b.source;

export async function undoRun(
  db: Database,
  runId: string,
  opts: { dryRun?: boolean } = {},
): Promise<UndoReport> {
  const report: UndoReport = {
    runId,
    undoRunId: randomUUID(),
    dryRun: opts.dryRun ?? false,
    lines: 0,
    restored: { deleted: 0, fields: 0, changes: 0, backdates: 0 },
    conflicts: [],
    rescore: null,
    applied: false,
  };
  const lines = await db.select().from(registryChangeLog).where(eq(registryChangeLog.runId, runId));
  if (lines.length === 0) throw new Error(`no change-log lines for run ${runId}`);
  if (lines.some((l) => l.rule.startsWith("undo:"))) {
    throw new Error(`run ${runId} is itself an undo; re-run the import instead`);
  }
  const done = await db
    .select({ id: registryChangeLog.id })
    .from(registryChangeLog)
    .where(like(registryChangeLog.rule, `undo:${runId}:%`))
    .limit(1);
  if (done.length > 0) throw new Error(`run ${runId} has already been undone`);
  report.lines = lines.length;

  try {
    await db.transaction(async (tx) => {
      await tx.execute(sql`set local statement_timeout = '600s'`);
      const rescoreHexes = new Set<string>();
      for (const line of lines) {
        const before = line.before as LoggedFields | null;
        const after = line.after as LoggedFields;
        const current = (
          await tx.select().from(registry).where(eq(registry.icao24, line.icao24)).for("update")
        )[0];
        const conflict = (why: string) => report.conflicts.push({ icao24: line.icao24, why });
        if (!current) {
          conflict("the row is gone");
          continue;
        }
        if (!sameCols(after, cols(current as LoggedFields))) {
          conflict("the row changed after this run");
          continue;
        }
        const typeMoved = (before?.typecode ?? null) !== after.typecode;
        if (before === null) {
          // insert
          const hist = await tx
            .select({ id: registryHistory.id })
            .from(registryHistory)
            .where(eq(registryHistory.icao24, line.icao24))
            .limit(1);
          if (hist.length > 0) {
            conflict("the inserted row has history since");
            continue;
          }
          await tx.delete(registry).where(eq(registry.icao24, line.icao24));
          report.restored.deleted++;
          if (after.typecode !== null) rescoreHexes.add(line.icao24);
        } else if (after.historyId === undefined) {
          await tx
            .update(registry)
            .set({ ...cols(before), updatedAt: sql`now()` })
            .where(eq(registry.icao24, line.icao24));
          report.restored.fields++;
          if (typeMoved) rescoreHexes.add(line.icao24);
        } else {
          const boundary = after.validFrom ? new Date(after.validFrom) : null;
          if (
            boundary === null ||
            current.validFrom === null ||
            current.validFrom.getTime() !== boundary.getTime()
          ) {
            conflict("the entry's start date changed after this run");
            continue;
          }
          const hist = (
            await tx
              .select()
              .from(registryHistory)
              .where(
                and(
                  eq(registryHistory.id, after.historyId),
                  eq(registryHistory.icao24, line.icao24),
                ),
              )
          )[0];
          if (!hist || hist.validTo.getTime() !== boundary.getTime()) {
            conflict("the ended entry this run wrote has moved or gone");
            continue;
          }
          const oldStart = before.validFrom ? new Date(before.validFrom) : null;
          if (before.historyId !== undefined) {
            // back-date: move the boundary back.
            if (oldStart === null) {
              conflict("the log has no earlier boundary to restore");
              continue;
            }
            await tx
              .update(registryHistory)
              .set({ validTo: oldStart })
              .where(eq(registryHistory.id, hist.id));
            await tx
              .update(registry)
              .set({ validFrom: oldStart, updatedAt: sql`now()` })
              .where(eq(registry.icao24, line.icao24));
            report.restored.backdates++;
          } else {
            // change: drop the ended entry, put the old one back as current.
            await tx.delete(registryHistory).where(eq(registryHistory.id, hist.id));
            await tx
              .update(registry)
              .set({ ...cols(before), validFrom: oldStart, updatedAt: sql`now()` })
              .where(eq(registry.icao24, line.icao24));
            report.restored.changes++;
          }
          rescoreHexes.add(line.icao24);
        }
        await tx.insert(registryChangeLog).values({
          runId: report.undoRunId,
          icao24: line.icao24,
          kind: line.kind,
          rule: `undo:${runId}:${line.rule}`,
          before: line.after,
          after: line.before ?? { deleted: true },
        });
      }
      if (report.conflicts.length > 0) throw new Rollback();
      if (rescoreHexes.size > 0) {
        report.rescore = await rescoreCatches(tx, {
          icao24s: [...rescoreHexes],
          refreezeFirstOfType: true,
        });
      }
      if (report.dryRun) throw new Rollback();
      report.applied = true;
    });
  } catch (err) {
    if (!(err instanceof Rollback)) throw err;
  }
  return report;
}

export function formatUndoReport(r: UndoReport): string {
  const lines = [
    `registry:undo of run ${r.runId} [${r.dryRun ? "DRY RUN" : "APPLY"}]: ${r.lines} logged row(s)`,
    `  rows deleted (inserts): ${r.restored.deleted}`,
    `  fields restored (fills, corrections): ${r.restored.fields}`,
    `  changes reversed: ${r.restored.changes}`,
    `  back-dates reversed: ${r.restored.backdates}`,
  ];
  if (r.conflicts.length > 0) {
    lines.push(`  REFUSED, nothing undone: ${r.conflicts.length} row(s) changed after the run:`);
    for (const c of r.conflicts.slice(0, 50)) lines.push(`    ${c.icao24}: ${c.why}`);
    lines.push("  Undo the later run(s) first, or put these rows right by hand.");
  }
  if (r.rescore) {
    lines.push(
      formatReport(r.rescore, {
        icao24s: new Array<string>(r.rescore.distinctIcaos).fill(""),
        refreezeFirstOfType: true,
      }),
    );
  }
  lines.push(r.applied ? `  applied (undo run id ${r.undoRunId})` : "  nothing written");
  return lines.join("\n");
}

/** Script entrypoint: node dist/registry/undo.js --run <id> [--dry-run] */
async function main(): Promise<number> {
  const args = process.argv.slice(2);
  const i = args.indexOf("--run");
  const runId = i >= 0 ? args[i + 1] : undefined;
  if (!runId || runId.startsWith("--")) {
    console.error("usage: registry:undo -- --run <run id> [--dry-run]");
    return 2;
  }
  const db = getDb();
  try {
    const report = await undoRun(db, runId, { dryRun: args.includes("--dry-run") });
    console.log(formatUndoReport(report));
    return report.conflicts.length > 0 ? 3 : 0;
  } finally {
    await closeDb();
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().then(
    (code) => process.exit(code),
    (err) => {
      console.error(err);
      process.exit(1);
    },
  );
}
