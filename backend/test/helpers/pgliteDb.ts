/**
 * Hermetic test database: in-process PGlite (WASM Postgres) fronted by the SAME
 * Drizzle schema production uses. No Docker, no external Postgres, no network.
 *
 * Why PGlite (not an in-memory Map fake): the merge query, the upsert
 * ON CONFLICT semantics, and the registry→typecode join all run against REAL
 * Postgres SQL — so the tests exercise the production code paths end to end, not
 * a hand-rolled stand-in that could diverge. PGlite is officially supported by
 * Drizzle (`drizzle-orm/pglite`) and the combo was verified working in vitest
 * before this was built on. (The WP prompt's fallback — an in-memory Map
 * implementing `MetadataStore` — was not needed.)
 *
 * Schema is materialized by replaying the committed drizzle-generated migration
 * SQL, so the test DB and a freshly-migrated production DB are byte-identical.
 */

import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { PGlite } from "@electric-sql/pglite";
import { drizzle } from "drizzle-orm/pglite";
import { afterAll, afterEach, beforeEach } from "vitest";
import type { Database } from "../../src/db/client.js";
import * as schema from "../../src/db/schema.js";

const __dirname = dirname(fileURLToPath(import.meta.url));

export interface TestDbOptions {
  /**
   * Receives every SQL statement Drizzle issues, in order, with its bound
   * parameters. Lets a test assert on statement ORDER (e.g. "the row lock is
   * taken before the count") where PGlite's single session can't exercise real
   * concurrency — and on the PARAMETERS, which is how we catch a JS `Date`
   * interpolated into a raw `sql` template: PGlite serialises one happily while
   * postgres.js crashes on the bind, so the parameter list is the only place
   * that production-only bug is visible from a test.
   */
  onQuery?: (sql: string, params: unknown[]) => void;
  /**
   * Called before each statement (or whole transaction) reaches the database;
   * throw from it and that one fails the way a dropped connection would. The
   * throw happens inside the driver call, so drizzle wraps it exactly as it
   * wraps a real driver error.
   */
  beforeQuery?: () => void;
}

/**
 * Fails any query whose bound parameters production could not send.
 *
 * postgres.js has no column type for a value interpolated into a raw `sql`
 * template, so it cannot serialise a JS `Date` (or any other object) there and
 * throws at bind time. PGlite serialises them without complaint, so a test
 * over PGlite passes while the same query is a 500 in production. That has
 * shipped twice: the weekly leaderboard (PR #134) and the overtaken push
 * (PR #288). Drizzle's typed query builder is not affected: it maps a `Date`
 * to a string through the column before the query is logged, so what reaches
 * this function is exactly what would reach the driver.
 *
 * Running in the logger means every test over this database is checked, with
 * nothing to remember: the throw rejects the query and fails the test. Fix
 * the query by passing `date.toISOString()` with a `::timestamptz` cast.
 */
export function assertDriverSafeParams(query: string, params: unknown[]): void {
  params.forEach((param, index) => {
    if (param === null || typeof param !== "object") return;
    // Bytes are the one object postgres.js binds without a column type.
    if (param instanceof Uint8Array) return;
    const kind = param instanceof Date ? "Date" : (param.constructor?.name ?? "object");
    throw new Error(
      `Query parameter $${index + 1} is a ${kind}. postgres.js cannot bind it in a raw sql template, so this query throws in production although PGlite accepts it. Pass a string (for a time: toISOString() with a ::timestamptz cast). Query: ${query}`,
    );
  });
}

/**
 * A migrated, empty database, saved as PGlite's copy of its data directory.
 *
 * Built once per test file: start an empty PGlite, replay every committed
 * migration, dump the data directory. Each makeTestDb() call then starts its
 * own PGlite from that dump, which skips both initdb and the replay.
 *
 * Why: most suites ask for a fresh database before every test, about 1,300
 * times a run, and building one from nothing was most of the suite's CPU time
 * (2026-12-31: 620 ms a database on an 8-core Mac, against 150 ms from the
 * dump; the whole suite went from 230 s to 86 s there, and to 65 s with
 * the close below). The dump holds exactly what the replay produced in this same
 * process, so a test still sees the schema the committed migrations give.
 * Every database gets its own copy, so nothing is shared between tests.
 *
 * Kept in module scope, which vitest gives each test file separately, so a
 * migration added or edited mid-watch is picked up on the next run.
 */
