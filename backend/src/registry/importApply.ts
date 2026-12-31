/**
 * The daily registry import, step 2 of 2: the APPLIER. A run is written in
 * two parts, both logged in `registry_change_log` under one run id:
 *
 *   1. THE NO-POINTS PART, first: writes that cannot move anybody's points
 *      (serial, name and registration writes on any plane; inserts, type
 *      fills and type corrections of planes nobody has caught). Short
 *      batched transactions, each with its own change-log lines, no
 *      `FOR UPDATE`: each UPDATE compares the row with what the planner saw
 *      and skips it if it changed, and a type write skips a plane caught
 *      since the plan (it is planned again, as caught, next run).
 *      Idempotent, so a failure half way is safe to re-run.
 *   2. THE POINTS TRANSACTION: every type write on a caught plane, every
 *      change and back-date, every review decision, and ONE targeted
 *      `rescoreCatches({ icao24s, refreezeFirstOfType: true })`, all or
 *      nothing. Only these rows are locked `FOR UPDATE`. Changes are dated
 *      at the transaction's start; catches of a changed hex caught at or
 *      after that instant (uploaded between plan and apply) are re-scored.
 *
 * DRY RUN: the no-points part is counted, not written. The points
 * transaction runs for real and is rolled back, so its numbers (points
 * delta, tier moves, first-of-type grants and clears) are the apply's.
 *
 * BRAKE: a run that would move points on more than `maxCaught` caught planes
 * (any type change on a caught plane, fills and inserts included, and any
 * change of a caught plane; a person's decisions excluded), or write more than
 * `maxRows` rows in all, is refused (nothing written) unless `allowLarge`.
 * A dry run computes the effect anyway and says the real run would be refused.
 *
 * REVIEW EFFECTS (report only) are measured after the points transaction
 * has ended (committed, or rolled back on a dry run), in their own
 * transaction that is always rolled back, one savepoint per review line, so
 * an error there cannot undo a good run or hold the run's locks longer. On a
 * dry run they are therefore measured against the registry as it was, plus
 * the run's own planned type write for the line's plane (replayed inside the
 * line's savepoint).
 */

import { and, gte, inArray, sql } from "drizzle-orm";
import { type RescoreReport, rescoreCatches } from "../catches/rescore.js";
import type { Database } from "../db/client.js";
import {
  REGISTRY_CATCH_LOG_MARKER,
  catches,
  registry,
  registryCatchLog,
  registryChangeLog,
  registryHistory,
} from "../db/schema.js";
import {
  RegistryEntryError,
  type Tx,
  backdateChange,
  changeEntry,
  correctEntry,
} from "./entries.js";
import type { ActionKind, EntryFields, ImportPlan, OurEntry, PlannedAction } from "./importPlan.js";
import { type PaceOptions, type PaceTotals, type Pacer, makePacer } from "./pace.js";
import { UNATTENDED_BY } from "./reviewDecisions.js";

export interface BrakeLimits {
  /** Most caught planes one run may move points on. */
  maxCaught: number;
  /** Most rows one run may write. */
  maxRows: number;
}

export const DEFAULT_BRAKE: BrakeLimits = { maxCaught: 25, maxRows: 2000 };

export interface BrakeCheck {
  tripped: boolean;
  /** Caught planes whose points this run can move (a person's decisions excluded; unattended ones count). */
  caughtPlanes: number;
  rows: number;
  reasons: string[];
}

/** Can this write move a caught plane's points (what the brake counts)? */
const brakeCounts = (a: PlannedAction) =>
  a.caught &&
  (a.kind !== "decision" || a.decision?.by === UNATTENDED_BY) &&
  (a.typeChanged || a.op === "change" || a.op === "backdate");

/**
 * Does this write go in the points transaction? A type write on a caught
 * plane, any change or back-date (catches move between entries), any
 * decision. Serial, name and registration writes never move points, caught
 * or not, and nor does anything on an uncaught plane.
 */
export function inPointsPart(a: PlannedAction): boolean {
  return (
    (a.caught && a.typeChanged) || a.op === "change" || a.op === "backdate" || a.kind === "decision"
  );
}

