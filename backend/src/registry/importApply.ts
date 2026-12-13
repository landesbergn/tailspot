/**
 * The daily registry import, step 2 of 2: the APPLIER. Writes a plan from
 * importPlan.ts in ONE transaction, together with its change-log lines
 * (`registry_change_log`) and the targeted re-score of the caught planes
 * whose type moved, so a run lands whole or not at all.
 *
 * DRY RUN: the very same apply and re-score run inside the transaction, the
 * numbers are read, and the transaction is rolled back. There is no second
 * code path to drift from the real one, so the dry run reports exactly what
 * the apply would do (points delta and first-of-type moves included).
 *
 * BRAKE: a run that would correct or change more than `maxCaught` caught
 * planes, or write more than `maxRows` rows in all, is refused (nothing
 * written) unless `allowLarge` is set. A dry run still computes the effect
 * and reports that the real run would be refused.
 *
 * Every planned row is re-read FOR UPDATE inside the transaction and must
 * still match what the planner saw; a row the live feed (or anything else)
 * changed in between is skipped and left for the next run.
 */

import { inArray, sql } from "drizzle-orm";
import { type RescoreReport, rescoreCatches } from "../catches/rescore.js";
import type { Database } from "../db/client.js";
import { registry, registryChangeLog, registryHistory } from "../db/schema.js";
import {
  RegistryEntryError,
  type Tx,
  backdateChange,
  changeEntry,
  correctEntry,
} from "./entries.js";
import type { ActionKind, EntryFields, ImportPlan, OurEntry, PlannedAction } from "./importPlan.js";

export interface BrakeLimits {
  /** Most caught planes one run may correct or change. */
  maxCaught: number;
  /** Most rows one run may write. */
  maxRows: number;
}

export const DEFAULT_BRAKE: BrakeLimits = { maxCaught: 25, maxRows: 2000 };

export interface BrakeCheck {
  tripped: boolean;
  /** Caught planes this run corrects or changes (review decisions excluded: a person answered them). */
  caughtPlanes: number;
  rows: number;
  reasons: string[];
}

