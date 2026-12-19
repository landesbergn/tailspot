/**
 * Undo one registry import run from its change log
 * (`npm run registry:undo -- --run <id> [--dry-run]`).
 *
 * For the lines the run logged, in one transaction, one statement per kind of
 * line (never one per line: the first production run logs about 334,000):
 *   - insert: delete the row (refused if the hex has history since);
 *   - fill / correction / decision correction: put the fields back to `before`;
 *   - change: delete the history row the change wrote and put the old entry
 *     back as the current one, with its old start;
 *   - back-date: move the boundary back to where it was.
 * Every line first checks that the row still looks the way the run left it.
 * If any line does not (a later run or a person changed it since), nothing is
 * undone: undo the later run first.
 *
 * Then the catches, in the same transaction. The import logs every catch its
 * re-score wrote, before and after (`registry_catch_log`), and undo puts the
 * `before` back on each catch that still looks the way the run left it: an
 * exact inverse, flags included. Two kinds of catch cannot be put back that
 * way and are re-scored against the restored registry instead, without
 * touching first-of-type flags: a logged catch that changed after the run,
 * and a catch of one of the run's planes uploaded after the run. A run from
 * before the catch log (the first production run) has nothing to put back,
 * so its planes are re-scored with the first-of-type refreeze, which is
 * close but not exact. `--dry-run` does all of it and rolls back.
 *
 * The undo logs its own lines (rule `undo:<run id>:<rule>`), so a run is
 * undone once; an undo run itself is not undoable this way (re-run the
 * import instead).
 */

import { randomUUID } from "node:crypto";
import { like, sql } from "drizzle-orm";
import { type RescoreReport, formatReport, rescoreCatches } from "../catches/rescore.js";
import { type Database, closeDb, getDb } from "../db/client.js";
import { REGISTRY_CATCH_LOG_MARKER, registryChangeLog } from "../db/schema.js";

export interface UndoReport {
  runId: string;
  undoRunId: string;
  dryRun: boolean;
  lines: number;
  restored: { deleted: number; fields: number; changes: number; backdates: number };
  /** The first conflicts, by plane ID (at most 1,000); `conflictsTotal` counts them all. */
  conflicts: { icao24: string; why: string }[];
  conflictsTotal: number;
  /**
   * Catches put back from the run's catch log. Null when the run has no
   * catch log (it was made before migration 0017): `rescore` then holds the
   * refreeze re-score of the run's planes.
   */
  catches: { logged: number; restored: number; changedSince: number; madeSince: number } | null;
  /** The re-score of what could not be put back (see the file comment). */
  rescore: RescoreReport | null;
  /** False when nothing was undone (dry run, or a conflict). */
  applied: boolean;
  /** How long the transaction was open (it holds the run's row locks), in ms. */
  lockedMs: number;
}

class Rollback extends Error {}

/** Rows of a raw `execute`: postgres-js returns an array, PGlite `{ rows }`. */
async function rowsOf<T>(result: Promise<unknown>): Promise<T[]> {
  const r = (await result) as T[] | { rows?: T[] };
  return Array.isArray(r) ? r : (r.rows ?? []);
}

/** Conflicts kept in the report (the count is always complete). */
const CONFLICT_SAMPLE = 1000;