export function checkBrake(plan: ImportPlan, limits: BrakeLimits = DEFAULT_BRAKE): BrakeCheck {
  const caughtPlanes = plan.actions.filter(brakeCounts).length;
  const rows = plan.actions.length;
  const reasons: string[] = [];
  if (caughtPlanes > limits.maxCaught) {
    reasons.push(
      `it would move points on ${caughtPlanes} caught planes (the limit is ${limits.maxCaught})`,
    );
  }
  if (rows > limits.maxRows) {
    reasons.push(`it would write ${rows} registry rows (the limit is ${limits.maxRows})`);
  }
  return { tripped: reasons.length > 0, caughtPlanes, rows, reasons };
}

export interface ApplyOptions {
  runId: string;
  dryRun?: boolean;
  allowLarge?: boolean;
  limits?: BrakeLimits;
  /** Measure the points effect of taking theirs for each review line (default true). */
  reviewEffects?: boolean;
  /** Most review lines measured (each is one targeted dry-run re-score). */
  reviewEffectLimit?: number;
  /** Rows per no-points transaction (default 1,000 inserts / 500 updates). */
  batchSize?: number;
  /** Called at each stage with a one-line message (the CLI prints it with a clock). */
  onProgress?: (message: string) => void;
  /**
   * Rests between the no-points batches so a large run cannot outrun the
   * database's disk (see pace.ts). On by default; `false` writes flat out.
   */
  pace?: PaceOptions | false;
}

export interface ReviewEffect {
  /** Points delta over the plane's catches if theirs were taken as a correction. */
  pointsDelta: number;
  /** Catches whose points or tier would move. */
  changed: number;
}

export interface ApplyResult {
  runId: string;
  dryRun: boolean;
  /** True when the brake refused (or, on a dry run, would refuse) the run. */
  refused: boolean;
  brake: BrakeCheck;
  /** Rows written per kind (on a dry run: what would be written). */
  written: Record<ActionKind, number>;
  /** Planned rows per part. */
  parts: { noPoints: number; points: number };
  /** Planned rows left alone because they changed after the plan was made. */
  skipped: { icao24: string; why: string }[];
  /** The targeted re-score; null when no caught plane's type moved. */
  rescore: RescoreReport | null;
  rescoredPlanes: string[];
  /** When this run's changes start (the points transaction's start). */
  changesAt: Date | null;
  reviewEffects: Map<string, ReviewEffect>;
  /** Review lines that could be measured, and how many were. */
  reviewEffectsTotal: number;
  reviewEffectsMeasured: number;
  /** Set when measuring failed (the run itself is unaffected). */
  reviewEffectsError?: string;
  logLines: number;
  /**
   * Wall-clock milliseconds per stage. `pointsTx` is how long the points
   * transaction was open, which is how long it held its row locks.
   */
  timings: { noPoints: number; pointsTx: number; reviewEffects: number };
  /** Rests taken between the no-points batches (included in `timings.noPoints`). */
  pace: PaceTotals;
}

class DryRunRollback extends Error {
  constructor() {
    super("dry run: rolled back");
  }
}
class MeasureRollback extends Error {}

/** The planner's columns, as the change log stores them. */
type LoggedEntry = Omit<OurEntry, "icao24"> & { validFrom?: string | null; historyId?: string };
type LogInsert = typeof registryChangeLog.$inferInsert;

const entryJson = (e: Omit<OurEntry, "icao24">) => ({
  registration: e.registration,
  serial: e.serial,
  manufacturerRaw: e.manufacturerRaw,
  modelRaw: e.modelRaw,
  typecode: e.typecode,
  source: e.source,
});

const sameEntry = (a: OurEntry, b: OurEntry) =>
  a.registration === b.registration &&
  a.serial === b.serial &&
  a.manufacturerRaw === b.manufacturerRaw &&
  a.modelRaw === b.modelRaw &&
  a.typecode === b.typecode &&
  a.source === b.source;

const endedReason = (a: PlannedAction) =>
  a.decision
    ? "review decision"
    : a.rules.includes("3b")
      ? "import 3b: new serial"
      : "import 4a: new registration";