let migratedDump: Promise<Blob | File> | undefined;

function migratedDataDir(): Promise<Blob | File> {
  migratedDump ??= (async () => {
    const template = new PGlite();
    // Replay EVERY committed migration in filename order so the test schema ==
    // the migrated prod schema. (We replay the raw SQL rather than running
    // drizzle-kit's migrator so the test stays offline and deterministic.)
    // drizzle splits statements on `--> statement-breakpoint`.
    const migrationsDir = join(__dirname, "../../drizzle");
    const migrationFiles = readdirSync(migrationsDir)
      .filter((f) => f.endsWith(".sql"))
      .sort(); // 0000_, 0001_, … apply in lexical order, which is chronological.
    for (const file of migrationFiles) {
      const sqlText = readFileSync(join(migrationsDir, file), "utf8");
      for (const stmt of sqlText.split("--> statement-breakpoint")) {
        const trimmed = stmt.trim();
        if (trimmed !== "") await template.exec(trimmed);
      }
    }
    // "none": the dump never leaves this process, so compressing it would
    // only cost time on both ends.
    const dump = await template.dumpDataDir("none");
    await template.close();
    return dump;
  })();
  return migratedDump;
}

/**
 * Every database this helper hands out is closed when its owner is done: one
 * made during a test (or its beforeEach) after that test, one made in a
 * beforeAll or at import after the file.
 *
 * Why: nothing used to close them, and each holds its own WASM Postgres
 * memory. One file with 50 tests peaked near 4 GB (2026-12-31). That was
 * survivable while a database took seconds to build; once they came from the
 * snapshot, four workers reached their peaks together and the Linux runner
 * killed the run (exit 143, first CI run of PR #556). With the close the
 * same file peaks under 2 GB and the suite is quicker again (86 s -> 65 s).
 *
 * These hooks are registered when a test file imports this module, so they
 * sit on the file's root suite: the beforeEach runs before the file's own,
 * the afterEach after the file's own. A test that kept using one database
 * across several tests would have to make it in a beforeAll; making it
 * lazily inside a test gets it closed under the next test, which fails
 * loudly ("PGlite is closed"), not quietly.
 */
let inTest = false;
const openedInTest: PGlite[] = [];
const openedOutsideTests: PGlite[] = [];

async function closeAll(clients: PGlite[]): Promise<void> {
  for (const client of clients.splice(0)) {
    if (!client.closed) await client.close();
  }
}

beforeEach(() => {
  inTest = true;
});
afterEach(async () => {
  inTest = false;
  await closeAll(openedInTest);
});
afterAll(async () => {
  await closeAll(openedOutsideTests);
});

/** Build a fresh PGlite-backed Drizzle handle with the schema applied. */
export async function makeTestDb(options: TestDbOptions = {}): Promise<Database> {
  const client = new PGlite({ loadDataDir: await migratedDataDir() });
  (inTest ? openedInTest : openedOutsideTests).push(client);
  const beforeQuery = options.beforeQuery;
  if (beforeQuery) {
    for (const method of ["query", "transaction"] as const) {
      const real = client[method].bind(client) as (...args: unknown[]) => Promise<unknown>;
      Object.assign(client, {
        [method]: async (...args: unknown[]) => {
          beforeQuery();
          return real(...args);
        },
      });
    }
  }
  // The Drizzle PGlite driver's type doesn't structurally match the postgres-js
  // `Database` type, but both satisfy the query surface the store/ingest use.
  // The logger is ALWAYS installed, because it is also the guard below.
  const onQuery = options.onQuery;
  const logger = {
    logQuery: (query: string, params: unknown[]) => {
      assertDriverSafeParams(query, params);
      onQuery?.(query, params);
    },
  };
  return drizzle(client, { schema, logger }) as unknown as Database;
}
