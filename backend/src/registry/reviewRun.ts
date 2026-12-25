/**
 * The stored copy of an import run (`registry_review_runs`): what a reviewer
 * with no database needs to answer the review list. The importer builds one
 * row per real run and saves it after the registry writes have committed;
 * the API serves the newest at `GET /v1/admin/registry-review`. The shape is
 * in reviewRunTypes.ts.
 *
 * Nothing here goes in a row that names a player: no device id, no catch id,
 * no location, and catch times are cut to the minute.
 */

import { and, desc, eq, inArray, isNotNull, lte, max, min, notInArray, sql } from "drizzle-orm";
import type { Database } from "../db/client.js";
import { catches, registryReviewRuns } from "../db/schema.js";
import type { Tx } from "./entries.js";
import type { ApplyResult, BrakeLimits } from "./importApply.js";
import type { ImportPlan, ReviewLine } from "./importPlan.js";
import { signatureText } from "./reviewDecisions.js";
import {
  REVIEW_RUN_SCHEMA,
  type ReviewCatchEvidence,
  type ReviewDecisionDraft,
  type ReviewEvidence,
  type ReviewRunBody,
  type StoredDecisionOutcome,
  type StoredReviewLine,
} from "./reviewRunTypes.js";

/** Stored runs kept; older ones are deleted as new ones arrive. */
export const REVIEW_RUNS_KEPT = 30;
/** Newest catches stored per review line. */
export const EVIDENCE_RECENT_CATCHES = 10;
/** Distinct callsigns stored per review line. */
export const EVIDENCE_CALLSIGNS = 20;
/** Most characters of a failed run's error message. */
export const FAILED_ERROR_CHARS = 2000;

/** Hexes per `IN (...)` list. */
const IN_CHUNK = 1000;

export interface ReviewRunContext {
  /** When the row is built. */
  now: Date;
  /** The date a ready-made decision line is stamped with (YYYY-MM-DD). */
  today: string;
  /** Typecode → tier, from the typecodes table. */
  rarity: ReadonlyMap<string, string | null>;
  /** Notable hexes (data/notable-airframes.json). */
  notable: ReadonlySet<string>;
  sources: string[];
  /** Hexes that are keys in the decisions file this run read. */
  answered: ReadonlySet<string>;
  /** Per review-line hex, from `loadReviewEvidence`. */
  evidence: ReadonlyMap<string, ReviewEvidence>;
  gitSha: string | null;
  limits: BrakeLimits;
}

const NO_EVIDENCE: ReviewEvidence = {
  firstCaughtAt: null,
  lastCaughtAt: null,
  callsigns: [],
  recent: [],
};

const pair = (x: { registration: string | null; typecode: string | null }) => ({
  registration: x.registration,
  typecode: x.typecode,
});

const theirsPair = (x: ReviewLine["theirs"]) => ({ source: x.source, ...pair(x) });

/** As the report's: a null type, or one with no tier, is "unknown". */
const tierOf = (rarity: ReadonlyMap<string, string | null>, typecode: string | null) =>
  typecode === null ? "unknown" : (rarity.get(typecode) ?? "unknown");

/** The report's `decisionSnippet`, as an object. */
function decisionDraft(l: ReviewLine, today: string, changesAt: Date | null): ReviewDecisionDraft {
  const changeDate = l.info ? (changesAt ?? l.changedAt)?.toISOString() : undefined;
  return {
    ours: pair(l.ours),
    theirs: theirsPair(l.theirs),
    answer: l.info ? "take_theirs_as_change" : "keep_ours",
    ...(changeDate === undefined ? {} : { changeDate }),
    reason: "",
    by: "",
    at: today,
  };
}

/** Why a line has no measured points effect. */
function effectNote(l: ReviewLine, result: ApplyResult): string {
  if (l.info) return "information line";
  if (result.refused) return "the run was refused";
  if (l.theirs.typecode === null || l.theirs.typecode === l.ours.typecode) {
    return "theirs has no different type";
  }
  // Past the cap, or measuring failed part way.
  return "not measured";
}