/** Rows of a raw `execute`: postgres-js returns an array, PGlite `{ rows }`. */
async function rowsOf<T>(result: Promise<unknown>): Promise<T[]> {
  const r = (await result) as T[] | { rows?: T[] };
  return Array.isArray(r) ? r : (r.rows ?? []);
}

export async function applyPlan(
  db: Database,
  plan: ImportPlan,
  opts: ApplyOptions,
): Promise<ApplyResult> {
  const brake = checkBrake(plan, opts.limits);
  const refused = brake.tripped && !opts.allowLarge;
  const noPoints = plan.actions.filter((a) => !inPointsPart(a));
  const points = plan.actions.filter(inPointsPart);
  const result: ApplyResult = {
    runId: opts.runId,
    dryRun: opts.dryRun ?? false,
    refused,
    brake,
    written: { insert: 0, fill: 0, correction: 0, change: 0, decision: 0 },
    parts: { noPoints: noPoints.length, points: points.length },
    skipped: [],
    rescore: null,
    rescoredPlanes: [],
    changesAt: null,
    reviewEffects: new Map(),
    reviewEffectsTotal: 0,
    reviewEffectsMeasured: 0,
    logLines: 0,
    timings: { noPoints: 0, pointsTx: 0, reviewEffects: 0 },
    pace: { pausedMs: 0, checkpoints: 0 },
  };
  // A refused real run writes nothing and opens no transaction.
  if (refused && !opts.dryRun) return result;
  const real = !opts.dryRun && !refused;
  const say = opts.onProgress ?? (() => {});

  // The re-score logs each catch it writes there (for an exact undo). Refuse
  // now, before the no-points batches commit, not inside the points
  // transaction after they have.
  const [{ present }] = await rowsOf<{ present: boolean }>(
    db.execute(sql`select to_regclass('registry_catch_log') is not null as present`),
  );
  if (!present) {
    throw new Error(
      "registry:import: the table registry_catch_log is missing; apply migration 0017 first",
    );
  }

  // 1. The no-points part: written for real, or only counted.
  let started = Date.now();
  say(
    `no-points part: ${noPoints.length} rows ${real ? "to write in short batches" : "(counted, not written)"}`,
  );
  if (real) {
    const pacer = opts.pace === false ? null : makePacer(db, opts.pace, say);
    await writeNoPoints(db, noPoints, result, opts.batchSize, pacer);
    if (pacer) {
      result.pace = pacer.totals;
      if (pacer.totals.pausedMs > 0) {
        say(
          `no-points part rested ${(pacer.totals.pausedMs / 1000).toFixed(1)} s between batches (${pacer.totals.checkpoints} write-volume checkpoint(s) seen)`,
        );
      }
    }
  } else for (const a of noPoints) result.written[a.kind] += 1;
  result.timings.noPoints = Date.now() - started;

  // 2. The points transaction. Its row locks are held from here to its end,
  //    so nothing that is only for the report runs inside it.
  started = Date.now();
  say(
    `points transaction: ${points.length} rows${real ? "" : " (dry run: rolled back at the end)"}`,
  );
  try {
    await db.transaction(async (tx) => {
      // The pool's 5 s statement ceiling is for the request path; the
      // re-score gets longer, for this transaction only.
      await tx.execute(sql`set local statement_timeout = '600s'`);
      await writePoints(tx, points, result, say);
      if (!real) throw new DryRunRollback();
    });
  } catch (err) {
    if (!(err instanceof DryRunRollback)) throw err;
  }
  result.timings.pointsTx = Date.now() - started;
  say(`points transaction ended after ${(result.timings.pointsTx / 1000).toFixed(1)} s`);

  // 3. Report only: afterwards, in a transaction that never commits. Each
  //    line is its own savepoint, so a lock lasts for one line at most. After
  //    a real run the lines are measured against the registry as written; on
  //    a dry run against the registry as it was (the run's writes were rolled
  //    back) plus the run's planned write for the line's own plane, so only
  //    a line whose device also has ANOTHER plane corrected by this run can
  //    differ, by a first-of-type bonus.
  if (opts.reviewEffects !== false) {
    started = Date.now();
    say("measuring the points effect of the review lines");
    try {
      await db.transaction(async (tx) => {
        await tx.execute(sql`set local statement_timeout = '600s'`);
        await measureSafely(tx, plan, result, opts);
        throw new MeasureRollback();
      });
    } catch (err) {
      if (!(err instanceof MeasureRollback)) {
        result.reviewEffectsError = err instanceof Error ? err.message : String(err);
      }
    }
    result.timings.reviewEffects = Date.now() - started;
    say(
      `measured ${result.reviewEffectsMeasured} of ${result.reviewEffectsTotal} review lines in ${(result.timings.reviewEffects / 1000).toFixed(1)} s`,
    );
  }
  return result;
}

