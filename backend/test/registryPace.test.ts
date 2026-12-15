/**
 * Pacing of the import's bulk writes (src/registry/pace.ts): the rest after a
 * batch follows the batch's own duration, a write-volume checkpoint adds a
 * longer rest, and the import rests between its no-points batches only.
 */

import { describe, expect, it } from "vitest";
import type { Database } from "../src/db/client.js";
import { registry } from "../src/db/schema.js";
import { applyPlan } from "../src/registry/importApply.js";
import { planOnly } from "../src/registry/importCli.js";
import type { TarPlane } from "../src/registry/importPlan.js";
import { checkpointReader, makePacer } from "../src/registry/pace.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const noDb = {} as Database;

function recorder(checkpoints: (number | null)[] = []) {
  const slept: number[] = [];
  const said: string[] = [];
  let i = 0;
  return {
    slept,
    said,
    /** How many times the checkpoint count was read. */
    reads: () => i,
    opts: {
      sleep: async (ms: number) => {
        slept.push(ms);
      },
      readCheckpoints: async () => {
        const at = i++;
        return checkpoints.length === 0 ? null : checkpoints[Math.min(at, checkpoints.length - 1)];
      },
    },
  };
}

describe("makePacer", () => {
  it("rests three times as long as the batch took, up to the cap", async () => {
    const r = recorder();
    const pacer = makePacer(noDb, r.opts);
    await pacer.start();
    await pacer.rest(300);
    await pacer.rest(0);
    await pacer.rest(60_000);
    expect(r.slept).toEqual([900, 30_000]);
    expect(pacer.totals).toEqual({ pausedMs: 30_900, checkpoints: 0 });
  });

  it("takes the factor and the cap from its options", async () => {
    const r = recorder();
    const pacer = makePacer(noDb, { ...r.opts, factor: 1, maxPauseMs: 50 });
    await pacer.rest(20);
    await pacer.rest(500);
    expect(r.slept).toEqual([20, 50]);
  });

  it("rests longer when a write-volume checkpoint started since the last batch", async () => {
    // 7 is the baseline read at the start (checkpoints from before the run
    // do not count), then per rest: no change, two more, no change.
    const r = recorder([7, 7, 9, 9]);
    const pacer = makePacer(noDb, r.opts, (m) => r.said.push(m));
    await pacer.start();
    await pacer.rest(100);
    await pacer.rest(100);
    await pacer.rest(100);
    expect(r.slept).toEqual([300, 20_300, 300]);
    expect(pacer.totals.checkpoints).toBe(2);
    expect(r.said).toHaveLength(1);
    expect(r.said[0]).toContain("2 checkpoint(s)");
  });

  it("counts a checkpoint the first batch set off", async () => {
    const r = recorder([3, 4]);
    const pacer = makePacer(noDb, r.opts);
    await pacer.start();
    await pacer.rest(100);
    expect(r.slept).toEqual([20_300]);
    expect(pacer.totals.checkpoints).toBe(1);
  });

  it("keeps its baseline through a reading that failed", async () => {
    const r = recorder([3, null, 4, 4]);
    const pacer = makePacer(noDb, r.opts);
    await pacer.start();
    await pacer.rest(100);
    await pacer.rest(100);
    await pacer.rest(100);
    expect(r.slept).toEqual([300, 20_300, 300]);
    expect(pacer.totals.checkpoints).toBe(1);
  });

  it("falls back to the duration rule when checkpoints cannot be read", async () => {
    const r = recorder([null, null]);
    const pacer = makePacer(noDb, r.opts);
    await pacer.start();
    await pacer.rest(100);
    await pacer.rest(100);
    expect(r.slept).toEqual([300, 300]);
    expect(pacer.totals.checkpoints).toBe(0);
  });
});

describe("checkpointReader", () => {
  it("reads a number or null, and never throws", async () => {
    const db = await makeTestDb();
    const read = checkpointReader(db);
    const first = await read();
    expect(first === null || typeof first === "number").toBe(true);
    // A database without the view stops being asked after the first miss.
    let asked = 0;
    const broken = {
      execute: async () => {
        asked += 1;
        throw new Error('relation "pg_stat_checkpointer" does not exist');
      },
    } as unknown as Database;
    const readBroken = checkpointReader(broken);
    expect(await readBroken()).toBeNull();
    expect(await readBroken()).toBeNull();
    expect(asked).toBe(1);
  });

  it("asks again after a failure that is not a missing view, and says so", async () => {
    let asked = 0;
    const said: string[] = [];
    const flaky = {
      execute: async () => {
        asked += 1;
        if (asked === 1) throw new Error("canceling statement due to statement timeout");
        return [{ n: 12 }];
      },
    } as unknown as Database;
    const read = checkpointReader(flaky, (m) => said.push(m));
    expect(await read()).toBeNull();
    expect(await read()).toBe(12);
    expect(said).toHaveLength(1);
    expect(said[0]).toContain("statement timeout");
  });
});

describe("the import's no-points part", () => {
  const tarOf = (n: number) =>
    new Map(
      Array.from({ length: n }, (_, i): [string, TarPlane] => {
        const icao24 = `4ca${i.toString(16).padStart(3, "0")}`;
        return [icao24, { icao24, registration: `EI-P${i}`, typecode: "A320", military: false }];
      }),
    );

  async function run(n: number, pace: Parameters<typeof applyPlan>[2]["pace"]) {
    const db = await makeTestDb();
    const plan = await planOnly(db, { faa: new Map(), tar: tarOf(n) });
    const result = await applyPlan(db, plan, {
      runId: "pace",
      allowLarge: true,
      batchSize: 2,
      reviewEffects: false,
      pace,
    });
    const rows = await db.select().from(registry);
    return { result, rows };
  }

  it("rests between batches and never after the last one", async () => {
    // 7 inserts in batches of 2 are 4 batches: one reading at the start and
    // one per rest, so 3 rests and 4 readings. A rest after the last batch
    // would be a fifth reading, and would sleep for the checkpoint at the
    // end of the list.
    const r = recorder([1, 1, 2, 2, 3]);
    const { result, rows } = await run(7, { ...r.opts, factor: 0, checkpointPauseMs: 5 });
    expect(r.reads()).toBe(4);
    expect(r.slept).toEqual([5]);
    expect(result.pace).toEqual({ pausedMs: 5, checkpoints: 1 });
    expect(result.written.insert).toBe(7);
    expect(rows).toHaveLength(7);
  });

  it("does not rest at all for a run of one batch", async () => {
    const r = recorder([1, 5]);
    const { result } = await run(2, { ...r.opts, checkpointPauseMs: 5 });
    expect(r.reads()).toBe(1);
    expect(r.slept).toEqual([]);
    expect(result.pace).toEqual({ pausedMs: 0, checkpoints: 0 });
  });

  it("writes the same rows with pacing off", async () => {
    const { result, rows } = await run(5, false);
    expect(rows).toHaveLength(5);
    expect(result.pace).toEqual({ pausedMs: 0, checkpoints: 0 });
  });

  it("a dry run does not rest", async () => {
    const r = recorder([1, 2]);
    const db = await makeTestDb();
    const plan = await planOnly(db, { faa: new Map(), tar: tarOf(7) });
    const result = await applyPlan(db, plan, {
      runId: "pace-dry",
      allowLarge: true,
      dryRun: true,
      batchSize: 2,
      reviewEffects: false,
      pace: r.opts,
    });
    expect(r.reads()).toBe(0);
    expect(r.slept).toEqual([]);
    expect(result.written.insert).toBe(7);
  });
});