export function checkBrake(plan: ImportPlan, limits: BrakeLimits = DEFAULT_BRAKE): BrakeCheck {
  const caughtPlanes = plan.actions.filter(
    (a) => a.caught && (a.kind === "correction" || a.kind === "change"),
  ).length;
  const rows = plan.actions.length;
  const reasons: string[] = [];
  if (caughtPlanes > limits.maxCaught) {
    reasons.push(
      `it would correct or change ${caughtPlanes} caught planes (the limit is ${limits.maxCaught})`,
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
  /** Planned rows left alone because they changed after the plan was made. */
  skipped: { icao24: string; why: string }[];
  /** The targeted re-score; null when no caught plane's type moved. */
  rescore: RescoreReport | null;
  rescoredPlanes: string[];
  reviewEffects: Map<string, ReviewEffect>;
  logLines: number;
}

class DryRunRollback extends Error {
  constructor(readonly result: ApplyResult) {
    super("dry run: rolled back");
  }
}
const SAVEPOINT_ROLLBACK = new Error("review effects: rolled back");

/** The planner's columns, as the change log stores them. */
type LoggedEntry = Omit<OurEntry, "icao24"> & { validFrom?: string | null; historyId?: string };

const entryJson = (e: OurEntry | (Omit<OurEntry, "icao24"> & { icao24?: string })) => ({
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

export async function applyPlan(
  db: Database,
  plan: ImportPlan,
  opts: ApplyOptions,
): Promise<ApplyResult> {
  const brake = checkBrake(plan, opts.limits);
  const refused = brake.tripped && !opts.allowLarge;
  const result: ApplyResult = {
    runId: opts.runId,
    dryRun: opts.dryRun ?? false,
    refused,
    brake,
    written: { insert: 0, fill: 0, correction: 0, change: 0, decision: 0 },
    skipped: [],
    rescore: null,
    rescoredPlanes: [],
    reviewEffects: new Map(),
    logLines: 0,
  };
  // A refused real run writes nothing and opens no transaction.
  if (refused && !opts.dryRun) return result;

  try {
    await db.transaction(async (tx) => {
      // The pool's 5 s statement ceiling is for the request path; a run's
      // batched writes and the re-score get longer, for this transaction only.
      await tx.execute(sql`set local statement_timeout = '600s'`);
      await writePlan(tx, plan, result);
      if (opts.reviewEffects !== false) {
        await measureReviewEffects(tx, plan, result, opts.reviewEffectLimit ?? 500);
      }
      if (opts.dryRun || refused) throw new DryRunRollback(result);
    });
  } catch (err) {
    if (!(err instanceof DryRunRollback)) throw err;
  }
  return result;
}

async function writePlan(tx: Tx, plan: ImportPlan, result: ApplyResult): Promise<void> {
  // 1. Re-read every planned row under a lock; keep only those unchanged.
  const current = new Map<string, OurEntry>();
  const hexes = plan.actions.map((a) => a.icao24);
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
  for (const a of plan.actions) {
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

  const log: (typeof registryChangeLog.$inferInsert)[] = [];
  const logLine = (a: PlannedAction, before: LoggedEntry | null, after: LoggedEntry) => {
    log.push({
      runId: result.runId,
      icao24: a.icao24,
      kind: a.kind,
      rule: a.rules.join("+"),
      before,
      after,
    });
    result.written[a.kind] += 1;
  };

  // 2. Inserts, batched. A row the feed inserted in the meantime is skipped.
  const inserts = live.filter((a) => a.op === "insert");
  for (let i = 0; i < inserts.length; i += 1000) {
    const batch = inserts.slice(i, i + 1000);
    const done = await tx
      .insert(registry)
      .values(batch.map((a) => ({ icao24: a.icao24, ...insertFields(a.fields) })))
      .onConflictDoNothing()
      .returning({ icao24: registry.icao24 });
    const ok = new Set(done.map((d) => d.icao24));
    for (const a of batch) {
      if (!ok.has(a.icao24)) {
        result.skipped.push({ icao24: a.icao24, why: "inserted by someone else during the run" });
        continue;
      }
      logLine(a, null, { ...entryJson({ ...insertFields(a.fields) }) });
    }
  }

  // 3. Fills and corrections, batched: one UPDATE ... FROM (VALUES ...) per
  // 500 rows. coalesce(new, old): the planner never sets a field to null, so
  // a null in the list means "unchanged".
  const updates = live.filter((a) => a.op === "update");
  for (let i = 0; i < updates.length; i += 500) {
    const batch = updates.slice(i, i + 500);
    const values = sql.join(
      batch.map((a) => {
        const f = a.fields;
        return sql`(${a.icao24}::text, ${f.registration ?? null}::text, ${f.serial ?? null}::text, ${f.manufacturerRaw ?? null}::text, ${f.modelRaw ?? null}::text, ${f.typecode ?? null}::text, ${f.source ?? null}::text)`;
      }),
      sql`, `,
    );
    await tx.execute(sql`
      update registry as r set
        registration = coalesce(v.registration, r.registration),
        serial = coalesce(v.serial, r.serial),
        manufacturer_raw = coalesce(v.manufacturer_raw, r.manufacturer_raw),
        model_raw = coalesce(v.model_raw, r.model_raw),
        typecode = coalesce(v.typecode, r.typecode),
        source = coalesce(v.source, r.source),
        updated_at = now()
      from (values ${values}) as v(icao24, registration, serial, manufacturer_raw, model_raw, typecode, source)
      where r.icao24 = v.icao24`);
    for (const a of batch) {
      const before = a.before as OurEntry;
      logLine(a, entryJson(before), { ...entryJson(before), ...definedFields(a.fields) });
    }
  }

  // 4. Changes (end the entry, start a new one) and back-dates, one by one.
  for (const a of live.filter((x) => x.op === "change" || x.op === "backdate")) {
    const before = a.before as OurEntry;
    const at = a.at as Date;
    try {
      if (a.op === "change") {
        const prior = (
          await tx
            .select({ validFrom: registry.validFrom })
            .from(registry)
            .where(inArray(registry.icao24, [a.icao24]))
        )[0];
        const fields = a.fields;
        await changeEntry(
          tx,
          a.icao24,
          {
            registration: fields.registration ?? null,
            serial: fields.serial ?? null,
            manufacturerRaw: fields.manufacturerRaw ?? null,
            modelRaw: fields.modelRaw ?? null,
            typecode: fields.typecode ?? null,
            source: fields.source ?? "import",
          },
          at,
          endedReason(a),
        );
        const hist = (
          await tx
            .select({ id: registryHistory.id, validTo: registryHistory.validTo })
            .from(registryHistory)
            .where(inArray(registryHistory.icao24, [a.icao24]))
        ).find((h) => h.validTo.getTime() === at.getTime());
        logLine(
          a,
          { ...entryJson(before), validFrom: prior?.validFrom?.toISOString() ?? null },
          {
            ...entryJson({
              registration: fields.registration ?? null,
              serial: fields.serial ?? null,
              manufacturerRaw: fields.manufacturerRaw ?? null,
              modelRaw: fields.modelRaw ?? null,
              typecode: fields.typecode ?? null,
              source: fields.source ?? "import",
            }),
            validFrom: at.toISOString(),
            historyId: hist?.id,
          },
        );
      } else {
        const moved = await backdateChange(tx, a.icao24, at);
        logLine(
          a,
          {
            ...entryJson(before),
            validFrom: moved.previousBoundary.toISOString(),
            historyId: moved.historyId,
          },
          { ...entryJson(before), validFrom: at.toISOString(), historyId: moved.historyId },
        );
      }
    } catch (err) {
      if (!(err instanceof RegistryEntryError)) throw err;
      result.skipped.push({ icao24: a.icao24, why: err.message });
    }
  }

  for (let i = 0; i < log.length; i += 1000) {
    await tx.insert(registryChangeLog).values(log.slice(i, i + 1000));
  }
  result.logLines = log.length;

  // 5. One targeted re-score: caught planes whose type moved in place (fills
  // and corrections, inserts of a caught hex), and back-dated changes, which
  // move catches between entries. A change dated now moves nothing.
  const writtenHexes = new Set(log.map((l) => l.icao24));
  const rescoreHexes = live
    .filter(
      (a) =>
        a.caught &&
        writtenHexes.has(a.icao24) &&
        a.typeChanged &&
        (a.op === "update" || a.op === "insert" || a.decision !== undefined),
    )
    .map((a) => a.icao24);
  result.rescoredPlanes = rescoreHexes;
  if (rescoreHexes.length > 0) {
    result.rescore = await rescoreCatches(tx, {
      icao24s: rescoreHexes,
      refreezeFirstOfType: true,
    });
  }
}

/**
 * For each review line, the points effect of taking theirs as a correction:
 * inside a savepoint, set every line's type to theirs, re-score each plane
 * on its own as a dry run, then roll the savepoint back.
 */
async function measureReviewEffects(
  tx: Tx,
  plan: ImportPlan,
  result: ApplyResult,
  limit: number,
): Promise<void> {
  const lines = plan.review
    .filter((l) => !l.info && l.theirs.typecode !== null && l.theirs.typecode !== l.ours.typecode)
    .slice(0, limit);
  if (lines.length === 0) return;
  try {
    await tx.transaction(async (sp) => {
      for (const l of lines) await correctEntry(sp, l.icao24, { typecode: l.theirs.typecode });
      for (const l of lines) {
        const r = await rescoreCatches(sp, {
          icao24s: [l.icao24],
          refreezeFirstOfType: true,
          dryRun: true,
        });
        result.reviewEffects.set(l.icao24, {
          pointsDelta: r.pointsAfter - r.pointsBefore,
          changed: r.changed,
        });
      }
      throw SAVEPOINT_ROLLBACK;
    });
  } catch (err) {
    if (err !== SAVEPOINT_ROLLBACK) throw err;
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
