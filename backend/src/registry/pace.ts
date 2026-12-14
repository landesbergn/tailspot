/**
 * Pacing for the import's bulk writes.
 *
 * The first production run wrote 334,000 rows in 146 s, and a full-size undo
 * rehearsal followed it. The write-ahead log grew faster than the 1 GB
 * database could flush it: Postgres logged "checkpoints are occurring too
 * frequently" for 17 minutes, and during one of those flushes a device
 * sign-up and a streak read both hit the app's 5 s statement timeout. No lock
 * was involved, so a lock watcher saw nothing.
 *
 * So the no-points part rests between its batches:
 *
 *  - after every batch, for `factor` times as long as the batch took (a
 *    database that slows down is given longer rests without being asked), and
 *  - for `checkpointPauseMs` more whenever Postgres has started a checkpoint
 *    because of write volume since the last batch (`num_requested` in
 *    `pg_stat_checkpointer`), which is the signal that the log is outrunning
 *    the disk.
 *
 * A daily run is one or two batches, so pacing costs it nothing. A
 * first-run-sized one takes about four times as long as it did unpaced.
 */
import { sql } from "drizzle-orm";
import type { Database } from "../db/client.js";

export interface PaceOptions {
  /** Rest this many times the batch's own duration (default 3). */
  factor?: number;
  /** Longest rest after one batch for its duration alone (default 30 s). */
  maxPauseMs?: number;
  /** Extra rest when a write-volume checkpoint started (default 20 s). */
  checkpointPauseMs?: number;
  /** For tests: the wait itself. */
  sleep?: (ms: number) => Promise<void>;
  /**
   * For tests: the count of checkpoints Postgres started because of write
   * volume, or null when it cannot be read.
   */
  readCheckpoints?: () => Promise<number | null>;
}

export interface PaceTotals {
  /** Milliseconds spent resting between batches. */
  pausedMs: number;
  /** Write-volume checkpoints seen starting during the run. */
  checkpoints: number;
}

export interface Pacer {
  /** Call between two batches with how long the last one took. */
  rest(batchMs: number): Promise<void>;
  totals: PaceTotals;
}

export const DEFAULT_PACE = { factor: 3, maxPauseMs: 30_000, checkpointPauseMs: 20_000 };

const wait = (ms: number) => new Promise<void>((resolve) => setTimeout(resolve, ms));

/**
 * Checkpoints requested by write volume so far. Postgres 17 has
 * `pg_stat_checkpointer`; anything that lacks it (an older server, the
 * in-process test database) reads as null and only the duration rule applies.
 */
export function checkpointReader(db: Database): () => Promise<number | null> {
  let unavailable = false;
  return async () => {
    if (unavailable) return null;
    try {
      const result = (await db.execute(
        sql`select num_requested::int as n from pg_stat_checkpointer`,
      )) as unknown;
      const rows = Array.isArray(result)
        ? (result as { n: number }[])
        : ((result as { rows?: { n: number }[] }).rows ?? []);
      const n = rows[0]?.n;
      if (typeof n === "number") return n;
    } catch {
      // Fall through: not readable here.
    }
    unavailable = true;
    return null;
  };
}

export function makePacer(
  db: Database,
  opts: PaceOptions = {},
  say: (message: string) => void = () => {},
): Pacer {
  const factor = opts.factor ?? DEFAULT_PACE.factor;
  const maxPauseMs = opts.maxPauseMs ?? DEFAULT_PACE.maxPauseMs;
  const checkpointPauseMs = opts.checkpointPauseMs ?? DEFAULT_PACE.checkpointPauseMs;
  const sleep = opts.sleep ?? wait;
  const read = opts.readCheckpoints ?? checkpointReader(db);
  const totals: PaceTotals = { pausedMs: 0, checkpoints: 0 };
  let seen: number | null | undefined;

  return {
    totals,
    async rest(batchMs: number) {
      let pause = Math.min(Math.max(0, Math.round(batchMs * factor)), maxPauseMs);
      const now = await read();
      if (seen === undefined) {
        // The first reading is the baseline, whatever came before the run.
        seen = now;
      } else if (now !== null && seen !== null && now > seen) {
        totals.checkpoints += now - seen;
        pause += checkpointPauseMs;
        say(
          `the database started a checkpoint for write volume: resting ${(checkpointPauseMs / 1000).toFixed(0)} s more`,
        );
        seen = now;
      } else if (now !== null) {
        seen = now;
      }
      if (pause <= 0) return;
      totals.pausedMs += pause;
      await sleep(pause);
    },
  };
}
