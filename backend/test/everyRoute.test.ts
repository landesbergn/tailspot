/**
 * Two rules every route must keep, checked against the app's own route table so
 * that a route added later is covered without anyone remembering this file.
 *
 *   1. Metered: when the rate limiter refuses, the route answers 429 before it
 *      does anything else. The aircraft, metadata and catch-list routes once
 *      had no limiter at all (API hardening, 2026-09-06).
 *   2. Survives a dropped connection: no single database statement of a GET may
 *      turn into a 500 when its connection dies once. The leaderboard, catches
 *      and devices reads did exactly that on every blip, because only the
 *      metadata store retried (PR #127, Sentry BROKEN-DARKNESS-5055-7).
 */
import type { FastifyInstance } from "fastify";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { catches, registry } from "../src/db/schema.js";
import { RateLimiter } from "../src/identity/rateLimiter.js";
import {
  REVIEW_TOKEN,
  STATS_ORIGIN,
  buildApp,
  fullAppOptions,
  routesInSource,
} from "./helpers/fullApp.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const registered = vi.hoisted(() => ({ routes: [] as { method: string; url: string }[] }));

// Record every route the real app registers. HEAD twins of GET share its handler.
vi.mock("fastify", async (importOriginal) => {
  const real = await importOriginal<typeof import("fastify")>();
  const wrapped = (...args: Parameters<typeof real.default>) => {
    registered.routes.length = 0;
    const app = real.default(...args) as unknown as FastifyInstance;
    app.addHook("onRoute", (route) => {
      for (const method of [route.method].flat()) {
        if (method !== "HEAD") registered.routes.push({ method, url: route.url });
      }
    });
    return app;
  };
  return { ...real, default: wrapped };
});

const name = (r: { method: string; url: string }) => `${r.method} ${r.url}`;
type Method = "GET" | "POST" | "PUT" | "PATCH" | "DELETE";

let app: FastifyInstance | undefined;
afterEach(async () => {
  vi.restoreAllMocks();
  await app?.close();
  app = undefined;
});

describe("every route is metered", () => {
  /** Routes that may answer without a limiter, and why. Keep this short. */
  const EXEMPT: Record<string, string> = {
    "GET /healthz": "Fly's health check: constant answer, no work",
    "GET /readyz": "the uptime monitor; its feed probe goes through the tile cache",
    "GET /v1/stats": "one memoised count for the whole app, at most one query a minute",
  };

  /** Metered, but refuses with the 404 an unknown path gets, so a prober learns nothing. */
  const REFUSES_AS_404 = ["POST /v1/hooks/sentry"];

  it("answers 429 when the limiter refuses, before any other answer", async () => {
    const db = await makeTestDb();
    app = await buildApp(fullAppOptions(db));
    await app.ready();
    const routes = [...registered.routes];

    // A route behind a flag this test forgot to switch on would go unchecked.
    const seen = new Set(routes.map(name));
    expect(routesInSource().length).toBeGreaterThan(20);
    expect(routesInSource().filter((r) => !seen.has(r))).toEqual([]);
    expect(Object.keys(EXEMPT).filter((r) => !seen.has(r))).toEqual([]);

    const take = vi.spyOn(RateLimiter.prototype, "take").mockReturnValue({
      allowed: false,
      retryAfterSeconds: 7,
    });
    const unmetered: string[] = [];
    for (const route of routes) {
      if (name(route) in EXEMPT) continue;
      take.mockClear();
      const res = await app.inject({
        method: route.method as Method,
        url: route.url.replace(/:\w+/g, "x"),
        // An empty JSON body, so no route can fail on parsing first.
        ...(route.method === "GET" || route.method === "DELETE" ? {} : { payload: {} }),
      });
      const refused = REFUSES_AS_404.includes(name(route))
        ? res.statusCode === 404
        : res.statusCode === 429 && res.headers["retry-after"] === "7";
      if (!refused || take.mock.calls.length !== 1) {
        unmetered.push(`${name(route)} answered ${res.statusCode}`);
      }
    }
    expect(unmetered, "take a RateLimiter first, or add the route to EXEMPT with a reason").toEqual(
      [],
    );
  });
});

