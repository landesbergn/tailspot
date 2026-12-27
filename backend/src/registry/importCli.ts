/**
 * The daily registry import (`npm run registry:import`). See importPlan.ts
 * for the rules, importApply.ts for how a run is written, and
 * backend/README.md, "Daily registry import", for operating it.
 *
 *   npm run registry:import -- --plan-only                     # read and count only: no transaction, no locks
 *   npm run registry:import -- --dry-run                       # download both sources, write nothing
 *   npm run registry:import                                    # download and apply
 *   npm run registry:import -- --faa-dir <dir> --tar1090 <aircraft.csv[.gz]>   # saved copies
 *   npm run registry:import -- --report report.md              # also write the report to a file
 *   npm run registry:import -- --review-out review.json        # the whole review list as JSON (the report shows the first 100); works with --plan-only
 *   npm run registry:import -- --decisions <file>              # another decisions file
 *   npm run registry:import -- --allow-large                   # past the brake (the first run)
 *   npm run registry:import -- --no-pace                       # no rests between bulk-write batches (a throwaway database only)
 *   npm run registry:import -- --max-caught 25 --max-rows 2000 # the brake's limits
 *
 * Reads DATABASE_URL. Exit codes: 0 when it ran (review list or not; it
 * prints NEEDS_REVIEW on its own line when the list is not empty), 3 when the
 * brake refused the run (a dry run exits 3 when the real run would be
 * refused), 1 on any error, including a failed or truncated download, which
 * writes nothing.
 *
 * `--min-faa-rows N` / `--min-tar1090-rows N` lower the truncated-download
 * guards for small fixture files. They are accepted with `--dry-run` or
 * `--plan-only` only.
 */

import { randomUUID } from "node:crypto";
import { writeFileSync } from "node:fs";
import { type Database, closeDb, getDb } from "../db/client.js";
import { downloadFaaRegistry } from "../ingest/faaDownload.js";
import { loadTypecodeMap } from "../ingest/typecodeMap.js";
import { loadNotableSnapshot } from "../notable/directory.js";
import { DRIFT_ACCEPTED_PATH, DRIFT_BASELINE_PATH } from "./driftCli.js";
import {
  type ApplyResult,
  type BrakeLimits,
  DEFAULT_BRAKE,
  applyPlan,
  checkBrake,
  inPointsPart,
} from "./importApply.js";
import {
  downloadTar1090File,
  loadCaught,
  loadDriftCoverage,
  loadEntryDates,
  loadRarities,
  loadRegistrySnapshot,
  readFaaPlanes,
  readTar1090Planes,
} from "./importInput.js";
import {
  type DriftCoverage,
  type FaaPlane,
  type ImportPlan,
  type TarPlane,
  planImport,
} from "./importPlan.js";
import { NEEDS_REVIEW_MARKER, renderImportReport, reviewListJson } from "./importReport.js";
import type { PaceOptions } from "./pace.js";
import {
  REVIEW_DECISIONS_PATH,
  type ReviewDecision,
  loadReviewDecisions,
} from "./reviewDecisions.js";
import {
  type ReviewRunContext,
  buildReviewRunBody,
  loadReviewEvidence,
  reviewRunsTableExists,
  saveFailedRun,
  saveReviewRun,
} from "./reviewRun.js";

export interface ImportRunOptions {
  faa: ReadonlyMap<string, FaaPlane>;
  /** Hexes on more than one MASTER.txt row (see readFaaPlanes). */
  faaAmbiguous?: ReadonlySet<string>;
  tar: ReadonlyMap<string, TarPlane>;
  decisions?: ReadonlyMap<string, ReviewDecision>;
  driftCovered?: DriftCoverage;
  notable?: ReadonlySet<string>;
  sources?: string[];
  runId?: string;
  now?: Date;
  dryRun?: boolean;
  allowLarge?: boolean;
  limits?: BrakeLimits;
  /** Most review lines whose points effect is measured (default 200). */
  reviewEffectLimit?: number;
  /** One line per stage (the CLI prints them with the elapsed time). */
  onProgress?: (message: string) => void;
  /** Rests between the bulk-write batches (see pace.ts); `false` turns them off. */
  pace?: PaceOptions | false;
  /** The commit the run's checkout is at, stored with the review list. */
  gitSha?: string | null;
}

