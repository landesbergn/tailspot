/**
 * The whole API with every optional route switched on, plus the list of routes
 * it registered. For tests that must hold for EVERY route, including the one
 * somebody adds next year: they walk `routes` instead of naming paths.
 *
 * `routes` comes from Fastify's own `onRoute` hook, installed on the instance
 * `buildApp` creates. A test file that uses this helper must hoist the
 * `vi.mock("fastify", …)` shown in everyRoute.test.ts.
 */
import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { type BuildAppOptions, buildApp } from "../../src/app.js";
import { DrizzleOvertakenStore } from "../../src/challenges/overtaken.js";
import { PrivatePointsScorer } from "../../src/challenges/scorer.js";
import { DrizzleChallengeStore } from "../../src/challenges/store.js";
import type { Database } from "../../src/db/client.js";
import { DrizzleCatchStore, DrizzleIdentityStore } from "../../src/identity/store.js";
import { DrizzleMetadataStore } from "../../src/metadata/store.js";
import { DrizzleRegistryReviewStore } from "../../src/registry/reviewRunStore.js";
import { DrizzleStreakForgivenessStore } from "../../src/streaks/forgiveness.js";

export const REVIEW_TOKEN = "review-token-0123456789abcdefghijklmnopqrstuv";
export const STATS_ORIGIN = "https://tailspot.app";

/** Options that turn on every route that is registered or answered conditionally. */
export function fullAppOptions(db: Database): BuildAppOptions {
  return {
    identityStore: new DrizzleIdentityStore(db),
    catchStore: new DrizzleCatchStore(db),
    metadataStore: new DrizzleMetadataStore(db),
    challengeStore: new DrizzleChallengeStore(db, new PrivatePointsScorer(db)),
    overtakenStore: new DrizzleOvertakenStore(db, new PrivatePointsScorer(db)),
    streakForgivenessStore: new DrizzleStreakForgivenessStore(db),
    registryReviewStore: new DrizzleRegistryReviewStore(db),
    registryReviewToken: REVIEW_TOKEN,
    challengesEnabled: () => true,
    challengesConfig: { availability: "public", minBuild: 0 },
    sentryHook: {
      secret: "hook-secret-0123456789abcdefghijklmnopqrstuv",
      fireUrl: "https://api.anthropic.com/v1/fire",
      fireToken: "test",
      fetchFn: async () => new Response(null, { status: 200 }),
    },
    provider: {
      name: "stub",
      aircraftInBbox: async () => ({ fetchedAt: Math.floor(Date.now() / 1000), aircraft: [] }),
    },
    routeResolver: { resolve: async () => null },
    feedProbe: async () => ({ status: "ok", source: "organic", provider: "stub" }),
    readyProbe: async () => {
      await db.execute("select 1");
    },
  };
}

export { buildApp };

const SRC = join(dirname(fileURLToPath(import.meta.url)), "../../src");

/** Every `app.get("/path"` and friends written in src, as "GET /path". */
export function routesInSource(): string[] {
  const found: string[] = [];
  for (const file of readdirSync(SRC, { recursive: true, encoding: "utf8" })) {
    if (!file.endsWith(".ts")) continue;
    const text = readFileSync(join(SRC, file), "utf8");
    for (const m of text.matchAll(/\bapp\.(get|post|put|patch|delete)\(\s*"([^"]+)"/g)) {
      found.push(`${m[1]?.toUpperCase()} ${m[2]}`);
    }
  }
  return found;
}
