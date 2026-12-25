import { sql } from "drizzle-orm";
import type { FastifyInstance } from "fastify";
import { afterEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import type { Database } from "../src/db/client.js";
import { registryReviewRuns } from "../src/db/schema.js";
import { DrizzleRegistryReviewStore } from "../src/registry/reviewRunStore.js";
import { REVIEW_RUN_SCHEMA, type ReviewRunBody } from "../src/registry/reviewRunTypes.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

/**
 * GET /v1/admin/registry-review — the newest stored import run, behind a
 * bearer secret.
 *
 * Asserts the fence (every refusal is the same 404: no token configured, a
 * token too short to count, a wrong one, none, one in the query string), the
 * answer against real rows (empty table, two runs, table not migrated yet),
 * `no-store`, and the per-IP limit taken before the token is looked at.
 */

const TOKEN = "review-token-0123456789abcdefghijklmnopqrstuv"; // 45 characters
const WRONG_TOKEN = "review-token-0123456789abcdefghijklmnopqrstuX"; // same length
const URL = "/v1/admin/registry-review";
const NOT_FOUND = JSON.stringify({ error: "not found" });

function body(runId: string, status: ReviewRunBody["status"], at: string): ReviewRunBody {
  return { schema: REVIEW_RUN_SCHEMA, runId, status, at, gitSha: null, review: [] };
}

describe("GET /v1/admin/registry-review", () => {
  let app: FastifyInstance | undefined;

  afterEach(async () => {
    await app?.close();
    app = undefined;
  });

  /** An app over a fresh PGlite database. `token` is passed as given, `undefined` included. */
  async function build(
    token: string | undefined,
    extra: { logStream?: { write(line: string): void } } = {},
  ): Promise<{ app: FastifyInstance; db: Database }> {
    // A test may build twice; only the newest app is left for afterEach.
    await app?.close();
    const db = await makeTestDb();
    app = await buildApp({
      registryReviewStore: new DrizzleRegistryReviewStore(db),
      registryReviewToken: token,
      // Frozen clock: no token ever refills, so the Nth call is exact.
      rateLimitNow: () => 0,
      ...extra,
    });
    return { app, db };
  }

  const get = (a: FastifyInstance, token?: string, url = URL, ip?: string) =>
    a.inject({
      method: "GET",
      url,
      headers: {
        ...(token === undefined ? {} : { authorization: `Bearer ${token}` }),
        ...(ip === undefined ? {} : { "fly-client-ip": ip }),
      },
    });

  it("404s when no token is configured, whatever the caller sends", async () => {
    const { app } = await build(undefined);
    for (const res of [await get(app), await get(app, TOKEN), await get(app, "")]) {
      expect(res.statusCode).toBe(404);
      expect(res.body).toBe(NOT_FOUND);
    }
    const empty = await build("");
    expect((await get(empty.app, "")).statusCode).toBe(404);
    expect((await get(empty.app)).statusCode).toBe(404);
  });

  it("treats a token under 32 characters as not configured, and says so once without the value", async () => {
    const short = "only-31-characters-long-secret!";
    expect(short).toHaveLength(31);
    const lines: string[] = [];
    const { app } = await build(short, { logStream: { write: (line) => lines.push(line) } });
    const res = await get(app, short);
    expect(res.statusCode).toBe(404);
    expect(res.body).toBe(NOT_FOUND);

    const warnings = lines.filter((l) => l.includes("REGISTRY_REVIEW_TOKEN is too short"));
    expect(warnings).toHaveLength(1);
    expect(lines.join("")).not.toContain(short);
  });

  it("accepts a token of exactly 32 characters", async () => {
    const exact = "x".repeat(32);
    const { app } = await build(exact);
    expect((await get(app, exact)).statusCode).toBe(200);
  });

  it("404s a wrong token, a missing header and a malformed one, byte-identical to the unset-token answer", async () => {
    const unset = await get((await build(undefined)).app, TOKEN);
    const { app } = await build(TOKEN);

    const wrong = await get(app, WRONG_TOKEN);
    const missing = await get(app);
    const prefix = await get(app, TOKEN.slice(0, -1));
    const longer = await get(app, `${TOKEN}x`);
    const basic = await app.inject({
      method: "GET",
      url: URL,
      headers: { authorization: `Basic ${TOKEN}` },
    });
    const bare = await app.inject({ method: "GET", url: URL, headers: { authorization: TOKEN } });

    for (const res of [wrong, missing, prefix, longer, basic, bare]) {
      expect(res.statusCode).toBe(404);
      expect(res.body).toBe(unset.body);
      expect(res.headers["content-type"]).toBe(unset.headers["content-type"]);
      expect(res.headers["www-authenticate"]).toBeUndefined();
    }
    expect(unset.statusCode).toBe(404);
    expect(unset.body).toBe(NOT_FOUND);
  });

  it("does not accept the token in the query string", async () => {
    const { app } = await build(TOKEN);
    for (const url of [`${URL}?token=${TOKEN}`, `${URL}?access_token=${TOKEN}`]) {
      const res = await get(app, undefined, url);
      expect(res.statusCode).toBe(404);
      expect(res.body).toBe(NOT_FOUND);
    }
  });

  it("answers { run: null, recent: [] } with no-store on an empty table", async () => {
    const { app } = await build(TOKEN);
    const res = await get(app, TOKEN);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ run: null, recent: [] });
    expect(res.headers["cache-control"]).toBe("no-store");
  });

  it("serves the newest run's body, and lists the runs newest first without bodies", async () => {
    const { app, db } = await build(TOKEN);
    const older = body("run-older", "applied", "2026-12-22T09:00:00.000Z");
    const newer = body("run-newer", "refused", "2026-12-23T09:00:00.000Z");
    // Inserted newest first, so the order asserted below is the query's.
    await db.insert(registryReviewRuns).values([
      {
        runId: newer.runId,
        createdAt: new Date("2026-12-23T09:00:05.000Z"),
        status: newer.status,
        reviewLines: 7,
        body: newer,
      },
      {
        runId: older.runId,
        createdAt: new Date("2026-12-22T09:00:05.000Z"),
        status: older.status,
        reviewLines: 3,
        body: older,
      },
    ]);

    const res = await get(app, TOKEN);
    expect(res.statusCode).toBe(200);
    expect(res.headers["cache-control"]).toBe("no-store");
    expect(res.json()).toEqual({
      run: newer,
      recent: [
        { runId: "run-newer", at: "2026-12-23T09:00:05.000Z", status: "refused", reviewLines: 7 },
        { runId: "run-older", at: "2026-12-22T09:00:05.000Z", status: "applied", reviewLines: 3 },
      ],
    });
  });

  it("lists at most 30 runs", async () => {
    const { app, db } = await build(TOKEN);
    const day0 = Date.parse("2026-11-01T09:00:00.000Z");
    await db.insert(registryReviewRuns).values(
      Array.from({ length: 32 }, (_, i) => {
        const at = new Date(day0 + i * 86_400_000);
        const runId = `run-${String(i).padStart(2, "0")}`;
        return {
          runId,
          createdAt: at,
          status: "applied",
          reviewLines: i,
          body: body(runId, "applied", at.toISOString()),
        };
      }),
    );
    const json = (await get(app, TOKEN)).json();
    expect(json.run.runId).toBe("run-31");
    expect(json.recent).toHaveLength(30);
    expect(json.recent[0].runId).toBe("run-31");
    expect(json.recent[29].runId).toBe("run-02");
  });

  it("answers run: null when the table has not been migrated yet", async () => {
    const { app, db } = await build(TOKEN);
    await db.execute(sql`drop table registry_review_runs`);
    const res = await get(app, TOKEN);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ run: null, recent: [] });
    expect(res.headers["cache-control"]).toBe("no-store");
  });

  it("500s on any other store failure, and never reads the store for a refused caller", async () => {
    let reads = 0;
    app = await buildApp({
      registryReviewStore: {
        latest: async () => {
          reads++;
          throw new Error("database is down");
        },
      },
      registryReviewToken: TOKEN,
      rateLimitNow: () => 0,
    });
    expect((await get(app, WRONG_TOKEN)).statusCode).toBe(404);
    expect((await get(app)).statusCode).toBe(404);
    expect(reads).toBe(0);
    expect((await get(app, TOKEN)).statusCode).toBe(500);
    expect(reads).toBe(1);
  });

  it("is capped at 30 per 10 min per IP, counted before the token is looked at", async () => {
    const { app } = await build(TOKEN);
    const ip = "203.0.113.7";
    // Wrong-token requests spend the same bucket as right-token ones.
    for (let i = 0; i < 30; i++) {
      const res = await get(app, i % 2 === 0 ? WRONG_TOKEN : TOKEN, URL, ip);
      expect(res.statusCode).toBe(i % 2 === 0 ? 404 : 200);
    }
    const denied = await get(app, TOKEN, URL, ip);
    expect(denied.statusCode).toBe(429);
    expect(denied.json()).toEqual({ error: "rate limited" });
    expect(Number(denied.headers["retry-after"])).toBeGreaterThan(0);
    // A guesser is told the same thing as the real caller.
    expect((await get(app, WRONG_TOKEN, URL, ip)).statusCode).toBe(429);

    // Another address has its own bucket.
    expect((await get(app, TOKEN, URL, "203.0.113.8")).statusCode).toBe(200);
  });
});