export interface ImportRun {
  plan: ImportPlan;
  result: ApplyResult;
  report: string;
  /** The run was stored for the reviewer (`registry_review_runs`); never on a dry run. */
  reviewRunSaved: boolean;
}

/** Plan, apply (or dry-run) and report one import. Shared by the CLI and the tests. */
export async function runImport(db: Database, opts: ImportRunOptions): Promise<ImportRun> {
  const now = opts.now ?? new Date();
  const plan = await planOnly(db, opts);
  const result = await applyPlan(db, plan, {
    runId: opts.runId ?? randomUUID(),
    dryRun: opts.dryRun,
    allowLarge: opts.allowLarge,
    limits: opts.limits,
    reviewEffectLimit: opts.reviewEffectLimit,
    onProgress: opts.onProgress,
    pace: opts.pace,
  });
  const reportCtx = {
    today: now.toISOString().slice(0, 10),
    rarity: await loadRarities(db),
    notable: opts.notable ?? new Set<string>(),
    sources: opts.sources ?? [],
  };
  const report = renderImportReport(plan, result, reportCtx);
  const reviewRunSaved = opts.dryRun
    ? false
    : await storeReviewRun(db, plan, result, {
        ...reportCtx,
        now,
        answered: new Set(opts.decisions?.keys()),
        gitSha: opts.gitSha ?? null,
        limits: opts.limits ?? DEFAULT_BRAKE,
        say: opts.onProgress ?? (() => {}),
      });
  return { plan, result, report, reviewRunSaved };
}

/**
 * Store a real run (applied, or refused by the brake) for the reviewer, who
 * has no database. It runs after the registry writes have committed, so a
 * failure here is reported and the run carries on. The progress lines reach
 * a public log: counts only, and never the error's text.
 */
async function storeReviewRun(
  db: Database,
  plan: ImportPlan,
  result: ApplyResult,
  ctx: Omit<ReviewRunContext, "evidence"> & { say: (message: string) => void },
): Promise<boolean> {
  const { say, ...rest } = ctx;
  try {
    if (!(await reviewRunsTableExists(db))) {
      say("review list not saved: migration 0018 is not applied");
      return false;
    }
    const evidence = await loadReviewEvidence(
      db,
      plan.review.map((l) => l.icao24),
    );
    await saveReviewRun(db, buildReviewRunBody(plan, result, { ...rest, evidence }));
    say(`saved the review list (${plan.review.length} lines) for the reviewer`);
    return true;
  } catch {
    say("review list not saved: the write failed");
    return false;
  }
}

/** Read the registry and the caught set and plan the import. Reads only. */
export async function planOnly(db: Database, opts: ImportRunOptions): Promise<ImportPlan> {
  const now = opts.now ?? new Date();
  const decisions = opts.decisions ?? new Map();
  const say = opts.onProgress ?? (() => {});
  say("reading the registry and the caught planes");
  const registry = await loadRegistrySnapshot(db);
  const caught = await loadCaught(db);
  const entryDates = await loadEntryDates(db, [...decisions.keys()]);
  const plan = planImport({
    registry,
    faa: opts.faa,
    tar: opts.tar,
    caught,
    decisions,
    entryDates,
    driftCovered: opts.driftCovered,
    faaAmbiguous: opts.faaAmbiguous,
    rarity: await loadRarities(db),
    notable: opts.notable,
    now,
  });
  say(`planned ${plan.actions.length} writes and ${plan.review.length} review lines`);
  return plan;
}

