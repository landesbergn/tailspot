/**
 * Read side of `registry_review_runs`: the newest stored import run, for
 * GET /v1/admin/registry-review.
 *
 * KEEP THIS FILE LIGHT. It is loaded by the API on a 256 MB machine, so it
 * imports drizzle, the schema and the types file and nothing else — never the
 * importer (importPlan, importApply, importReport, importCli) or anything
 * that pulls it in. The write side lives with the importer.
 */

import { desc } from "drizzle-orm";
import type { Database } from "../db/client.js";
import { withDbRetry } from "../db/retry.js";
import { registryReviewRuns } from "../db/schema.js";
import type { RegistryReviewResponse, ReviewRunBody, ReviewRunStatus } from "./reviewRunTypes.js";

/** The read seam for GET /v1/admin/registry-review. */
export interface RegistryReviewStore {
  /** The newest run with its body, and the newest runs without theirs. */
  latest(): Promise<RegistryReviewResponse>;
}

/** How many runs `recent` lists. A month of daily runs. */
const RECENT_RUNS = 30;

/** Postgres `undefined_table`. */
const UNDEFINED_TABLE = "42P01";

/**
 * Is `err` Postgres saying the table is not there? postgres.js and PGlite put
 * the SQLSTATE on `code`; drizzle wraps the driver's error and keeps it as
 * `cause`, so the chain is walked (a few links at most).
 */
function isUndefinedTable(err: unknown): boolean {
  let e = err as { code?: unknown; cause?: unknown } | null | undefined;
  for (let depth = 0; e && typeof e === "object" && depth < 5; depth++) {
    if (e.code === UNDEFINED_TABLE) return true;
    e = e.cause as typeof e;
  }
  return false;
}

export class DrizzleRegistryReviewStore implements RegistryReviewStore {
  constructor(private readonly db: Database) {}

  async latest(): Promise<RegistryReviewResponse> {
    // `run_id` breaks a tie on `created_at`, so both queries agree on which
    // run is the newest.
    const newestFirst = [desc(registryReviewRuns.createdAt), desc(registryReviewRuns.runId)];
    try {
      // Two queries so only ONE body is ever read: a body can be large, and
      // the list needs none of them.
      const newest = await withDbRetry(() =>
        this.db
          .select({ body: registryReviewRuns.body })
          .from(registryReviewRuns)
          .orderBy(...newestFirst)
          .limit(1),
      );
      const recent = await withDbRetry(() =>
        this.db
          .select({
            runId: registryReviewRuns.runId,
            createdAt: registryReviewRuns.createdAt,
            status: registryReviewRuns.status,
            reviewLines: registryReviewRuns.reviewLines,
          })
          .from(registryReviewRuns)
          .orderBy(...newestFirst)
          .limit(RECENT_RUNS),
      );
      return {
        run: (newest[0]?.body as ReviewRunBody | undefined) ?? null,
        recent: recent.map((r) => ({
          runId: r.runId,
          at: r.createdAt.toISOString(),
          status: r.status as ReviewRunStatus,
          reviewLines: r.reviewLines,
        })),
      };
    } catch (err) {
      // Migrations are applied to production by hand, so the API can be
      // deployed before the table exists. That is "no run stored yet", not an
      // error.
      if (isUndefinedTable(err)) return { run: null, recent: [] };
      throw err;
    }
  }
}
