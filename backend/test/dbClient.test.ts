/**
 * The production database client's own settings, and the rule that a command
 * that opens the pool closes it.
 */
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { Sql } from "postgres";
import { afterEach, describe, expect, it, vi } from "vitest";
import { closeDb, getDb } from "../src/db/client.js";

afterEach(async () => {
  await closeDb();
  vi.unstubAllEnvs();
});

describe("getDb pool options", () => {
  // postgres.js connects on the first query, so nothing is contacted here.
  it("gives connections up before Fly's proxy drops them, and bounds every wait", () => {
    vi.stubEnv("DATABASE_URL", "postgres://u:p@127.0.0.1:1/none");
    const { options } = (getDb() as unknown as { $client: Sql }).$client;
    // The library's default is null: idle connections are kept for ever, the
    // proxy closes them, and the next query is a CONNECTION_CLOSED 500 (PR #123).
    expect(options.idle_timeout).toBeGreaterThan(0);
    expect(options.idle_timeout).toBeLessThanOrEqual(60);
    expect(options.max_lifetime).toBeGreaterThan(0);
    expect(options.max_lifetime).toBeLessThanOrEqual(600);
    expect(options.connect_timeout).toBeLessThanOrEqual(10);
    // A query with no ceiling holds its pool slot (API hardening, 2026-09-06).
    const statementTimeout = Number(options.connection.statement_timeout);
    expect(statementTimeout).toBeGreaterThan(0);
    expect(statementTimeout).toBeLessThanOrEqual(10_000);
  });
});

describe("one-shot commands", () => {
  // The rescore command printed its report and then hung, because the open pool
  // kept the process alive (PR #81). Read from the source, not run: every one
  // of these writes to a real database.
  const src = join(dirname(fileURLToPath(import.meta.url)), "../src");
  const commands = readdirSync(src, { recursive: true, encoding: "utf8" })
    .filter((f) => f.endsWith(".ts"))
    .map((f) => ({ file: f, text: readFileSync(join(src, f), "utf8") }))
    .filter(({ text }) => text.includes("process.argv[1]") && /\bgetDb\(\)/.test(text));

  it("finds them", () => {
    expect(commands.map((c) => c.file)).toContain(join("catches", "rescore.ts"));
    expect(commands.length).toBeGreaterThan(8);
  });

  it.each(commands)("$file closes the pool on every way out", ({ text }) => {
    expect(text).toMatch(/finally\s*\{[^}]*await closeDb\(\)|\.finally\(closeDb\)/);
  });
});