/** What a plan would do, by part and operation. For `--plan-only`. */
export function planCounts(plan: ImportPlan, limits: BrakeLimits = DEFAULT_BRAKE): string {
  const brake = checkBrake(plan, limits);
  const count = (pointsPart: boolean) => {
    const by = new Map<string, number>();
    for (const a of plan.actions) {
      if (inPointsPart(a) !== pointsPart) continue;
      const key = `${a.op}${a.caught ? ", caught" : ""}${a.typeChanged ? ", type changes" : ""}`;
      by.set(key, (by.get(key) ?? 0) + 1);
    }
    return [...by].sort((x, y) => y[1] - x[1]).map(([k, n]) => `  ${n}  ${k}`);
  };
  return [
    "PLAN ONLY: nothing written, no transaction opened.",
    "No-points part (short batches):",
    ...count(false),
    "Points transaction (one transaction, rows locked):",
    ...count(true),
    `Review lines: ${plan.review.filter((l) => !l.info).length}; information lines: ${plan.review.filter((l) => l.info).length}`,
    brake.tripped
      ? `The brake would refuse this run without --allow-large: ${brake.reasons.join("; ")}.`
      : "The brake would let this run through.",
  ].join("\n");
}

function argValue(args: string[], flag: string): string | undefined {
  const i = args.indexOf(flag);
  if (i < 0) return undefined;
  const v = args[i + 1];
  if (v === undefined || v.startsWith("--")) throw new Error(`${flag} needs a value`);
  return v;
}

function numberArg(args: string[], flag: string): number | undefined {
  const v = argValue(args, flag);
  if (v === undefined) return undefined;
  const n = Number(v);
  if (!Number.isInteger(n) || n < 0) throw new Error(`${flag} must be a whole number, got ${v}`);
  return n;
}

const KNOWN_FLAGS = new Set([
  "--dry-run",
  "--plan-only",
  "--allow-large",
  "--no-pace",
  "--faa-dir",
  "--tar1090",
  "--report",
  "--review-out",
  "--decisions",
  "--max-caught",
  "--max-rows",
  "--min-faa-rows",
  "--min-tar1090-rows",
]);

