import type { FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import type { Database } from "../src/db/client.js";
import { registry } from "../src/db/schema.js";
import { NotableDirectory } from "../src/notable/directory.js";
import { makeNotable } from "../src/notable/mapping.js";
import type {
  Bbox,
  NormalizedAircraft,
  PositionProvider,
  ProviderSnapshot,
} from "../src/providers/types.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const VALID_QS = "lamin=37.6&lomin=-122.5&lamax=37.9&lomax=-122.2";

function plane(icao24: string, typecode?: string, registration?: string): NormalizedAircraft {
  return {
    icao24,
    callsign: "TEST123",
    originCountry: "United States",
    longitude: -122.35,
    latitude: 37.75,
    altitudeMeters: 3000,
    velocityMps: 200,
    trackDeg: 90,
    onGround: false,
    positionTimestamp: 1_700_000_000,
    category: "A3",
    ...(typecode ? { typecode } : {}),
    ...(registration ? { registration } : {}),
  };
}

class Stub implements PositionProvider {
  readonly name = "stub";
  calls = 0;
  async aircraftInBbox(_bbox: Bbox): Promise<ProviderSnapshot> {
    this.calls += 1;
    return {
      fetchedAt: 1_700_000_100,
      aircraft: [
        plane("a00001", "B738", "N-FEED"), // registry disagrees
        plane("a00002"), // feed has no type
        plane("a00003", "E175", "N-THREE"), // registry has nothing
      ],
    };
  }
}

describe("GET /v1/aircraft with the registry-stamped feed", () => {
  let app: FastifyInstance | undefined;
  let db: Database;
  let dbQueries: string[];

  beforeEach(async () => {
    dbQueries = [];
    db = await makeTestDb({ onQuery: (q) => dbQueries.push(q) });
    await db.insert(registry).values([
      { icao24: "a00001", typecode: "B38M", registration: "N-REG", source: "faa" },
      { icao24: "a00002", typecode: "C172", registration: null, source: "faa" },
    ]);
    dbQueries.length = 0;
  });

  afterEach(async () => {
    await app?.close();
    app = undefined;
  });

  async function build(
    provider: PositionProvider,
    extra: Partial<Parameters<typeof buildApp>[0]> = {},
    now?: () => number,
  ): Promise<FastifyInstance> {
    app = await buildApp({
      provider,
      cacheConfig: { ttlSeconds: 10, staleMaxSeconds: 60, tileSizeDeg: 0.25 },
      feedStampDb: () => db,
      now,
      ...extra,
    });
    return app;
  }

  const get = (a: FastifyInstance) => a.inject({ method: "GET", url: `/v1/aircraft?${VALID_QS}` });

  it("flag off: the feed is served exactly as fetched, with no registry query", async () => {
    const a = await build(new Stub(), { registryFeedTypes: false });
    const body = (await get(a)).json<ProviderSnapshot>();
    expect(body.aircraft.map((x) => [x.typecode, x.registration])).toEqual([
      ["B738", "N-FEED"],
      [undefined, undefined],
      ["E175", "N-THREE"],
    ]);
    expect(dbQueries.filter((q) => /"registry"/.test(q))).toHaveLength(0);
  });

  it("flag on: the registry's type and registration win; the rest passes through", async () => {
    const a = await build(new Stub(), { registryFeedTypes: true });
    const res = await get(a);
    const body = res.json<ProviderSnapshot>();
    expect(body.aircraft.map((x) => [x.typecode, x.registration])).toEqual([
      ["B38M", "N-REG"],
      ["C172", undefined],
      ["E175", "N-THREE"],
    ]);
    // Wire shape unchanged: same keys, category untouched.
    expect(body.aircraft[0].category).toBe("A3");
    expect(Object.keys(body).sort()).toEqual(["aircraft", "fetchedAt", "provider"]);
  });

  it("the enrich sink sees the feed's ORIGINAL values", async () => {
    const seen: [string | undefined, string | undefined][] = [];
    const a = await build(new Stub(), {
      registryFeedTypes: true,
      onFreshSnapshot: (s) => {
        for (const x of s.aircraft) seen.push([x.typecode, x.registration]);
      },
    });
    await get(a);
    expect(seen).toEqual([
      ["B738", "N-FEED"],
      [undefined, undefined],
      ["E175", "N-THREE"],
    ]);
  });

  it("a cache hit does no registry query, and single-flight does one", async () => {
    let nowMs = 1_700_000_000_000;
    const provider = new Stub();
    const a = await build(provider, { registryFeedTypes: true }, () => nowMs);
    await Promise.all([get(a), get(a), get(a)]);
    const registryQueries = () => dbQueries.filter((q) => /from "registry"/i.test(q)).length;
    expect(provider.calls).toBe(1);
    expect(registryQueries()).toBe(1);
    nowMs += 5_000;
    const hit = (await get(a)).json<ProviderSnapshot>();
    expect(hit.aircraft[0].typecode).toBe("B38M"); // still stamped
    expect(registryQueries()).toBe(1);
    nowMs += 11_000; // TTL expired → one more fetch, one more query
    await get(a);
    expect(registryQueries()).toBe(2);
  });

  it("notable and route enrichment still apply to stamped aircraft", async () => {
    const a = await build(new Stub(), {
      registryFeedTypes: true,
      notableDirectory: new NotableDirectory(
        new Map([["a00001", makeNotable("celebrity", "Test Person")]]),
      ),
      routeEnricher: {
        enrich(aircraft) {
          for (const x of aircraft) if (x.icao24 === "a00001") x.route = { originIcao: "KSFO" };
        },
      },
    });
    const first = (await get(a)).json<ProviderSnapshot>().aircraft[0];
    expect(first).toMatchObject({
      typecode: "B38M",
      route: { originIcao: "KSFO" },
      notable: { kind: "celebrity", name: "Test Person" },
    });
    const second = (await get(a)).json<ProviderSnapshot>().aircraft[0];
    expect(second.typecode).toBe("B38M");
    expect(second.notable?.name).toBe("Test Person");
  });

  it("a registry failure serves the feed unstamped and still answers 200", async () => {
    const a = await build(new Stub(), {
      registryFeedTypes: true,
      feedStampDb: () => {
        throw new Error("db down");
      },
    });
    const res = await get(a);
    expect(res.statusCode).toBe(200);
    expect(res.json<ProviderSnapshot>().aircraft[0].typecode).toBe("B738");
  });

  it("upstreamMs in the fetch log excludes the stamp time", async () => {
    let nowMs = 1_700_000_000_000;
    const events: { upstreamMs?: number }[] = [];
    const provider = new Stub();
    const a = await build(
      provider,
      {
        registryFeedTypes: true,
        // The stamp's DB handle advances the clock, as a slow lookup would.
        feedStampDb: () => {
          nowMs += 200;
          return db;
        },
      },
      () => nowMs,
    );
    a.log.info = ((obj: unknown, msg?: string) => {
      if (msg === "position feed fetched") events.push(obj as { upstreamMs?: number });
    }) as typeof a.log.info;
    await get(a);
    expect(events[0]?.upstreamMs).toBe(0);
  });
});
