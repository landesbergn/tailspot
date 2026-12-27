/**
 * The backend's half of the cross-language API contract in `contracts/` at the
 * repo root (see contracts/README.md). The app's half is
 * ios/Tailspot/TailspotTests/APIContractTests.swift.
 *
 * Requests: every file in `contracts/requests/` is a body the app's real
 * encoders produced (the Swift test fails if the app stops producing it). Each
 * one is sent here to the real route and must get a 2xx. This is the check
 * that would have caught the catch uploads that 422'd on a nil pose and on a
 * missing callsign while both sides' own tests were green.
 *
 * Responses: every file in `contracts/responses/` is a reply recorded here
 * from the real routes, null-heavy cases included. The live reply must still
 * equal the committed file, and the Swift test decodes each file with the
 * app's real decoder. So a server-side shape change fails here until the file
 * is re-recorded on purpose, and the re-recorded file then has to decode in
 * the app.
 *
 * Re-record the response files after an intended change:
 *   UPDATE_CONTRACTS=1 npx vitest run test/contracts.test.ts
 *
 * Nothing here is skipped quietly: a request file with no route, a route with
 * no request file, a missing response file and a leftover response file all
 * fail.
 */
import { existsSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from "node:fs";
import { dirname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { eq } from "drizzle-orm";
import type { FastifyInstance } from "fastify";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { PrivatePointsScorer } from "../src/challenges/scorer.js";
import { DrizzleChallengeStore } from "../src/challenges/store.js";
import type { Database } from "../src/db/client.js";
import { catches, devices, registry, typecodes } from "../src/db/schema.js";
import { DrizzleCatchStore, DrizzleIdentityStore } from "../src/identity/store.js";
import { DrizzleMetadataStore } from "../src/metadata/store.js";
import { NotableDirectory } from "../src/notable/directory.js";
import { makeNotable } from "../src/notable/mapping.js";
import type { AircraftRoute, NormalizedAircraft } from "../src/providers/types.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const here = dirname(fileURLToPath(import.meta.url));
const CONTRACTS_DIR = resolve(here, "../../contracts");
const REQUESTS_DIR = join(CONTRACTS_DIR, "requests");
const RESPONSES_DIR = join(CONTRACTS_DIR, "responses");

const UPDATE = process.env.UPDATE_CONTRACTS === "1";
const RERECORD = "UPDATE_CONTRACTS=1 npx vitest run test/contracts.test.ts";

/**
 * The server clock for every contract run. The Swift test pins the same
 * instant (`now` in APIContractTests.swift): the scheduled challenge request
 * starts 24 hours after it.
 */
const CONTRACT_NOW = Date.UTC(2026, 8, 15, 12, 0, 0) / 1000; // Tue 2026-09-15T12:00Z

/** The airframe the "full" upload catches: in the registry, and notable. */
const KNOWN_ICAO = "a1b2c3";
/** In the registry with no typecode: the sparse metadata case. */
const SPARSE_ICAO = "cccccc";
/** The uuid the app's guess re-credit request names in its path. */
const RECREDIT_UUID = "c0000000-0000-4000-8000-000000000003";

const ROUTE: AircraftRoute = {
  originIcao: "KSFO",
  destIcao: "EGLL",
  originIata: "SFO",
  destIata: "LHR",
  originName: "San Francisco International Airport",
  destName: "London Heathrow Airport",
  confidence: "high",
};

function jsonFiles(dir: string): string[] {
  if (!existsSync(dir)) return [];
  return readdirSync(dir)
    .filter((f) => f.endsWith(".json"))
    .sort();
}

function readRequest(name: string): Record<string, unknown> {
  const path = join(REQUESTS_DIR, name);
  if (!existsSync(path)) {
    throw new Error(
      `contracts/requests/${name} is missing. The app's encoders write it: run the Swift suite APIContractTests with TEST_RUNNER_UPDATE_CONTRACTS=1 and commit the file.`,
    );
  }
  return JSON.parse(readFileSync(path, "utf8")) as Record<string, unknown>;
}

// ── One world per describe: the real app over a fresh PGlite database ────────

interface Device {
  deviceId: string;
  token: string;
}

interface World {
  app: FastifyInstance;
  db: Database;
  /** Move the server clock forward. */
  advance(seconds: number): void;
  nowDate(): Date;
  register(handle?: string): Promise<{ device: Device; body: unknown }>;
  auth(device: Device): Record<string, string>;
  seedCatch(
    deviceId: string,
    points: number,
    caughtAt: Date,
    airframe?: { typecode: string | null; rarity: string | null },
  ): Promise<void>;
}

async function makeWorld(): Promise<World> {
  let nowSec = CONTRACT_NOW;
  let deviceSeq = 0;
  let catchSeq = 0;
  const ips = new Map<string, string>();

  const db = await makeTestDb();
  await db.insert(typecodes).values({
    typecode: "B738",
    manufacturer: "Boeing",
    model: "737-800",
    type: "narrow",
    rarity: "rare",
  });
  await db.insert(registry).values([
    {
      icao24: KNOWN_ICAO,
      registration: "N12345",
      manufacturerRaw: "BOEING",
      modelRaw: "737-800",
      typecode: "B738",
      source: "faa",
    },
    {
      icao24: SPARSE_ICAO,
      registration: null,
      manufacturerRaw: null,
      modelRaw: null,
      typecode: null,
      source: "faa",
    },
  ]);

  const planes: NormalizedAircraft[] = [
    {
      icao24: KNOWN_ICAO,
      callsign: "UAL123",
      originCountry: "United States",
      longitude: -122.35,
      latitude: 37.75,
      altitudeMeters: 3000,
      velocityMps: 200,
      trackDeg: 90,
      verticalRateMps: -3.5,
      onGround: false,
      positionTimestamp: CONTRACT_NOW - 2,
      typecode: "B738",
      registration: "N12345",
      category: "A3",
    },
    {
      // Everything the feed may leave out, left out (military MLAT, say).
      icao24: "ae01ce",
      callsign: null,
      originCountry: null,
      longitude: -122.3,
      latitude: 37.8,
      altitudeMeters: 9000,
      velocityMps: null,
      trackDeg: null,
      onGround: false,
      positionTimestamp: null,
    },
  ];

  const app = await buildApp({
    identityStore: new DrizzleIdentityStore(db),
    catchStore: new DrizzleCatchStore(db),
    metadataStore: new DrizzleMetadataStore(db),
    challengeStore: new DrizzleChallengeStore(db, new PrivatePointsScorer(db)),
    challengesEnabled: () => true,
    challengesConfig: { availability: "testflight", minBuild: 95 },
    notableDirectory: new NotableDirectory(
      new Map([[KNOWN_ICAO, makeNotable("celebrity", "Test Person")]]),
    ),
    provider: {
      name: "contract-stub",
      aircraftInBbox: async () => ({
        fetchedAt: CONTRACT_NOW,
        aircraft: planes.map((p) => ({ ...p })),
      }),
    },
    cacheConfig: { ttlSeconds: 10, staleMaxSeconds: 60, tileSizeDeg: 0.25 },
    routeEnricher: {
      enrich(aircraft) {
        for (const a of aircraft) if (a.callsign === "UAL123") a.route = { ...ROUTE };
      },
    },
    routeResolver: {
      resolve: async (callsign) => (callsign === "UAL123" ? { ...ROUTE } : null),
    },
    streakForgivenessStore: {
      listDays: async () => [{ day: "2026-09-14", reason: "FAA ground stop" }],
    },
    nowSeconds: () => nowSec,
    now: () => nowSec * 1000,
    rateLimitNow: () => nowSec * 1000,
  });

  const auth = (device: Device) => ({
    authorization: `Bearer ${device.token}`,
    "fly-client-ip": ips.get(device.deviceId) ?? "10.9.0.1",
  });

  return {
    app,
    db,
    advance(seconds) {
      nowSec += seconds;
    },
    nowDate: () => new Date(nowSec * 1000),
    auth,
    async register(handle) {
      deviceSeq += 1;
      const ip = `10.9.0.${deviceSeq}`;
      const res = await app.inject({
        method: "POST",
        url: "/v1/devices",
        headers: { "fly-client-ip": ip },
        payload: {},
      });
      expect(res.statusCode, res.body).toBe(201);
      const body = res.json() as { deviceId: string; deviceToken: string };
      const device = { deviceId: body.deviceId, token: body.deviceToken };
      ips.set(device.deviceId, ip);
      if (handle !== undefined) {
        const claim = await app.inject({
          method: "PUT",
          url: "/v1/devices/me/handle",
          headers: auth(device),
          payload: { handle },
        });
        expect(claim.statusCode, claim.body).toBe(200);
      }
      return { device, body };
    },
    async seedCatch(deviceId, points, caughtAt, airframe = { typecode: "B738", rarity: "rare" }) {
      catchSeq += 1;
      await db.insert(catches).values({
        catchUuid: `5eed0000-0000-4000-8000-${catchSeq.toString(16).padStart(12, "0")}`,
        deviceId,
        icao24: (0xb00000 + catchSeq).toString(16),
        callsign: "UAL184",
        typecode: airframe.typecode,
        rarity: airframe.rarity,
        points,
        scoringVersion: 5,
        firstOfType: false,
        guessKind: null,
        guessValue: null,
        guessCorrect: false,
        caughtAt,
        createdAt: caughtAt,
        observerLat: 37.8,
        observerLon: -122.27,
        headingDeg: 90,
        elevationDeg: 20,
        headingAccuracyDeg: 5,
        aircraftLat: 37.9,
        aircraftLon: -122.2,
        aircraftAltitudeMeters: 3000,
        aircraftPositionTimestamp: caughtAt,
        validation: { verdict: "plausible" },
      });
    },
  };
}

/** A catch the 1.1.0 to 1.2.2 clients uploaded before its guess resolved. */
async function seedRecreditCatch(world: World, device: Device): Promise<void> {
  const res = await world.app.inject({
    method: "POST",
    url: "/v1/catches",
    headers: world.auth(device),
    payload: {
      ...readRequest("catch-upload-minimal.json"),
      catchUuid: RECREDIT_UUID,
      icao24: KNOWN_ICAO,
      callsign: "UAL123",
    },
  });
  expect(res.statusCode, res.body).toBe(201);
  // The row's created_at defaults to the wall clock, which is after the
  // re-credit cutover. Pin it to the contract clock, which is before.
  await world.db
    .update(catches)
    .set({ createdAt: world.nowDate() })
    .where(eq(catches.catchUuid, RECREDIT_UUID));
}

// ── Requests: what the app sends, the server accepts ─────────────────────────

interface RequestRoute {
  method: "POST" | "PUT";
  url: string;
  /** The device's state before the request. Default: registered, with a handle. */
  handle?: "none";
  prepare?: (world: World, device: Device) => Promise<void>;
  /** Extra proof the server understood the body, beyond a 2xx. */
  check?: (reply: Record<string, unknown>) => void;
}

const REQUEST_ROUTES: Record<string, RequestRoute> = {
  "catch-upload-minimal.json": { method: "POST", url: "/v1/catches" },
  "catch-upload-full.json": {
    method: "POST",
    url: "/v1/catches",
    check: (reply) => {
      // The guess and the notable claim were read, not ignored.
      expect(reply.guessCorrect).toBe(true);
      expect(reply.notable).not.toBeNull();
    },
  },
  "handle-claim.json": { method: "PUT", url: "/v1/devices/me/handle", handle: "none" },
  "challenge-create-now.json": { method: "POST", url: "/v1/challenges" },
  "challenge-create-scheduled.json": {
    method: "POST",
    url: "/v1/challenges",
    check: (reply) => {
      expect((reply.challenge as { status: string }).status).toBe("upcoming");
    },
  },
  "push-token-register.json": { method: "POST", url: "/v1/devices/push-token" },
  "guess-recredit.json": {
    method: "POST",
    url: `/v1/catches/${RECREDIT_UUID}/guess`,
    prepare: seedRecreditCatch,
    check: (reply) => {
      expect(reply.applied).toBe(true);
    },
  },
};

describe("API contract: the server accepts every request body the app sends", () => {
  let world: World;

  beforeAll(async () => {
    world = await makeWorld();
  });

  afterAll(async () => {
    await world.app.close();
  });

  it("every file in contracts/requests maps to a route, and every route has its file", () => {
    const files = jsonFiles(REQUESTS_DIR);
    expect(files.length, "contracts/requests is empty or missing").toBeGreaterThan(0);
    const mapped = Object.keys(REQUEST_ROUTES).sort();
    expect(
      files,
      "contracts/requests and REQUEST_ROUTES list different files. A request file needs a route here, and a route needs its file from the Swift test.",
    ).toEqual(mapped);
  });

  for (const [index, [name, route]] of Object.entries(REQUEST_ROUTES).entries()) {
    it(`${route.method} ${route.url} accepts ${name}`, async () => {
      const body = readRequest(name);
      const handle = route.handle === "none" ? undefined : `contract_req_${index}`;
      const { device } = await world.register(handle);
      await route.prepare?.(world, device);

      const res = await world.app.inject({
        method: route.method,
        url: route.url,
        headers: world.auth(device),
        payload: body,
      });
      expect(
        res.statusCode >= 200 && res.statusCode < 300,
        `The server answered ${res.statusCode} ${res.body} to contracts/requests/${name}, a body the app really sends. Make the route accept it (shipped apps keep sending it), or change the app and re-record the file.`,
      ).toBe(true);
      if (route.check) route.check(res.statusCode === 204 ? {} : res.json());
    });
  }
});

// ── Responses: what the server sends, recorded for the app to decode ─────────

type Json = null | boolean | number | string | Json[] | { [key: string]: Json };

/**
 * Replace values that differ from run to run with fixed ones. Values are
 * replaced, never removed, and a null stays a null, so the recorded shape is
 * exactly the shape the server sent.
 */
function normalise(value: Json, replacements: Map<string, string>, key?: string): Json {
  if (typeof value === "string") {
    if (key === "catchId") return "00000000-0000-4000-8000-00000000ca7c";
    let out = value;
    for (const [from, to] of replacements) out = out.split(from).join(to);
    return out;
  }
  if (Array.isArray(value)) {
    // Handle suggestions are random words: keep how many, fix what they say.
    if (key === "suggestions") return value.map((_, i) => `Suggestion${i + 1}`);
    return value.map((v) => normalise(v, replacements, key));
  }
  if (value !== null && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([k, v]) => [k, normalise(v, replacements, k)]),
    );
  }
  return value;
}