// ── Part 1 ───────────────────────────────────────────────────────────────────

async function writeNoPoints(
  db: Database,
  actions: PlannedAction[],
  result: ApplyResult,
  batchSize?: number,
  pacer: Pacer | null = null,
): Promise<void> {
  // A rest goes between two batches, never after the last one, so a run of
  // one batch is not slowed at all.
  let lastBatchMs: number | null = null;
  await pacer?.start();
  const paced = async (write: () => Promise<void>) => {
    if (pacer && lastBatchMs !== null) await pacer.rest(lastBatchMs);
    const began = Date.now();
    await write();
    lastBatchMs = Date.now() - began;
  };
  const inserts = actions.filter((a) => a.op === "insert");
  const updates = actions.filter((a) => a.op === "update");
  const insertBatch = batchSize ?? 1000;
  const updateBatch = batchSize ?? 500;

  for (let i = 0; i < inserts.length; i += insertBatch) {
    const batch = inserts.slice(i, i + insertBatch);
    await paced(() =>
      db.transaction(async (tx) => {
        const nowCaught = await caughtAmong(
          tx,
          batch.map((a) => a.icao24),
        );
        const go = batch.filter((a) => {
          if (!a.typeChanged || !nowCaught.has(a.icao24)) return true;
          result.skipped.push({
            icao24: a.icao24,
            why: "caught since the plan; planned again next run",
          });
          return false;
        });
        const log = await insertRows(tx, go, result);
        await writeLog(tx, log, result);
      }),
    );
  }

  for (let i = 0; i < updates.length; i += updateBatch) {
    const batch = updates.slice(i, i + updateBatch);
    await paced(() =>
      db.transaction(async (tx) => {
        const done = new Set([
          ...(await batchUpdate(
            tx,
            batch.filter((a) => a.typeChanged),
            true,
          )),
          ...(await batchUpdate(
            tx,
            batch.filter((a) => !a.typeChanged),
            false,
          )),
        ]);
        const log: LogInsert[] = [];
        for (const a of batch) {
          if (!done.has(a.icao24)) {
            result.skipped.push({
              icao24: a.icao24,
              why: "changed or caught since the plan; planned again next run",
            });
            continue;
          }
          log.push(updateLogLine(a, result));
        }
        await writeLog(tx, log, result);
      }),
    );
  }
}

async function caughtAmong(tx: Tx, hexes: string[]): Promise<Set<string>> {
  if (hexes.length === 0) return new Set();
  const rows = await tx
    .selectDistinct({ icao24: catches.icao24 })
    .from(catches)
    .where(inArray(catches.icao24, hexes));
  return new Set(rows.map((r) => r.icao24));
}

/** Insert rows; a hex someone inserted in the meantime is skipped. Returns their log lines. */
async function insertRows(
  tx: Tx,
  batch: PlannedAction[],
  result: ApplyResult,
): Promise<LogInsert[]> {
  if (batch.length === 0) return [];
  const done = await tx
    .insert(registry)
    .values(batch.map((a) => ({ icao24: a.icao24, ...insertFields(a.fields) })))
    .onConflictDoNothing()
    .returning({ icao24: registry.icao24 });
  const ok = new Set(done.map((d) => d.icao24));
  const log: LogInsert[] = [];
  for (const a of batch) {
    if (!ok.has(a.icao24)) {
      result.skipped.push({ icao24: a.icao24, why: "inserted by someone else during the run" });
      continue;
    }
    log.push(logLine(a, result, null, entryJson(insertFields(a.fields))));
  }
  return log;
}