/** One import run as it is stored. Pure: plan, apply result and what was read for them in. */
export function buildReviewRunBody(
  plan: ImportPlan,
  result: ApplyResult,
  ctx: ReviewRunContext,
): ReviewRunBody {
  const review: StoredReviewLine[] = plan.review.map((l) => {
    const effect = result.reviewEffects.get(l.icao24) ?? null;
    const changedAt = l.info ? (result.changesAt ?? l.changedAt) : l.changedAt;
    const evidence = ctx.evidence.get(l.icao24) ?? NO_EVIDENCE;
    return {
      icao24: l.icao24,
      rule: l.rule,
      info: l.info,
      ours: pair(l.ours),
      theirs: theirsPair(l.theirs),
      tiers: {
        ours: tierOf(ctx.rarity, l.ours.typecode),
        theirs: tierOf(ctx.rarity, l.theirs.typecode),
      },
      catches: l.caught.catches,
      devices: l.caught.devices,
      military: l.military,
      notable: ctx.notable.has(l.icao24),
      owner: l.owner ?? null,
      faa: l.faa ? { code: l.faa.code, aircraft: l.faa.aircraft } : null,
      why: l.why ?? null,
      changedAt: changedAt?.toISOString() ?? null,
      staleDecision: l.staleDecision
        ? {
            answer: l.staleDecision.answer,
            by: l.staleDecision.by,
            at: l.staleDecision.at,
            signature: signatureText(l.staleDecision),
          }
        : null,
      alreadyAnswered: ctx.answered.has(l.icao24),
      effect: effect ? { pointsDelta: effect.pointsDelta, changed: effect.changed } : null,
      effectNote: effect ? null : effectNote(l, result),
      decision: decisionDraft(l, ctx.today, result.changesAt),
      evidence: {
        firstCaughtAt: evidence.firstCaughtAt,
        lastCaughtAt: evidence.lastCaughtAt,
        callsigns: [...evidence.callsigns],
        recent: evidence.recent.map((c) => ({
          callsign: c.callsign,
          caughtAt: c.caughtAt,
          typecode: c.typecode,
          rarity: c.rarity,
        })),
      },
    };
  });

  const skipped = new Set(result.skipped.map((s) => s.icao24));
  const tierMoves = new Map<string, NonNullable<StoredDecisionOutcome["tierMoves"]>>();
  for (const { icao24, ...move } of result.rescore?.tierMoves ?? []) {
    tierMoves.set(icao24, [...(tierMoves.get(icao24) ?? []), move]);
  }
  const outcomes: StoredDecisionOutcome[] = [];
  let quiet = 0;
  for (const d of plan.decisions) {
    if (d.state === "quiet") {
      quiet += 1;
      continue;
    }
    const hex = d.decision.icao24;
    const applied = d.state === "applied";
    outcomes.push({
      icao24: hex,
      answer: d.decision.answer,
      by: d.decision.by,
      at: d.decision.at,
      changeDate: d.decision.changeDate?.toISOString() ?? null,
      ours: pair(d.decision.ours),
      theirs: theirsPair(d.decision.theirs),
      state: d.state,
      why: d.why,
      written: applied ? !result.refused && !result.dryRun && !skipped.has(hex) : null,
      tierMoves: applied ? (tierMoves.get(hex) ?? []) : null,
    });
  }

  const r = result.rescore;
  return {
    schema: REVIEW_RUN_SCHEMA,
    runId: result.runId,
    status: result.refused ? "refused" : "applied",
    at: ctx.now.toISOString(),
    gitSha: ctx.gitSha,
    sources: [...ctx.sources],
    inputs: { ...plan.inputs },
    counts: { ...plan.counts },
    written: { ...result.written },
    brake: {
      tripped: result.brake.tripped,
      caughtPlanes: result.brake.caughtPlanes,
      rows: result.brake.rows,
      reasons: [...result.brake.reasons],
      limits: { maxCaught: ctx.limits.maxCaught, maxRows: ctx.limits.maxRows },
    },
    changesAt: result.changesAt?.toISOString() ?? null,
    // The totals only: the re-score's flag moves and out-of-scope type
    // changes name catches and devices.
    rescore: r
      ? {
          planes: result.rescoredPlanes.length,
          scanned: r.scanned,
          changed: r.changed,
          pointsBefore: r.pointsBefore,
          pointsAfter: r.pointsAfter,
        }
      : null,
    skipped: result.skipped.map((s) => ({ icao24: s.icao24, why: s.why })),
    reviewEffects: {
      total: result.reviewEffectsTotal,
      measured: result.reviewEffectsMeasured,
      error: result.reviewEffectsError ? scrubErrorText(result.reviewEffectsError) : null,
    },
    review,
    decisions: { quiet, outcomes },
  };
}