describe("every GET survives one dropped database connection", () => {
  /** GETs that read no database at all in this setup. */
  const NO_DATABASE = [
    "GET /healthz",
    "GET /v1/aircraft",
    "GET /v1/challenges/config",
    "GET /v1/routes/:callsign",
  ];
  /** Allowed to report the blip: that is the route's whole job. */
  const REPORTS_IT = ["GET /readyz"];

  let statements = 0;
  let failAt = 0;
  let db: Awaited<ReturnType<typeof makeTestDb>>;
  let token = "";
  let challengeId = "";
  let code = "";

  beforeAll(async () => {
    db = await makeTestDb({
      beforeQuery: () => {
        statements += 1;
        if (statements === failAt) {
          throw Object.assign(new Error("write CONNECTION_CLOSED tailspot-db.flycast:5432"), {
            code: "CONNECTION_CLOSED",
          });
        }
      },
    });
    await db.insert(registry).values({ icao24: "a1b2c3", registration: "N1", source: "faa" });
    const setup = await buildApp(fullAppOptions(db));
    const device = (await setup.inject({ method: "POST", url: "/v1/devices", payload: {} })).json();
    token = device.deviceToken;
    const headers = { authorization: `Bearer ${token}` };
    const claim = await setup.inject({
      method: "PUT",
      url: "/v1/devices/me/handle",
      headers,
      payload: { handle: "spotter" },
    });
    expect(claim.statusCode, claim.body).toBe(200);
    const made = await setup.inject({
      method: "POST",
      url: "/v1/challenges",
      headers,
      payload: { name: "Fault test", duration: "24h" },
    });
    expect(made.statusCode, made.body).toBe(201);
    challengeId = made.json().challenge.id;
    code = made.json().challenge.code;
    await db.insert(catches).values({
      catchUuid: "5eed0000-0000-4000-8000-000000000001",
      deviceId: device.deviceId,
      icao24: "a1b2c3",
      points: 10,
      scoringVersion: 5,
      caughtAt: new Date(),
      observerLat: 37.8,
      observerLon: -122.27,
    });
    await setup.close();
  });

  /** A real request for each parameterised or fenced GET. */
  const URLS: Record<string, () => string> = {
    "GET /v1/aircraft": () => "/v1/aircraft?lamin=37&lamax=38&lomin=-123&lomax=-122",
    "GET /v1/challenges/:id": () => `/v1/challenges/${challengeId}`,
    "GET /v1/challenges/:id/log/:handle": () => `/v1/challenges/${challengeId}/log/spotter`,
    "GET /v1/invites/:code": () => `/v1/invites/${code}`,
    "GET /v1/invites/:code/preview": () => `/v1/invites/${code}/preview`,
    "GET /v1/metadata/:icao24": () => "/v1/metadata/a1b2c3",
    "GET /v1/routes/:callsign": () => "/v1/routes/UAL1",
  };

  async function request(route: { method: string; url: string }, url: string, breakAt: number) {
    // A fresh app every time: several routes keep their answer in memory.
    await app?.close();
    app = await buildApp(fullAppOptions(db));
    statements = 0;
    failAt = breakAt;
    const res = await app.inject({
      method: "GET",
      url,
      headers: {
        authorization: `Bearer ${route.url.includes("/admin/") ? REVIEW_TOKEN : token}`,
        origin: STATS_ORIGIN,
      },
    });
    failAt = 0;
    return { status: res.statusCode, body: res.body, statements };
  }

  it("answers the same status whichever statement loses its connection", async () => {
    app = await buildApp(fullAppOptions(db));
    await app.ready();
    const gets = registered.routes.filter((r) => r.method === "GET").map((r) => ({ ...r }));
    const broken: string[] = [];
    const silent: string[] = [];
    for (const route of gets) {
      const variants = [URLS[name(route)]?.() ?? route.url];
      if (route.url === "/v1/leaderboard") variants.push("?window=week", "?window=month");
      for (const variant of variants) {
        const url = variant.startsWith("?") ? route.url + variant : variant;
        const healthy = await request(route, url, 0);
        // A 404 or a 401 would "survive" without reading what it should read.
        expect([200, 404], `${name(route)}: ${healthy.body}`).toContain(healthy.status);
        if (healthy.status === 404) expect(name(route)).toBe("GET /v1/routes/:callsign");
        if (healthy.statements === 0) silent.push(name(route));
        if (REPORTS_IT.includes(name(route))) continue;
        for (let i = 1; i <= healthy.statements; i++) {
          const hurt = await request(route, url, i);
          if (hurt.status !== healthy.status) {
            broken.push(`${url}: ${hurt.status} when statement ${i} is dropped`);
          }
        }
      }
    }
    expect(broken, "wrap the read in withDbRetry (src/db/retry.ts)").toEqual([]);
    // A route that reads nothing here is not being tested by this at all.
    expect(silent.sort()).toEqual(NO_DATABASE);
  }, 60_000);
});