/**
 * One UPDATE ... FROM (VALUES ...) for a batch of fills and corrections.
 * `coalesce(new, old)`: the planner never sets a field to null, so a null in
 * the list means "unchanged". Each row is written only if it still equals
 * what the planner saw (and, with `uncaughtOnly`, has no catches). Returns
 * the hexes written.
 */
async function batchUpdate(
  tx: Tx,
  batch: PlannedAction[],
  uncaughtOnly: boolean,
): Promise<Set<string>> {
  if (batch.length === 0) return new Set();
  const values = sql.join(
    batch.map((a) => {
      const f = a.fields;
      const b = a.before as OurEntry;
      return sql`(${a.icao24}::text, ${f.registration ?? null}::text, ${f.serial ?? null}::text, ${f.manufacturerRaw ?? null}::text, ${f.modelRaw ?? null}::text, ${f.typecode ?? null}::text, ${f.source ?? null}::text, ${b.registration}::text, ${b.serial}::text, ${b.manufacturerRaw}::text, ${b.modelRaw}::text, ${b.typecode}::text, ${b.source}::text)`;
    }),
    sql`, `,
  );
  const guard = uncaughtOnly
    ? sql`and not exists (select 1 from catches c where c.icao24 = v.icao24)`
    : sql``;
  const rows = await rowsOf<{ icao24: string }>(
    tx.execute(sql`
      update registry as r set
        registration = coalesce(v.registration, r.registration),
        serial = coalesce(v.serial, r.serial),
        manufacturer_raw = coalesce(v.manufacturer_raw, r.manufacturer_raw),
        model_raw = coalesce(v.model_raw, r.model_raw),
        typecode = coalesce(v.typecode, r.typecode),
        source = coalesce(v.source, r.source),
        updated_at = now()
      from (values ${values}) as v(icao24, registration, serial, manufacturer_raw, model_raw, typecode, source,
                                   b_registration, b_serial, b_manufacturer_raw, b_model_raw, b_typecode, b_source)
      where r.icao24 = v.icao24
        and r.registration is not distinct from v.b_registration
        and r.serial is not distinct from v.b_serial
        and r.manufacturer_raw is not distinct from v.b_manufacturer_raw
        and r.model_raw is not distinct from v.b_model_raw
        and r.typecode is not distinct from v.b_typecode
        and r.source = v.b_source
        ${guard}
      returning r.icao24`),
  );
  return new Set(rows.map((r) => r.icao24));
}

function logLine(
  a: PlannedAction,
  result: ApplyResult,
  before: LoggedEntry | null,
  after: LoggedEntry,
): LogInsert {
  result.written[a.kind] += 1;
  return {
    runId: result.runId,
    icao24: a.icao24,
    kind: a.kind,
    rule: a.rules.join("+"),
    before,
    after,
  };
}

function updateLogLine(a: PlannedAction, result: ApplyResult): LogInsert {
  const before = a.before as OurEntry;
  return logLine(a, result, entryJson(before), {
    ...entryJson(before),
    ...definedFields(a.fields),
  });
}

async function writeLog(tx: Tx, log: LogInsert[], result: ApplyResult): Promise<void> {
  for (let i = 0; i < log.length; i += 1000) {
    await tx.insert(registryChangeLog).values(log.slice(i, i + 1000));
  }
  result.logLines += log.length;
}

// ── Part 2 ───────────────────────────────────────────────────────────────────