/** A stored time: ISO, cut to the minute. */
function toMinute(value: Date | string): string {
  const d = new Date(value);
  d.setUTCSeconds(0, 0);
  return d.toISOString();
}

/**
 * What was caught under each hex, for the review lines: the newest catches,
 * the first and last catch time and the callsigns flown. Three statements per
 * 1,000 hexes, however many catches a plane has. Every requested hex is in
 * the result; one with no catch has empty evidence.
 */
export async function loadReviewEvidence(
  db: Database | Tx,
  hexes: readonly string[],
): Promise<Map<string, ReviewEvidence>> {
  const out = new Map<string, ReviewEvidence>();
  for (const hex of hexes) {
    out.set(hex, { firstCaughtAt: null, lastCaughtAt: null, callsigns: [], recent: [] });
  }
  const unique = [...out.keys()];
  for (let i = 0; i < unique.length; i += IN_CHUNK) {
    const chunk = unique.slice(i, i + IN_CHUNK);

    const ranked = db
      .select({
        icao24: catches.icao24,
        callsign: catches.callsign,
        caughtAt: catches.caughtAt,
        typecode: catches.typecode,
        rarity: catches.rarity,
        rn: sql<number>`row_number() over (partition by ${catches.icao24} order by ${catches.caughtAt} desc, ${catches.id} desc)`.as(
          "rn",
        ),
      })
      .from(catches)
      .where(inArray(catches.icao24, chunk))
      .as("ranked");
    const recent = await db
      .select({
        icao24: ranked.icao24,
        callsign: ranked.callsign,
        caughtAt: ranked.caughtAt,
        typecode: ranked.typecode,
        rarity: ranked.rarity,
      })
      .from(ranked)
      .where(lte(ranked.rn, EVIDENCE_RECENT_CATCHES))
      .orderBy(ranked.icao24, ranked.rn);
    for (const c of recent) {
      const line: ReviewCatchEvidence = {
        callsign: c.callsign,
        caughtAt: toMinute(c.caughtAt),
        typecode: c.typecode,
        rarity: c.rarity,
      };
      out.get(c.icao24)?.recent.push(line);
    }

    const spans = await db
      .select({
        icao24: catches.icao24,
        first: min(catches.caughtAt),
        last: max(catches.caughtAt),
      })
      .from(catches)
      .where(inArray(catches.icao24, chunk))
      .groupBy(catches.icao24);
    for (const s of spans) {
      const e = out.get(s.icao24);
      if (!e) continue;
      e.firstCaughtAt = s.first ? toMinute(s.first) : null;
      e.lastCaughtAt = s.last ? toMinute(s.last) : null;
    }

    const flown = await db
      .selectDistinct({ icao24: catches.icao24, callsign: catches.callsign })
      .from(catches)
      .where(and(inArray(catches.icao24, chunk), isNotNull(catches.callsign)))
      .orderBy(catches.icao24, catches.callsign);
    for (const f of flown) {
      const e = out.get(f.icao24);
      if (e && f.callsign) e.callsigns.push(f.callsign);
    }
  }
  for (const e of out.values()) {
    // Sorted here, not by the server: its collation is not ours to rely on.
    e.callsigns = e.callsigns.sort().slice(0, EVIDENCE_CALLSIGNS);
  }
  return out;
}

/** Rows of a raw `execute`: postgres-js returns an array, PGlite `{ rows }`. */
async function rowsOf<T>(result: Promise<unknown>): Promise<T[]> {
  const r = (await result) as T[] | { rows?: T[] };
  return Array.isArray(r) ? r : (r.rows ?? []);
}