async function main(): Promise<number> {
  const args = process.argv.slice(2);
  for (const a of args) {
    if (a.startsWith("--") && !KNOWN_FLAGS.has(a)) throw new Error(`unknown flag ${a}`);
  }
  const dryRun = args.includes("--dry-run");
  const planOnlyMode = args.includes("--plan-only");
  if (planOnlyMode && (dryRun || args.includes("--report"))) {
    throw new Error("--plan-only prints counts only; it does not take --dry-run or --report");
  }
  const allowLarge = args.includes("--allow-large");
  const reportPath = argValue(args, "--report");
  const reviewOutPath = argValue(args, "--review-out");
  const minFaa = numberArg(args, "--min-faa-rows");
  const minTar = numberArg(args, "--min-tar1090-rows");
  if ((minFaa !== undefined || minTar !== undefined) && !dryRun && !planOnlyMode) {
    throw new Error("--min-faa-rows / --min-tar1090-rows are for fixture files and need --dry-run");
  }
  const limits: BrakeLimits = {
    maxCaught: numberArg(args, "--max-caught") ?? DEFAULT_BRAKE.maxCaught,
    maxRows: numberArg(args, "--max-rows") ?? DEFAULT_BRAKE.maxRows,
  };
  const realRun = !dryRun && !planOnlyMode;
  const gitSha = process.env.GITHUB_SHA || null;
  const inputs = await readInputs().catch(async (err) => {
    // Nothing was written and no run id was printed, but the reviewer should
    // still see that today's run failed. Best effort, and only for a real run.
    if (realRun) {
      try {
        await saveFailedRun(getDb(), randomUUID(), err, new Date(), gitSha);
      } catch {
        // The error thrown below is the run's own.
      } finally {
        await closeDb();
      }
    }
    throw err;
  });
  const { decisions, driftCovered, notable, faa, tar, sources } = inputs;

  /** The repo files and both downloads, read in full before the database is touched. */
  async function readInputs() {
    // Read and check the repo files first: a malformed decision fails before
    // anything is downloaded.
    const decisions = loadReviewDecisions(argValue(args, "--decisions") ?? REVIEW_DECISIONS_PATH);
    const driftCovered = loadDriftCoverage(DRIFT_ACCEPTED_PATH, DRIFT_BASELINE_PATH);
    const notable = new Set(loadNotableSnapshot().keys());

    // A failed or short download throws here, and the run writes nothing.
    const faaDir = argValue(args, "--faa-dir") ?? (await downloadFaaRegistry());
    const faa = await readFaaPlanes(faaDir, loadTypecodeMap(), minFaa);
    const tarPath = argValue(args, "--tar1090") ?? (await downloadTar1090File());
    const tar = await readTar1090Planes(tarPath, minTar);
    const sources = [
      `FAA file, ${faa.rows} rows, ${faa.planes.size} unique Mode S hexes${faa.ambiguous.size ? `, ${faa.ambiguous.size} hexes on more than one row (left alone)` : ""}`,
      `tar1090-db, ${tar.rows} rows, ${tar.planes.size} with a registration or type`,
    ];
    if (minFaa !== undefined || minTar !== undefined) {
      sources.push("download guards lowered for fixture files");
    }
    return { decisions, driftCovered, notable, faa, tar, sources };
  }

  const db = getDb();
  // Printed first, so a run that fails after its no-points part committed
  // can still be found in the change log (and undone).
  const runId = randomUUID();
  console.log(`RUN_ID=${runId}`);
  // Progress goes to stderr with the elapsed time, so a long stage is visible
  // while it runs and the report on stdout stays clean.
  const began = Date.now();
  const onProgress = (message: string) =>
    console.error(`[${((Date.now() - began) / 1000).toFixed(1).padStart(6)} s] ${message}`);
  try {
    const runOpts: ImportRunOptions = {
      runId,
      faa: faa.planes,
      faaAmbiguous: faa.ambiguous,
      tar: tar.planes,
      decisions,
      driftCovered,
      notable,
      sources,
      dryRun,
      allowLarge,
      limits,
      onProgress,
      pace: args.includes("--no-pace") ? false : undefined,
      gitSha,
    };
    const today = new Date().toISOString().slice(0, 10);
    if (planOnlyMode) {
      const plan = await planOnly(db, runOpts);
      if (reviewOutPath) writeFileSync(reviewOutPath, reviewListJson(plan, today));
      console.log(planCounts(plan, limits));
      return 0;
    }
    const run = await runImport(db, runOpts);
    if (reportPath) writeFileSync(reportPath, run.report);
    if (reviewOutPath) writeFileSync(reviewOutPath, reviewListJson(run.plan, today));
    console.log(run.report);
    if (run.plan.review.length > 0) console.log(NEEDS_REVIEW_MARKER);
    if (run.result.refused) {
      console.error(
        `registry:import: refused by the brake: ${run.result.brake.reasons.join("; ")}. Nothing written. Re-run with --allow-large if the numbers are right.`,
      );
      return 3;
    }
    return 0;
  } catch (err) {
    if (realRun) {
      console.error(
        `registry:import: failed. The points transaction was rolled back; writes of the no-points part that had committed are logged under run id ${runId} (re-running the import is safe; \`npm run registry:undo -- --run ${runId}\` takes them back).`,
      );
      // So the reviewer sees that this run failed. Best effort: the error
      // thrown below is the run's own, whatever happens here.
      try {
        await saveFailedRun(db, runId, err, new Date(), gitSha);
        onProgress("recorded the failed run for the reviewer");
      } catch {
        onProgress("failed run not recorded for the reviewer");
      }
    }
    throw err;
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