async function writePoints(
  tx: Tx,
  actions: PlannedAction[],
  result: ApplyResult,
  say: (message: string) => void,
): Promise<void> {
  // The transaction's own start: every change of this run is dated here.
  const [{ t }] = await rowsOf<{ t: string }>(
    tx.execute(sql`select to_char(now() at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') as t`),
  );
  const txStart = new Date(t);
  result.changesAt = txStart;
  if (actions.length === 0) return;

  // Lock exactly these rows, and keep only those still as planned.
  const current = new Map<string, OurEntry>();
  const hexes = actions.map((a) => a.icao24);
  for (let i = 0; i < hexes.length; i += 1000) {
    const rows = await tx
      .select({
        icao24: registry.icao24,
        registration: registry.registration,
        serial: registry.serial,
        manufacturerRaw: registry.manufacturerRaw,
        modelRaw: registry.modelRaw,
        typecode: registry.typecode,
        source: registry.source,
      })
      .from(registry)
      .where(inArray(registry.icao24, hexes.slice(i, i + 1000)))
      .for("update");
    for (const r of rows) current.set(r.icao24, r);
  }
  const live: PlannedAction[] = [];
  for (const a of actions) {
    const now = current.get(a.icao24);
    if (a.op === "insert" ? now !== undefined : !now || !a.before || !sameEntry(now, a.before)) {
      result.skipped.push({
        icao24: a.icao24,
        why: "the row changed after the plan was made; left for the next run",
      });
      continue;
    }
    live.push(a);
  }

  const log: LogInsert[] = [];
  log.push(
    ...(await insertRows(
      tx,
      live.filter((a) => a.op === "insert"),
      result,
    )),
  );
  const updates = live.filter((a) => a.op === "update");
  for (let i = 0; i < updates.length; i += 500) {
    const batch = updates.slice(i, i + 500);
    const done = await batchUpdate(tx, batch, false);
    for (const a of batch) {
      if (done.has(a.icao24)) log.push(updateLogLine(a, result));
      else result.skipped.push({ icao24: a.icao24, why: "the row changed during the run" });
    }
  }

  const changedNow: string[] = [];
  const dated = live.filter((x) => x.op === "change" || x.op === "backdate");
  say(
    `locked ${current.size} rows; ${live.length - dated.length} in-place writes done, ${dated.length} changes to write`,
  );
  // The run's own changes are all dated at the transaction's start, so they
  // are written 500 rows a statement. (One at a time, the 2,125 changes of
  // the first production run would have been some 17,000 queries inside this
  // transaction.) Decisions and back-dates carry their own dates and are few.
  const batched = dated.filter((a) => a.op === "change" && !a.decision);
  for (let i = 0; i < batched.length; i += 500) {
    const batch = batched.slice(i, i + 500);
    const done = await batchChange(tx, batch, txStart);
    for (const a of batch) {
      const d = done.get(a.icao24);
      if (!d) {
        result.skipped.push({
          icao24: a.icao24,
          why: "change refused: it would overlap an entry that already starts or ends later",
        });
        continue;
      }
      log.push(
        logLine(
          a,
          result,
          { ...entryJson(a.before as OurEntry), validFrom: d.priorValidFrom },
          {
            ...entryJson(insertFields(a.fields)),
            validFrom: txStart.toISOString(),
            historyId: d.historyId,
          },
        ),
      );
      changedNow.push(a.icao24);
    }
  }
  for (const a of dated.filter((x) => !batched.includes(x))) {
    const before = a.before as OurEntry;
    const at = a.decision ? (a.at as Date) : txStart;
    try {
      if (a.op === "change") {
        const prior = (
          await tx
            .select({ validFrom: registry.validFrom })
            .from(registry)
            .where(inArray(registry.icao24, [a.icao24]))
        )[0];
        const f = insertFields(a.fields);
        await changeEntry(
          tx,
          a.icao24,
          f,
          at,
          endedReason(a),
          new Date(Math.max(Date.now(), at.getTime())),
        );
        const hist = (
          await tx
            .select({ id: registryHistory.id, validTo: registryHistory.validTo })
            .from(registryHistory)
            .where(inArray(registryHistory.icao24, [a.icao24]))
        ).find((h) => h.validTo.getTime() === at.getTime());
        // Undo finds the ended entry by this id. Without it the line would
        // read as a plain field write and be undone only in part.
        if (!hist) {
          throw new Error(
            `change of ${a.icao24}: the ended entry it wrote was not found; nothing committed`,
          );
        }
        log.push(
          logLine(
            a,
            result,
            { ...entryJson(before), validFrom: prior?.validFrom?.toISOString() ?? null },
            { ...entryJson(f), validFrom: at.toISOString(), historyId: hist.id },
          ),
        );
        if (!a.decision) changedNow.push(a.icao24);
      } else {
        const moved = await backdateChange(tx, a.icao24, at);
        log.push(
          logLine(
            a,
            result,
            {
              ...entryJson(before),
              validFrom: moved.previousBoundary.toISOString(),
              historyId: moved.historyId,
            },
            { ...entryJson(before), validFrom: at.toISOString(), historyId: moved.historyId },
          ),
        );
      }
    } catch (err) {
      if (!(err instanceof RegistryEntryError)) throw err;
      result.skipped.push({ icao24: a.icao24, why: err.message });
    }
  }
  await writeLog(tx, log, result);

  // ONE targeted re-score, in this same pass (the refreeze must still see
  // each corrected plane's old type on its catches): caught planes whose
  // type moved in place, decisions (back-dated changes move catches between
  // entries), and changed hexes with a catch at or after the change (caught
  // between the plan and now, scored by the old entry).
  const written = new Set(log.map((l) => l.icao24));
  const rescore = new Set(
    live
      .filter(
        (a) =>
          written.has(a.icao24) &&
          ((a.caught && a.typeChanged && (a.op === "update" || a.op === "insert")) ||
            a.decision !== undefined),
      )
      .map((a) => a.icao24),
  );
  if (changedNow.length > 0) {
    const late = await tx
      .selectDistinct({ icao24: catches.icao24 })
      .from(catches)
      .where(and(inArray(catches.icao24, changedNow), gte(catches.caughtAt, txStart)));
    for (const r of late) rescore.add(r.icao24);
  }
  result.rescoredPlanes = [...rescore];
  // The run's marker in the catch log: with it, undo restores from the log
  // (even an empty one) and never falls back to re-deriving flags.
  await tx.insert(registryCatchLog).values({
    runId: result.runId,
    catchId: REGISTRY_CATCH_LOG_MARKER,
    before: {},
    after: {},
  });
  say(`re-scoring the catches of ${rescore.size} planes`);
  if (rescore.size > 0) {
    result.rescore = await rescoreCatches(tx, {
      icao24s: [...rescore],
      refreezeFirstOfType: true,
      // Each catch's projection before and after, for an exact `registry:undo`.
      logWritesAs: result.runId,
    });
  }
}