describe("REGISTRY_REVIEW_TOKEN", () => {
  let app: FastifyInstance | undefined;
  const saved = process.env.REGISTRY_REVIEW_TOKEN;

  afterEach(async () => {
    await app?.close();
    app = undefined;
    if (saved === undefined) Reflect.deleteProperty(process.env, "REGISTRY_REVIEW_TOKEN");
    else process.env.REGISTRY_REVIEW_TOKEN = saved;
  });

  const store = { latest: async () => ({ run: null, recent: [] }) };
  const get = (a: FastifyInstance) =>
    a.inject({ method: "GET", url: URL, headers: { authorization: `Bearer ${TOKEN}` } });

  it("is the default, trimmed, when no option is passed", async () => {
    process.env.REGISTRY_REVIEW_TOKEN = `  ${TOKEN}\n`;
    app = await buildApp({ registryReviewStore: store });
    expect((await get(app)).statusCode).toBe(200);
  });

  it("loses to an explicitly passed option, undefined included", async () => {
    process.env.REGISTRY_REVIEW_TOKEN = TOKEN;
    app = await buildApp({ registryReviewStore: store, registryReviewToken: undefined });
    expect((await get(app)).statusCode).toBe(404);
    await app.close();
    app = await buildApp({ registryReviewStore: store, registryReviewToken: "y".repeat(40) });
    expect((await get(app)).statusCode).toBe(404);
  });

  it("404s when unset", async () => {
    Reflect.deleteProperty(process.env, "REGISTRY_REVIEW_TOKEN");
    app = await buildApp({ registryReviewStore: store });
    expect((await get(app)).statusCode).toBe(404);
  });
});