export async function undoRun(
  db: Database,
  runId: string,
  opts: { dryRun?: boolean; onProgress?: (message: string) => void } = {},
): Promise<UndoReport> {
  const say = opts.onProgress ?? (() => {});
  const report: UndoReport = {
    runId,
    undoRunId: randomUUID(),
    dryRun: opts.dryRun ?? false,
    lines: 0,
    restored: { deleted: 0, fields: 0, changes: 0, backdates: 0 },
    conflicts: [],
    conflictsTotal: 0,
    catches: null,
    rescore: null,
    applied: false,
    lockedMs: 0,
  };
  // A database from before migration 0017 has no catch log at all: every run
  // in it is undone the old way. (The table cannot be named in a statement
  // there, so this is asked first.)
  const [{ present: hasCatchLogTable }] = await rowsOf<{ present: boolean }>(
    db.execute(sql`select to_regclass('registry_catch_log') is not null as present`),
  );
  const catchLogCounts = hasCatchLogTable
    ? sql`(select count(*)::int from registry_catch_log g
           where g.run_id = ${runId} and g.catch_id <> ${REGISTRY_CATCH_LOG_MARKER}::uuid)`
    : sql`0`;
  const catchLogMarker = hasCatchLogTable
    ? sql`exists (select 1 from registry_catch_log g where g.run_id = ${runId})`
    : sql`false`;
  const [counts] = await rowsOf<{
    lines: number;
    hexes: number;
    undos: number;
    catches: number;
    logged: boolean;
  }>(
    db.execute(sql`
      select count(*)::int as lines,
             count(distinct icao24)::int as hexes,
             (count(*) filter (where rule like 'undo:%'))::int as undos,
             ${catchLogCounts} as catches,
             ${catchLogMarker} as logged
      from registry_change_log where run_id = ${runId}`),
  );
  if (!counts || counts.lines === 0) throw new Error(`no change-log lines for run ${runId}`);
  if (counts.undos > 0)
    throw new Error(`run ${runId} is itself an undo; re-run the import instead`);
  // The import writes each plane once per run; the statements below rely on it.
  if (counts.hexes !== counts.lines) {
    throw new Error(`run ${runId} has more than one change-log line for a plane; undo it by hand`);
  }
  const done = await db
    .select({ id: registryChangeLog.id })
    .from(registryChangeLog)
    .where(like(registryChangeLog.rule, `undo:${runId}:%`))
    .limit(1);
  if (done.length > 0) throw new Error(`run ${runId} has already been undone`);
  report.lines = counts.lines;

  // Everything below is set-based: each statement joins the run's change-log
  // lines to the tables in the database, so the number of statements is the
  // same for 5 lines as for 334,000 (the first production run). Line by line
  // it was three or more queries per line inside one transaction.
  //
  // What a line is, from its logged JSON:
  //   insert     before is null
  //   fields     before set, after has no historyId   (fill, correction)
  //   change     after has a historyId, before has none
  //   back-date  both have a historyId
  const isInsert = sql`(l.before is null or jsonb_typeof(l.before) = 'null')`;
  const hasHist = sql`(jsonb_exists(l.after, 'historyId'))`;
  const isBackdate = sql`(${hasHist} and jsonb_exists(l.before, 'historyId'))`;
  const boundary = sql`(l.after->>'validFrom')::timestamptz`;
  const oldStart = sql`(l.before->>'validFrom')::timestamptz`;
  const started = Date.now();
  try {
    await db.transaction(async (tx) => {
      await tx.execute(sql`set local statement_timeout = '600s'`);
      // Lock the run's rows, then judge them: nothing may change in between.
      await tx.execute(sql`
        select 1 from registry r
        where r.icao24 in (select icao24 from registry_change_log where run_id = ${runId})
        for update of r`);
      say(`locked the registry rows of ${report.lines} lines`);

      // The same checks, in the same order, as the line-by-line undo made.
      const conflictOf = sql`
        case
          when r.icao24 is null then 'the row is gone'
          when r.registration is distinct from l.after->>'registration'
            or r.serial is distinct from l.after->>'serial'
            or r.manufacturer_raw is distinct from l.after->>'manufacturerRaw'
            or r.model_raw is distinct from l.after->>'modelRaw'
            or r.typecode is distinct from l.after->>'typecode'
            or r.source is distinct from l.after->>'source'
            then 'the row changed after this run'
          when not ${hasHist} and l.after->>'validFrom' is not null
            then 'the log line of a change has no history id; undo this plane by hand'
          when ${isInsert} and exists (select 1 from registry_history x where x.icao24 = l.icao24)
            then 'the inserted row has history since'
          when ${hasHist} and (
                 ${boundary} is null or r.valid_from is null
                 or date_trunc('milliseconds', r.valid_from) <> ${boundary})
            then 'the entry''s start date changed after this run'
          when ${hasHist} and not exists (
                 select 1 from registry_history h
                 where h.id = (l.after->>'historyId')::uuid and h.icao24 = l.icao24
                   and date_trunc('milliseconds', h.valid_to) = ${boundary})
            then 'the ended entry this run wrote has moved or gone'
          when ${isBackdate} and ${oldStart} is null
            then 'the log has no earlier boundary to restore'
        end`;
      const judged = sql`
        select l.icao24, ${conflictOf} as why
        from registry_change_log l
        left join registry r on r.icao24 = l.icao24
        where l.run_id = ${runId}`;
      const [{ n }] = await rowsOf<{ n: number }>(
        tx.execute(sql`select count(*)::int as n from (${judged}) j where j.why is not null`),
      );
      report.conflictsTotal = n;
      if (n > 0) {
        report.conflicts = await rowsOf<{ icao24: string; why: string }>(
          tx.execute(
            sql`select j.icao24, j.why from (${judged}) j where j.why is not null
                order by j.icao24 limit ${CONFLICT_SAMPLE}`,
          ),
        );
        throw new Rollback();
      }

      // The caught planes whose type moves back, read before the rows change.
      const rescoreHexes = (
        await rowsOf<{ icao24: string }>(
          tx.execute(sql`
            select l.icao24 from registry_change_log l
            where l.run_id = ${runId}
              and (${hasHist}
                   or (${isInsert} and l.after->>'typecode' is not null)
                   or (not ${isInsert} and l.before->>'typecode' is distinct from l.after->>'typecode'))
              and exists (select 1 from catches c where c.icao24 = l.icao24)`),
        )
      ).map((r) => r.icao24);

      const affected = async (q: ReturnType<typeof sql>) =>
        (await rowsOf<{ icao24: string }>(tx.execute(q))).length;

      report.restored.deleted = await affected(sql`
        delete from registry r using registry_change_log l
        where l.run_id = ${runId} and r.icao24 = l.icao24 and ${isInsert}
        returning r.icao24`);
      report.restored.fields = await affected(sql`
        update registry r set
          registration = l.before->>'registration',
          serial = l.before->>'serial',
          manufacturer_raw = l.before->>'manufacturerRaw',
          model_raw = l.before->>'modelRaw',
          typecode = l.before->>'typecode',
          source = l.before->>'source',
          updated_at = now()
        from registry_change_log l
        where l.run_id = ${runId} and r.icao24 = l.icao24
          and not ${isInsert} and not ${hasHist}
        returning r.icao24`);
      // Change: drop the ended entry, put the old one back as current.
      await tx.execute(sql`
        delete from registry_history h using registry_change_log l
        where l.run_id = ${runId} and ${hasHist} and not ${isBackdate}
          and h.id = (l.after->>'historyId')::uuid and h.icao24 = l.icao24`);
      report.restored.changes = await affected(sql`
        update registry r set
          registration = l.before->>'registration',
          serial = l.before->>'serial',
          manufacturer_raw = l.before->>'manufacturerRaw',
          model_raw = l.before->>'modelRaw',
          typecode = l.before->>'typecode',
          source = l.before->>'source',
          valid_from = ${oldStart},
          updated_at = now()
        from registry_change_log l
        where l.run_id = ${runId} and r.icao24 = l.icao24
          and ${hasHist} and not ${isBackdate}
        returning r.icao24`);
      // Back-date: move the boundary back.
      await tx.execute(sql`
        update registry_history h set valid_to = ${oldStart}
        from registry_change_log l
        where l.run_id = ${runId} and ${isBackdate}
          and h.id = (l.after->>'historyId')::uuid and h.icao24 = l.icao24`);
      report.restored.backdates = await affected(sql`
        update registry r set valid_from = ${oldStart}, updated_at = now()
        from registry_change_log l
        where l.run_id = ${runId} and r.icao24 = l.icao24 and ${isBackdate}
        returning r.icao24`);
      await tx.execute(sql`
        insert into registry_change_log (run_id, icao24, kind, rule, before, after)
        select ${report.undoRunId}, l.icao24, l.kind, 'undo:' || ${runId}::text || ':' || l.rule,
               l.after,
               case when ${isInsert} then '{"deleted": true}'::jsonb else l.before end
        from registry_change_log l
        where l.run_id = ${runId}`);
      say(
        `rows put back: ${report.restored.deleted} deleted, ${report.restored.fields} fields, ${report.restored.changes} changes, ${report.restored.backdates} back-dates`,
      );

      if (counts.logged) {
        // Exact: put back what the run's re-score found on each catch it
        // wrote, where the catch is still as the run left it. The scoring
        // version goes back too, unless a later restamp moved it.
        const restored = await affected(sql`
          update catches c set
            typecode = g.before->>'typecode',
            rarity = g.before->>'rarity',
            points = (g.before->>'points')::integer,
            press_size = (g.before->>'pressSize')::integer,
            first_of_type = (g.before->>'firstOfType')::boolean,
            scoring_version = case
              when c.scoring_version = (g.after->>'scoringVersion')::integer
                then (g.before->>'scoringVersion')::integer
              else c.scoring_version end
          from registry_catch_log g
          where g.run_id = ${runId} and c.id = g.catch_id
            and c.typecode is not distinct from g.after->>'typecode'
            and c.rarity is not distinct from g.after->>'rarity'
            and c.points = (g.after->>'points')::integer
            and c.first_of_type = (g.after->>'firstOfType')::boolean
          returning c.id as icao24`);
        // What could not be put back: a logged catch that changed since, and
        // a catch of the run's planes uploaded after the run.
        const leftover = await rowsOf<{ id: string; logged: boolean }>(
          tx.execute(sql`
            select c.id, true as logged
            from registry_catch_log g join catches c on c.id = g.catch_id
            where g.run_id = ${runId}
              and not (c.typecode is not distinct from g.before->>'typecode'
                   and c.rarity is not distinct from g.before->>'rarity'
                   and c.points = (g.before->>'points')::integer
                   and c.first_of_type = (g.before->>'firstOfType')::boolean)
            union all
            select c.id, false as logged
            from catches c
            where c.icao24 in (
                    select l.icao24 from registry_change_log l
                    where l.run_id = ${runId}
                      and (${hasHist}
                           or (${isInsert} and l.after->>'typecode' is not null)
                           or (not ${isInsert}
                               and l.before->>'typecode' is distinct from l.after->>'typecode')))
              and c.created_at > (
                    select max(l.at) from registry_change_log l where l.run_id = ${runId})
              and not exists (
                    select 1 from registry_catch_log g
                    where g.run_id = ${runId} and g.catch_id = c.id)`),
        );
        report.catches = {
          logged: counts.catches,
          restored,
          changedSince: leftover.filter((c) => c.logged).length,
          madeSince: leftover.filter((c) => !c.logged).length,
        };
        say(
          `catches put back: ${restored} of ${counts.catches} logged; ${leftover.length} to re-score`,
        );
        if (leftover.length > 0) {
          report.rescore = await rescoreCatches(tx, { catchIds: leftover.map((c) => c.id) });
        }
      } else if (rescoreHexes.length > 0) {
        say(`no catch log for this run: re-scoring the catches of ${rescoreHexes.length} planes`);
        report.rescore = await rescoreCatches(tx, {
          icao24s: rescoreHexes,
          refreezeFirstOfType: true,
        });
      }
      if (report.dryRun) throw new Rollback();
      report.applied = true;
    });
  } catch (err) {
    if (!(err instanceof Rollback)) throw err;
  } finally {
    report.lockedMs = Date.now() - started;
    say(`transaction ended after ${(report.lockedMs / 1000).toFixed(1)} s`);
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
  if (r.conflictsTotal > 0) {
    lines.push(`  REFUSED, nothing undone: ${r.conflictsTotal} row(s) changed after the run:`);
    for (const c of r.conflicts.slice(0, 50)) lines.push(`    ${c.icao24}: ${c.why}`);
    lines.push("  Undo the later run(s) first, or put these rows right by hand.");
  }
  if (r.catches) {
    lines.push(
      `  catches put back exactly: ${r.catches.restored} of ${r.catches.logged} the run wrote`,
    );
    if (r.catches.changedSince > 0) {
      lines.push(`  changed after the run, re-scored instead: ${r.catches.changedSince}`);
    }
    if (r.catches.madeSince > 0) {
      lines.push(`  uploaded after the run, re-scored: ${r.catches.madeSince}`);
    }
    if (r.rescore) lines.push(formatReport(r.rescore, { catchIds: [] }));
  } else if (r.rescore) {
    lines.push(
      "  no catch log for this run: re-scored with the first-of-type refreeze (not exact)",
    );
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
    const began = Date.now();
    const report = await undoRun(db, runId, {
      dryRun: args.includes("--dry-run"),
      onProgress: (m) =>
        console.error(`[${((Date.now() - began) / 1000).toFixed(1).padStart(6)} s] ${m}`),
    });
    console.log(formatUndoReport(report));
    return report.conflictsTotal > 0 ? 3 : 0;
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