/**
 * `changeEntry` for a batch, all dated `at`: end each current row into
 * `registry_history` and overwrite it with the new aircraft, in one
 * statement. The same refusals apply, row by row: a row whose current entry
 * starts at or after `at`, or that has a history row ending after `at`, is
 * left alone and is absent from the result. The caller holds the row locks.
 * `at` is bound as text: postgres.js cannot bind a JS Date in a raw template.
 */
async function batchChange(
  tx: Tx,
  batch: PlannedAction[],
  at: Date,
): Promise<Map<string, { priorValidFrom: string | null; historyId: string }>> {
  if (batch.length === 0) return new Map();
  const values = sql.join(
    batch.map((a) => {
      const f = insertFields(a.fields);
      return sql`(${a.icao24}::text, ${f.registration}::text, ${f.serial}::text, ${f.manufacturerRaw}::text, ${f.modelRaw}::text, ${f.typecode}::text, ${f.source}::text, ${endedReason(a)}::text)`;
    }),
    sql`, `,
  );
  const atText = at.toISOString();
  const rows = await rowsOf<{ icao24: string; prior: Date | string | null; history_id: string }>(
    tx.execute(sql`
      with v(icao24, registration, serial, manufacturer_raw, model_raw, typecode, source, ended_reason) as (
        values ${values}
      ),
      ok as (
        select r.icao24, r.registration, r.serial, r.manufacturer_raw, r.model_raw, r.typecode,
               r.source, r.valid_from, v.ended_reason
        from registry r
        join v on v.icao24 = r.icao24
        where (r.valid_from is null or r.valid_from < ${atText}::timestamptz)
          and not exists (
            select 1 from registry_history h
            where h.icao24 = r.icao24 and h.valid_to > ${atText}::timestamptz
          )
      ),
      hist as (
        insert into registry_history
          (icao24, registration, serial, manufacturer_raw, model_raw, typecode, source,
           valid_from, valid_to, ended_reason)
        select icao24, registration, serial, manufacturer_raw, model_raw, typecode, source,
               valid_from, ${atText}::timestamptz, ended_reason
        from ok
        returning id, icao24
      ),
      upd as (
        update registry as r set
          registration = v.registration,
          serial = v.serial,
          manufacturer_raw = v.manufacturer_raw,
          model_raw = v.model_raw,
          typecode = v.typecode,
          source = v.source,
          valid_from = ${atText}::timestamptz,
          updated_at = now()
        from v
        where r.icao24 = v.icao24 and r.icao24 in (select icao24 from ok)
        returning r.icao24
      )
      select ok.icao24, ok.valid_from as prior, hist.id as history_id
      from ok
      join hist on hist.icao24 = ok.icao24
      join upd on upd.icao24 = ok.icao24`),
  );
  return new Map(
    rows.map((r) => [
      r.icao24,
      {
        priorValidFrom: r.prior === null ? null : new Date(r.prior).toISOString(),
        historyId: r.history_id,
      },
    ]),
  );
}