/** Is migration 0018 applied? The importer skips saving when it is not. */
export async function reviewRunsTableExists(db: Database | Tx): Promise<boolean> {
  const [row] = await rowsOf<{ present: boolean }>(
    db.execute(sql`select to_regclass('public.registry_review_runs') is not null as present`),
  );
  return row?.present === true;
}

/**
 * Keep the newest `REVIEW_RUNS_KEPT` rows, and the newest applied one however
 * old it is: a week of refused or failed runs must not delete the last
 * review list a reviewer can work from.
 */
async function trimReviewRuns(tx: Tx): Promise<void> {
  const newest = tx
    .select({ runId: registryReviewRuns.runId })
    .from(registryReviewRuns)
    .orderBy(desc(registryReviewRuns.createdAt), desc(registryReviewRuns.runId))
    .limit(REVIEW_RUNS_KEPT);
  const lastApplied = tx
    .select({ runId: registryReviewRuns.runId })
    .from(registryReviewRuns)
    .where(eq(registryReviewRuns.status, "applied"))
    .orderBy(desc(registryReviewRuns.createdAt), desc(registryReviewRuns.runId))
    .limit(1);
  await tx
    .delete(registryReviewRuns)
    .where(
      and(
        notInArray(registryReviewRuns.runId, newest),
        notInArray(registryReviewRuns.runId, lastApplied),
      ),
    );
}

const rowOf = (body: ReviewRunBody) => ({
  runId: body.runId,
  status: body.status,
  reviewLines: body.review?.length ?? 0,
  body,
});

/**
 * Store one run and trim the table, in one transaction. A second save under
 * the same run id replaces the first and counts as the newest.
 */
export async function saveReviewRun(db: Database | Tx, body: ReviewRunBody): Promise<void> {
  const row = rowOf(body);
  await db.transaction(async (tx) => {
    await tx
      .insert(registryReviewRuns)
      .values(row)
      .onConflictDoUpdate({
        target: registryReviewRuns.runId,
        set: {
          status: row.status,
          reviewLines: row.reviewLines,
          body: row.body,
          createdAt: sql`now()`,
        },
      });
    await trimReviewRuns(tx);
  });
}

const UUID = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;

/**
 * An error message made safe to store: drizzle's query errors read
 * "Failed query: <sql>\nparams: <every bound value>", and the re-score binds
 * device ids and catch ids. Everything from "params:" on is dropped, and any
 * uuid left is blanked.
 */
export function scrubErrorText(message: string): string {
  const at = message.indexOf("\nparams:");
  return (at >= 0 ? message.slice(0, at) : message)
    .replace(UUID, "<id>")
    .slice(0, FAILED_ERROR_CHARS);
}

/**
 * What went wrong, for a stored run. For a failed statement that is the
 * database's own message and code (from the error's cause) and the statement
 * without its values.
 */
export function errorText(error: unknown): string {
  if (!(error instanceof Error)) return scrubErrorText(String(error));
  const cause = (error as { cause?: unknown }).cause;
  if (cause instanceof Error && cause !== error) {
    const code = (cause as { code?: unknown }).code;
    const why = typeof code === "string" ? `${cause.message} (${code})` : cause.message;
    return scrubErrorText(`${why}: ${error.message}`);
  }
  return scrubErrorText(error.message);
}

/**
 * Record a run that threw, so the reviewer sees that today's run failed and
 * does not take yesterday's list for today's. It never replaces a row the
 * run already saved: an error after the save leaves the saved list standing.
 */
export async function saveFailedRun(
  db: Database | Tx,
  runId: string,
  error: unknown,
  now: Date,
  gitSha: string | null,
): Promise<void> {
  const body: ReviewRunBody = {
    schema: REVIEW_RUN_SCHEMA,
    runId,
    status: "failed",
    at: now.toISOString(),
    gitSha,
    error: errorText(error),
  };
  await db.transaction(async (tx) => {
    await tx.insert(registryReviewRuns).values(rowOf(body)).onConflictDoNothing();
    await trimReviewRuns(tx);
  });
}