describe("API contract: the server's replies match the recorded files the app decodes", () => {
  let world: World;
  /** File name → the live, normalised reply. Filled by the scenario below. */
  const live = new Map<string, Json>();
  const replacements = new Map<string, string>();

  beforeAll(async () => {
    if (UPDATE && process.env.CI) {
      throw new Error("UPDATE_CONTRACTS must not be set in CI: it would rewrite the contract.");
    }
    world = await makeWorld();
    const { app } = world;

    const record = (name: string, res: { statusCode: number; body: string }, status = 200) => {
      expect(res.statusCode, `${name}: ${res.body}`).toBe(status);
      if (live.has(name)) throw new Error(`${name} recorded twice`);
      live.set(name, JSON.parse(res.body) as Json);
    };
    const get = (url: string, device?: Device) =>
      app.inject({ method: "GET", url, headers: device ? world.auth(device) : {} });
    const post = (url: string, device: Device, payload?: Record<string, unknown>) =>
      app.inject({ method: "POST", url, headers: world.auth(device), payload });

    // Devices. Alice has the handle the app's claim request asks for.
    const aliceHandle = readRequest("handle-claim.json").handle as string;
    const registered = await world.register(aliceHandle);
    const alice = registered.device;
    live.set("device-register.json", registered.body as Json);
    const bob = (await world.register("contract_bob")).device;
    const ghost = (await world.register()).device; // never claims a handle
    replacements.set(alice.deviceId, "00000000-0000-4000-8000-0000000000a1");
    replacements.set(alice.token, "contract-device-token");

    record("handle-suggestions.json", await get("/v1/handles/suggestions?count=4"));

    // Last week's and last month's winners. The weekly champion has no handle.
    await world.seedCatch(ghost.deviceId, 500, new Date(Date.UTC(2026, 8, 9, 12)));
    await world.seedCatch(bob.deviceId, 300, new Date(Date.UTC(2026, 7, 20, 12)));

    // Catch uploads: the replies to the app's own request bodies.
    record(
      "catch-upload-unresolved.json",
      await post("/v1/catches", alice, readRequest("catch-upload-minimal.json")),
      201,
    );
    const full = readRequest("catch-upload-full.json");
    record("catch-upload-created.json", await post("/v1/catches", alice, full), 201);
    record("catch-upload-duplicate.json", await post("/v1/catches", alice, full));

    record("catches-list.json", await get("/v1/catches?limit=500&offset=0", alice));

    await seedRecreditCatch(world, alice);
    record(
      "guess-recredit.json",
      await post(`/v1/catches/${RECREDIT_UUID}/guess`, alice, readRequest("guess-recredit.json")),
    );

    record("leaderboard-week.json", await get("/v1/leaderboard?limit=50&window=week", alice));
    record("leaderboard-month.json", await get("/v1/leaderboard?limit=50&window=month", alice));
    record("leaderboard-all-anonymous.json", await get("/v1/leaderboard?limit=50&window=all"));

    record("metadata.json", await get(`/v1/metadata/${KNOWN_ICAO}`));
    record("metadata-sparse.json", await get(`/v1/metadata/${SPARSE_ICAO}`));
    record(
      "aircraft.json",
      await get("/v1/aircraft?lamin=37.6&lomin=-122.5&lamax=37.9&lomax=-122.2"),
    );
    record("route.json", await get("/v1/routes/UAL123"));
    record("route-none.json", await get("/v1/routes/N12345"));
    record("streak-forgiveness.json", await get("/v1/streak-forgiveness"));

    // Challenges: created with the app's own request body, joined by Bob.
    record("challenges-config.json", await get("/v1/challenges/config"));
    const createRes = await post("/v1/challenges", alice, readRequest("challenge-create-now.json"));
    record("challenge-create.json", createRes, 201);
    const challenge = (createRes.json() as { challenge: { id: string; code: string } }).challenge;
    replacements.set(challenge.id, "00000000-0000-4000-8000-0000000000c1");
    replacements.set(challenge.code, "CONTRACT");

    record("challenge-invite-preview.json", await get(`/v1/invites/${challenge.code}`, bob));
    record("challenge-join.json", await post(`/v1/invites/${challenge.code}/join`, bob));

    // Bob catches two planes inside the window. One has no resolved type, so
    // its log entry has no tier. Alice catches nothing.
    world.advance(600);
    await world.seedCatch(bob.deviceId, 50, new Date(world.nowDate().getTime() - 120_000));
    await world.seedCatch(bob.deviceId, 10, new Date(world.nowDate().getTime() - 60_000), {
      typecode: null,
      rarity: null,
    });

    record("challenge-detail.json", await get(`/v1/challenges/${challenge.id}`, alice));
    record(
      "challenge-catch-log.json",
      await get(`/v1/challenges/${challenge.id}/log/contract_bob`, alice),
    );
    record("challenge-list.json", await get("/v1/challenges", alice));

    // A day later the challenge has ended and its results are frozen.
    world.advance(25 * 3600);
    record("challenge-list-finished.json", await get("/v1/challenges", alice));
    record("challenge-detail-finished.json", await get(`/v1/challenges/${challenge.id}`, alice));

    // The creator's handle is gone (a moderation wipe). Bob still has the row.
    await world.db.update(devices).set({ handle: null }).where(eq(devices.id, alice.deviceId));
    record("challenge-list-null-creator.json", await get("/v1/challenges", bob));
    record("challenge-detail-null-creator.json", await get(`/v1/challenges/${challenge.id}`, bob));

    for (const [name, body] of live) live.set(name, normalise(body, replacements));
  });

  afterAll(async () => {
    await world.app.close();
  });

  it("records the null-heavy cases that have broken the app before", () => {
    const at = (name: string) => live.get(name) as Record<string, never>;
    // A plane the registry cannot resolve: no tier, no type, no notable flag.
    expect(at("catch-upload-unresolved.json")).toMatchObject({
      rarity: null,
      typecode: null,
      notable: null,
    });
    expect(at("catch-upload-duplicate.json")).toMatchObject({ duplicate: true });
    // Restore: a row with no callsign and no type next to a fully resolved one.
    const restored = at("catches-list.json").catches as Array<Record<string, unknown>>;
    expect(restored.some((c) => c.callsign === null && c.rarity === null)).toBe(true);
    expect(restored.some((c) => c.guessKind !== null && c.notable !== null)).toBe(true);
    // A weekly champion who never claimed a handle.
    const champions = at("leaderboard-week.json").champions as Array<Record<string, unknown>>;
    expect(champions.some((c) => c.handle === null)).toBe(true);
    // A challenge whose creator has no handle (PR #284).
    const history = at("challenge-list-null-creator.json").history as Array<
      Record<string, unknown>
    >;
    expect(history).toHaveLength(1);
    expect(history[0]?.creatorHandle).toBeNull();
    // A catch-log entry with no rarity tier (PR #303).
    const log = at("challenge-catch-log.json").catches as Array<Record<string, unknown>>;
    expect(log.some((c) => c.rarity === null)).toBe(true);
    // A participant with no catches.
    const standings = at("challenge-detail.json").standings as Array<Record<string, unknown>>;
    expect(standings.some((s) => s.catches === 0)).toBe(true);
    // A plane the feed knows almost nothing about, next to one with a route.
    const planes = at("aircraft.json").aircraft as Array<Record<string, unknown>>;
    expect(planes.some((p) => p.callsign === null && p.positionTimestamp === null)).toBe(true);
    expect(planes.some((p) => p.route !== undefined && p.notable !== undefined)).toBe(true);
    expect(at("route-none.json")).toMatchObject({ route: null });
  });

  it("every live reply equals its file in contracts/responses", () => {
    expect(live.size).toBeGreaterThan(0);
    if (UPDATE) mkdirSync(RESPONSES_DIR, { recursive: true });
    const names = [...live.keys()].sort();
    if (UPDATE) {
      for (const name of names) {
        writeFileSync(join(RESPONSES_DIR, name), `${JSON.stringify(live.get(name), null, 2)}\n`);
      }
      return;
    }
    // One comparison over every file, so the failure shows a readable diff
    // with the file name as the first key of each changed path.
    const committed = Object.fromEntries(
      names.map((name) => {
        const path = join(RESPONSES_DIR, name);
        return [
          name,
          existsSync(path)
            ? (JSON.parse(readFileSync(path, "utf8")) as Json)
            : "(no such file in contracts/responses)",
        ];
      }),
    );
    expect(
      Object.fromEntries(names.map((name) => [name, live.get(name)])),
      `The server's replies no longer match contracts/responses. Shipped apps decode the old shape for months, so only additive changes are safe. If this change is intended, re-record with \`${RERECORD}\`, commit the files, and run the Swift suite APIContractTests to prove the app still decodes them.`,
    ).toStrictEqual(committed);
  });

  it("contracts/responses holds no file this test does not record", () => {
    const stale = jsonFiles(RESPONSES_DIR).filter((f) => !live.has(f));
    if (UPDATE) {
      for (const f of stale) rmSync(join(RESPONSES_DIR, f));
      return;
    }
    expect(
      stale,
      "These files in contracts/responses are recorded by nothing, so they prove nothing. Delete them or record them here.",
    ).toEqual([]);
  });
});