// ── Review effects (report only) ─────────────────────────────────────────────

/**
 * For each review line, the points effect of taking theirs as a correction,
 * one plane at a time: in a savepoint, set its type to theirs, re-score it
 * as a dry run, read the delta, roll the savepoint back. Errors are kept in
 * the result, never thrown.
 */
async function measureSafely(
  tx: Tx,
  plan: ImportPlan,
  result: ApplyResult,
  opts: ApplyOptions,
): Promise<void> {
  const lines = plan.review.filter(
    (l) => !l.info && l.theirs.typecode !== null && l.theirs.typecode !== l.ours.typecode,
  );
  const limit = opts.reviewEffectLimit ?? 200;
  result.reviewEffectsTotal = lines.length;
  // On a dry run the points transaction was rolled back, so a line whose own
  // plane the run also re-types (a 3f line: FAA wins, tar1090 disagrees) would
  // be measured from the old type. Its planned write is replayed first, inside
  // the line's savepoint, so the delta is "theirs" against what the real run
  // leaves. After a real run the write is already there.
  const planned = new Map<string, string>();
  if (result.dryRun) {
    for (const a of plan.actions) {
      const tc = a.fields.typecode;
      if (a.op === "update" && a.typeChanged && inPointsPart(a) && tc) planned.set(a.icao24, tc);
    }
  }
  try {
    for (const l of lines.slice(0, limit)) {
      try {
        await tx.transaction(async (sp) => {
          const first = planned.get(l.icao24);
          if (first !== undefined) {
            await correctEntry(sp, l.icao24, { typecode: first });
            await rescoreCatches(sp, { icao24s: [l.icao24], refreezeFirstOfType: true });
          }
          await correctEntry(sp, l.icao24, { typecode: l.theirs.typecode });
          const r = await rescoreCatches(sp, {
            icao24s: [l.icao24],
            refreezeFirstOfType: true,
            dryRun: true,
          });
          result.reviewEffects.set(l.icao24, {
            pointsDelta: r.pointsAfter - r.pointsBefore,
            changed: r.changed,
          });
          throw new MeasureRollback();
        });
      } catch (err) {
        if (!(err instanceof MeasureRollback)) throw err;
      }
      result.reviewEffectsMeasured += 1;
    }
  } catch (err) {
    result.reviewEffectsError = err instanceof Error ? err.message : String(err);
  }
}

function insertFields(f: EntryFields) {
  return {
    registration: f.registration ?? null,
    serial: f.serial ?? null,
    manufacturerRaw: f.manufacturerRaw ?? null,
    modelRaw: f.modelRaw ?? null,
    typecode: f.typecode ?? null,
    source: f.source ?? "import",
  };
}

function definedFields(f: EntryFields): Partial<LoggedEntry> {
  const out: Partial<LoggedEntry> = {};
  for (const [k, v] of Object.entries(f)) {
    if (v !== undefined && v !== null) (out as Record<string, unknown>)[k] = v;
  }
  return out;
}
