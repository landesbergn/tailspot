import { describe, expect, it, vi } from "vitest";
import {
  AdsbLolRouteService,
  type TrackedPlane,
  assessRoute,
  parseRoute,
  parseRouteCandidates,
} from "../src/providers/adsblolRoutes.js";
import type { NormalizedAircraft } from "../src/providers/types.js";

/** A minimal positioned aircraft with a given callsign. */
function plane(icao: string, callsign: string | null): NormalizedAircraft {
  return {
    icao24: icao,
    callsign,
    originCountry: "United States",
    longitude: -122.4,
    latitude: 37.7,
    altitudeMeters: 3000,
    velocityMps: 200,
    trackDeg: 90,
    onGround: false,
    positionTimestamp: 1_700_000_000,
  };
}

/** A positioned aircraft with an explicit lat/lng and ground track — for the
 *  round-trip leg-pick, which reads position + track. `track` null models a
 *  feed with no reported track. */
function planeAt(
  callsign: string,
  latitude: number,
  longitude: number,
  track: number | null,
): NormalizedAircraft {
  return { ...plane("aaf968", callsign), latitude, longitude, trackDeg: track };
}

/** A 200 response for `GET /api/0/route/<callsign>` — the single route object.
 *  (The enricher switched from the batch POST /routeset to the per-callsign GET
 *  when adsb.lol's routeset started returning empty; return the first row.) */
function routeset(
  rows: Array<{
    callsign: string;
    airport_codes: string;
    _airports?: Array<{
      icao?: string;
      iata?: string;
      name?: string;
      location?: string;
      lat?: number;
      lon?: number;
    }>;
  }>,
): Response {
  return new Response(JSON.stringify(rows[0]), {
    status: 200,
    headers: { "content-type": "application/json" },
  });
}

describe("parseRoute", () => {
  it("splits ICAO airport_codes into origin → destination", () => {
    expect(parseRoute("KSFO-EGLL")).toEqual({ originIcao: "KSFO", destIcao: "EGLL" });
  });

  it("returns null for a multi-leg filing (no position → the leg is unknowable)", () => {
    // The old first→last collapse showed "ONT → ORD" for a plane on the
    // ONT→SFO leg of KONT-KSFO-KORD (UAL1375, field report 2026-07-19) —
    // a pair no one flies. Position-less parsing now refuses to guess.
    expect(parseRoute("KSFO-KDEN-EGLL")).toBeNull();
  });

  it("returns null for a degenerate round trip (first == last)", () => {
    // An out-and-back filing collapses to the same airport at both ends —
    // which leg was being flown is unknowable, and "KLGA → KLGA" on a card
    // is worse than nothing (field report, 2026-07-05).
    expect(parseRoute("KLGA-KTEB-KLGA")).toBeNull();
    expect(parseRoute("KLGA-KLGA")).toBeNull();
  });

  it("carries IATA display codes from _airports, uppercased", () => {
    expect(
      parseRoute("RJTT-KSFO", [
        { icao: "RJTT", iata: "hnd", location: "Tokyo" },
        { icao: "KSFO", iata: "SFO", location: "San Francisco" },
      ]),
    ).toEqual({
      originIcao: "RJTT",
      destIcao: "KSFO",
      originIata: "HND",
      destIata: "SFO",
      originName: "Tokyo",
      destName: "San Francisco",
    });
    // Missing/blank iata → field omitted, ICAO remains the fallback.
    expect(parseRoute("RJTT-KSFO", [{ icao: "RJTT", iata: " " }])).toEqual({
      originIcao: "RJTT",
      destIcao: "KSFO",
    });
  });

  it("returns null for the 'unknown' sentinel, blanks, single codes, and non-strings", () => {
    expect(parseRoute("unknown")).toBeNull();
    expect(parseRoute("Unknown")).toBeNull();
    expect(parseRoute("")).toBeNull();
    expect(parseRoute("   ")).toBeNull();
    expect(parseRoute("KSFO")).toBeNull(); // only one airport → no journey
    expect(parseRoute(undefined)).toBeNull();
  });

  it("enriches origin/dest with airport city names from _airports", () => {
    expect(
      parseRoute("KSFO-EGLL", [
        { icao: "KSFO", name: "San Francisco International Airport", location: "San Francisco" },
        { icao: "EGLL", name: "London Heathrow Airport", location: "London" },
      ]),
    ).toEqual({
      originIcao: "KSFO",
      destIcao: "EGLL",
      originName: "San Francisco",
      destName: "London",
    });
  });

  it("prefers city (location), falling back to the airport name when location is blank", () => {
    expect(
      parseRoute("KSUU-PHIK", [
        { icao: "KSUU", name: "Travis Air Force Base", location: "" },
        { icao: "PHIK", name: "Hickam AFB", location: "Honolulu" },
      ]),
    ).toEqual({
      originIcao: "KSUU",
      destIcao: "PHIK",
      originName: "Travis Air Force Base",
      destName: "Honolulu",
    });
  });

  it("omits names when _airports is absent or has no matching ICAO", () => {
    expect(parseRoute("KSFO-EGLL")).toEqual({ originIcao: "KSFO", destIcao: "EGLL" });
    expect(parseRoute("KSFO-EGLL", [{ icao: "KZZZ", location: "Nowhere" }])).toEqual({
      originIcao: "KSFO",
      destIcao: "EGLL",
    });
  });
});

describe("AdsbLolRouteService", () => {
  it("GETs the standing-data URL first (routes/<CS[0:2]>/<CS>.json)", async () => {
    // The API's /api/0/route hop stalled ~6 s from Fly (IPv6-before-v4),
    // silently breaking all enrichment — the primary lookup now goes straight
    // to the standing-data host the API 302s to.
    let calledUrl = "";
    let method = "";
    const fetchFn = (async (url: string | URL, init?: RequestInit) => {
      calledUrl = String(url);
      method = init?.method ?? "GET";
      return routeset([{ callsign: "UAL875", airport_codes: "KSFO-EGLL" }]);
    }) as unknown as typeof fetch;

    const svc = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      standingDataBaseUrl: "https://sd.example.test",
      fetchFn,
    });
    await svc.prefetch([{ callsign: "UAL875", lat: 37.82, lng: -122.45 }]);

    expect(calledUrl).toBe("https://sd.example.test/routes/UA/UAL875.json");
    expect(method).toBe("GET");
  });

  it("falls back to the API URL on a standing-data transport error — not on 404", async () => {
    const calls: string[] = [];
    const fetchFn = (async (url: string | URL) => {
      calls.push(String(url));
      if (String(url).includes("sd.example.test")) throw new Error("connect timeout");
      return routeset([{ callsign: "UAL875", airport_codes: "KSFO-EGLL" }]);
    }) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      standingDataBaseUrl: "https://sd.example.test",
      fetchFn,
    });

    expect(await svc.resolve("UAL875")).toMatchObject({ originIcao: "KSFO", destIcao: "EGLL" });
    expect(calls).toEqual([
      "https://sd.example.test/routes/UA/UAL875.json",
      "https://example.test/api/0/route/UAL875",
    ]);

    // A standing-data 404 is authoritative: no API fallback call.
    const calls404: string[] = [];
    const fetch404 = (async (url: string | URL) => {
      calls404.push(String(url));
      return new Response("", { status: 404 });
    }) as unknown as typeof fetch;
    const svc404 = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      standingDataBaseUrl: "https://sd.example.test",
      fetchFn: fetch404,
    });
    expect(await svc404.resolve("N4521C")).toBeNull();
    expect(calls404).toEqual(["https://sd.example.test/routes/N4/N4521C.json"]);
  });

  it("attaches origin → destination once the lookup has populated the cache", async () => {
    const fetchFn = vi.fn(async () =>
      routeset([{ callsign: "UAL875", airport_codes: "KSFO-EGLL" }]),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });

    await svc.prefetch([{ callsign: "UAL875", lat: 37.7, lng: -122.4 }]);
    const ac = [plane("a92d6d", "UAL875")];
    svc.enrich(ac);

    expect(ac[0].route).toMatchObject({ originIcao: "KSFO", destIcao: "EGLL" });
  });

  it("attaches human-readable city names when the routeset row carries _airports", async () => {
    const fetchFn = vi.fn(async () =>
      routeset([
        {
          callsign: "UAL875",
          airport_codes: "KSFO-EGLL",
          _airports: [
            { icao: "KSFO", location: "San Francisco" },
            { icao: "EGLL", location: "London" },
          ],
        },
      ]),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });

    await svc.prefetch([{ callsign: "UAL875", lat: 37.7, lng: -122.4 }]);
    const ac = [plane("a92d6d", "UAL875")];
    svc.enrich(ac);

    expect(ac[0].route).toMatchObject({
      originIcao: "KSFO",
      destIcao: "EGLL",
      originName: "San Francisco",
      destName: "London",
    });
  });

  it("enrich never blocks: cold cache attaches nothing but fires one deduped lookup", async () => {
    const fetchFn = vi.fn(async () =>
      routeset([{ callsign: "UAL875", airport_codes: "KSFO-EGLL" }]),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });

    // First pass: cache miss → no route attached, lookup scheduled in background.
    const ac = [plane("a92d6d", "UAL875")];
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
    expect(fetchFn).toHaveBeenCalledTimes(1);

    // Same callsign still in flight → a concurrent enrich issues no 2nd GET.
    svc.enrich([plane("bbbbbb", "UAL875")]);
    expect(fetchFn).toHaveBeenCalledTimes(1);
  });

  it("treats a 404 as 'no route' — negative-cached, not an error", async () => {
    const errors: unknown[] = [];
    const fetchFn = vi.fn(async () => new Response("", { status: 404 })) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      fetchFn,
      onError: (e) => errors.push(e),
    });

    await svc.prefetch([{ callsign: "GA123", lat: 37.7, lng: -122.4 }]);
    const ac = [plane("d", "GA123")];
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
    expect(errors).toHaveLength(0); // 404 = normal "no route", not a failure
    expect(fetchFn).toHaveBeenCalledTimes(1); // negative-cached → no repeat lookup
  });

  it("caches by callsign — a cached route is not looked up again", async () => {
    const fetchFn = vi.fn(async () =>
      routeset([{ callsign: "UAL875", airport_codes: "KSFO-EGLL" }]),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });

    await svc.prefetch([{ callsign: "UAL875", lat: 37.7, lng: -122.4 }]);
    svc.enrich([plane("a", "UAL875")]);
    svc.enrich([plane("b", "UAL875")]);
    expect(fetchFn).toHaveBeenCalledTimes(1);
  });

  it("negative-caches a callsign with no known route (no repeat lookups)", async () => {
    const fetchFn = vi.fn(async () =>
      routeset([{ callsign: "BLOCK1", airport_codes: "unknown" }]),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });

    await svc.prefetch([{ callsign: "BLOCK1", lat: 37.7, lng: -122.4 }]);
    const ac = [plane("c", "BLOCK1")];
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
    expect(fetchFn).toHaveBeenCalledTimes(1); // negative cache → no new lookup
  });

  it("NEVER throws on a lookup failure and leaves the callsign uncached (retries)", async () => {
    const errors: unknown[] = [];
    const fetchFn = vi.fn(
      async () => new Response("nope", { status: 503 }),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      fetchFn,
      onError: (e) => errors.push(e),
    });

    await expect(
      svc.prefetch([{ callsign: "UAL875", lat: 37.7, lng: -122.4 }]),
    ).resolves.toBeUndefined();
    // A total failure now surfaces TWO errors per attempt: the standing-data
    // primary, then the API fallback (both hit the same failing fetchFn here).
    expect(errors).toHaveLength(2);

    // Not cached → enrich re-attempts the lookup rather than giving up.
    // 3 calls at assert time: attempt 1's primary + fallback (awaited above),
    // plus attempt 2's primary, which enrich's detached prefetch starts
    // synchronously — its fallback lands on a later microtask.
    const ac = [plane("a92d6d", "UAL875")];
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
    expect(fetchFn).toHaveBeenCalledTimes(3);
  });

  it("does not throw when the network rejects (timeout/abort)", async () => {
    const fetchFn = vi.fn(async () => {
      throw new Error("network down");
    }) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    await expect(
      svc.prefetch([{ callsign: "UAL875", lat: 37.7, lng: -122.4 }]),
    ).resolves.toBeUndefined();
  });

  it("re-looks-up after the cache entry expires", async () => {
    let nowMs = 1_000_000;
    const fetchFn = vi.fn(async () =>
      routeset([{ callsign: "UAL875", airport_codes: "KSFO-EGLL" }]),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      fetchFn,
      now: () => nowMs,
      ttlMs: 1000,
    });

    await svc.prefetch([{ callsign: "UAL875", lat: 37.7, lng: -122.4 }]);
    svc.enrich([plane("a", "UAL875")]); // fresh hit
    expect(fetchFn).toHaveBeenCalledTimes(1);

    nowMs += 2000; // expire the entry
    svc.enrich([plane("b", "UAL875")]); // miss → new background lookup
    expect(fetchFn).toHaveBeenCalledTimes(2);
  });

  it("skips aircraft without a callsign", async () => {
    const fetchFn = vi.fn(async () => routeset([])) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    svc.enrich([plane("a", null)]);
    expect(fetchFn).not.toHaveBeenCalled();
  });
});

describe("round-trip leg disambiguation (A ⇄ B filings)", () => {
  // RPA5715's real adsb.lol filing: an out-and-back under one callsign. KPIT is
  // ~330 mi west of KLGA, so the two legs are near-reciprocal — the plane's
  // ground track cleanly separates outbound (westbound) from inbound (eastbound).
  const RPA5715_ROW = {
    callsign: "RPA5715",
    airport_codes: "KLGA-KPIT-KLGA",
    _airports: [
      { icao: "KLGA", iata: "LGA", location: "New York", lat: 40.777199, lon: -73.872597 },
      { icao: "KPIT", iata: "PIT", location: "Pittsburgh", lat: 40.491501, lon: -80.232903 },
      { icao: "KLGA", iata: "LGA", location: "New York", lat: 40.777199, lon: -73.872597 },
    ],
  };

  it("parseRouteCandidates yields both legs with endpoint coords", () => {
    const LGA = { lat: 40.777199, lon: -73.872597 };
    const PIT = { lat: 40.491501, lon: -80.232903 };
    expect(parseRouteCandidates(RPA5715_ROW.airport_codes, RPA5715_ROW._airports)).toEqual({
      kind: "legs",
      legs: [
        {
          route: {
            originIcao: "KLGA",
            destIcao: "KPIT",
            originIata: "LGA",
            destIata: "PIT",
            originName: "New York",
            destName: "Pittsburgh",
          },
          from: LGA,
          to: PIT,
        },
        {
          route: {
            originIcao: "KPIT",
            destIcao: "KLGA",
            originIata: "PIT",
            destIata: "LGA",
            originName: "Pittsburgh",
            destName: "New York",
          },
          from: PIT,
          to: LGA,
        },
      ],
    });
  });

  it("parseRoute still collapses a round trip to null (one-shot resolver contract)", () => {
    expect(parseRoute(RPA5715_ROW.airport_codes, RPA5715_ROW._airports)).toBeNull();
  });

  it("an A-B-A without airport coordinates is not disambiguable → none", () => {
    expect(parseRouteCandidates("KLGA-KPIT-KLGA")).toEqual({ kind: "none" });
    expect(
      parseRouteCandidates("KLGA-KPIT-KLGA", [
        { icao: "KLGA", iata: "LGA" }, // no lat/lon
        { icao: "KPIT", iata: "PIT" },
      ]),
    ).toEqual({ kind: "none" });
  });

  it("a longer round trip (A-B-C-A) parses into one leg per consecutive pair", () => {
    const parsed = parseRouteCandidates("KLGA-KPIT-KORD-KLGA", [
      { icao: "KLGA", lat: 40.78, lon: -73.87 },
      { icao: "KPIT", lat: 40.49, lon: -80.23 },
      { icao: "KORD", lat: 41.98, lon: -87.9 },
    ]);
    expect(parsed.kind).toBe("legs");
    if (parsed.kind !== "legs") return;
    expect(parsed.legs.map((l) => `${l.route.originIcao}→${l.route.destIcao}`)).toEqual([
      "KLGA→KPIT",
      "KPIT→KORD",
      "KORD→KLGA",
    ]);
  });

  /** A service with RPA5715's round-trip filing already cached. */
  async function warmService() {
    const fetchFn = vi.fn(async () => routeset([RPA5715_ROW])) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    await svc.prefetch([{ callsign: "RPA5715", lat: 40.75, lng: -74.1 }]);
    return svc;
  }

  it("enrich picks the outbound leg (LGA → PIT) for a westbound plane", async () => {
    const svc = await warmService();
    const ac = [planeAt("RPA5715", 40.75, -74.1, 260)]; // track points at PIT
    svc.enrich(ac);
    expect(ac[0].route).toMatchObject({ originIcao: "KLGA", destIcao: "KPIT", destIata: "PIT" });
  });

  it("enrich picks the inbound leg (PIT → LGA) for an eastbound plane", async () => {
    const svc = await warmService();
    const ac = [planeAt("RPA5715", 40.75, -74.5, 85)]; // track points back at LGA
    svc.enrich(ac);
    expect(ac[0].route).toMatchObject({ originIcao: "KPIT", destIcao: "KLGA", destIata: "LGA" });
  });

  it("enrich attaches nothing when the track points at neither end (ambiguous)", async () => {
    const svc = await warmService();
    const ac = [planeAt("RPA5715", 40.75, -74.3, 0)]; // northbound — neither airport
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
  });

  it("enrich attaches nothing when the feed reports no track", async () => {
    const svc = await warmService();
    const ac = [planeAt("RPA5715", 40.75, -74.1, null)];
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
  });

  it("resolve() (backfill, no live position) leaves a round trip null", async () => {
    const svc = await warmService();
    expect(await svc.resolve("RPA5715")).toBeNull();
  });

  it("the same cached round trip yields opposite legs as the plane turns around", async () => {
    const svc = await warmService();
    const outbound = [planeAt("RPA5715", 40.75, -74.1, 260)];
    const inbound = [planeAt("RPA5715", 40.75, -74.5, 85)];
    svc.enrich(outbound);
    svc.enrich(inbound);
    expect(outbound[0].route).toMatchObject({ destIcao: "KPIT" });
    expect(inbound[0].route).toMatchObject({ destIcao: "KLGA" });
  });
});

describe("multi-leg through-flights + stale filings (SFO arrival field reports, 2026-07-19)", () => {
  // UAL1375's real adsb.lol filing: a through-flight ONT → SFO → ORD under one
  // callsign. The old parser collapsed it to "ONT → ORD" — a pair no one flies
  // — on a plane descending into SFO over Fremont.
  const UAL1375_ROW = {
    callsign: "UAL1375",
    airport_codes: "KONT-KSFO-KORD",
    _airports: [
      { icao: "KONT", iata: "ONT", location: "Ontario", lat: 34.056, lon: -117.600998 },
      { icao: "KSFO", iata: "SFO", location: "San Francisco", lat: 37.618999, lon: -122.375 },
      { icao: "KORD", iata: "ORD", location: "Chicago", lat: 41.9786, lon: -87.9048 },
    ],
  };
  // SWA1067's filing was simply STALE: on file as MAF → DAL while the flight
  // actually flew BWI → SFO (Southwest reuses flight numbers across unrelated
  // leg sets). No leg of the filing is near the Bay Area.
  const SWA1067_ROW = {
    callsign: "SWA1067",
    airport_codes: "KMAF-KDAL",
    _airports: [
      { icao: "KMAF", iata: "MAF", location: "Midland", lat: 31.942499, lon: -102.202003 },
      { icao: "KDAL", iata: "DAL", location: "Dallas", lat: 32.847099, lon: -96.851799 },
    ],
  };

  async function warm(row: typeof UAL1375_ROW | typeof SWA1067_ROW) {
    const fetchFn = vi.fn(async () => routeset([row])) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    await svc.prefetch([{ callsign: row.callsign, lat: 37.5, lng: -121.96 }]);
    return svc;
  }

  it("enrich picks the ARRIVAL leg (ONT → SFO) for a plane descending into SFO", async () => {
    const svc = await warm(UAL1375_ROW);
    // Over Fremont, tracking ~300° toward SFO (the real UAL1375 geometry).
    const ac = [planeAt("UAL1375", 37.5, -121.96, 300)];
    svc.enrich(ac);
    expect(ac[0].route).toMatchObject({
      originIcao: "KONT",
      destIcao: "KSFO",
      originIata: "ONT",
      destIata: "SFO",
    });
  });

  it("enrich picks the DEPARTURE leg (SFO → ORD) once the plane heads out northeast", async () => {
    const svc = await warm(UAL1375_ROW);
    // Climbing out over the East Bay, tracking ~60° toward ORD.
    const ac = [planeAt("UAL1375", 37.75, -122.1, 60)];
    svc.enrich(ac);
    expect(ac[0].route).toMatchObject({ originIcao: "KSFO", destIcao: "KORD" });
  });

  it("enrich attaches nothing mid-filing when the plane is on neither leg's corridor", async () => {
    const svc = await warm(UAL1375_ROW);
    // Over Seattle — nowhere near ONT-SFO or SFO-ORD.
    const ac = [planeAt("UAL1375", 47.6, -122.3, 300)];
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
  });

  it("enrich REJECTS a stale fixed filing whose corridor the plane is nowhere near", async () => {
    const svc = await warm(SWA1067_ROW);
    // The real SWA1067 geometry: descending into SFO, ~1,900 km from MAF-DAL.
    const ac = [planeAt("SWA1067", 37.5, -121.96, 300)];
    svc.enrich(ac);
    expect(ac[0].route).toBeUndefined();
  });

  it("enrich still attaches a fixed filing to a plane ON its corridor", async () => {
    const svc = await warm(SWA1067_ROW);
    // Near Abilene TX, eastbound — plausibly flying MAF → DAL.
    const ac = [planeAt("SWA1067", 32.45, -99.73, 80)];
    svc.enrich(ac);
    expect(ac[0].route).toMatchObject({ originIcao: "KMAF", destIcao: "KDAL" });
  });

  it("resolve() without a position leaves a multi-leg filing null (no first→last collapse)", async () => {
    const svc = await warm(UAL1375_ROW);
    expect(await svc.resolve("UAL1375")).toBeNull();
  });

  it("resolve() WITH a position (+track) picks the leg — the catch-time/backfill path", async () => {
    const svc = await warm(UAL1375_ROW);
    expect(
      await svc.resolve("UAL1375", { latitude: 37.5, longitude: -121.96, trackDeg: 300 }),
    ).toMatchObject({ originIcao: "KONT", destIcao: "KSFO" });
  });

  it("resolve() WITH a position but NO track accepts a sole plausible leg", async () => {
    const svc = await warm(UAL1375_ROW);
    // Just northwest of Ontario, where the ONT→SFO corridor is the only
    // plausible leg (the SFO→ORD great circle is ~490 km away): no track
    // needed. This is the on-device repair path — old catches recorded no
    // plane track.
    expect(
      await svc.resolve("UAL1375", { latitude: 34.5, longitude: -118.1, trackDeg: null }),
    ).toMatchObject({ originIcao: "KONT", destIcao: "KSFO" });
    // But near SFO — an endpoint BOTH legs share — a track-less resolve
    // stays null rather than guessing arrival vs departure.
    expect(
      await svc.resolve("UAL1375", { latitude: 37.5, longitude: -121.96, trackDeg: null }),
    ).toBeNull();
  });

  it("resolve() WITH a position corridor-gates a stale fixed filing", async () => {
    const svc = await warm(SWA1067_ROW);
    expect(
      await svc.resolve("SWA1067", { latitude: 37.5, longitude: -121.96, trackDeg: 300 }),
    ).toBeNull();
    expect(
      await svc.resolve("SWA1067", { latitude: 32.45, longitude: -99.73, trackDeg: null }),
    ).toMatchObject({ originIcao: "KMAF", destIcao: "KDAL" });
  });
});

describe("AdsbLolRouteService cache bound", () => {
  it("evicts expired entries first, then least-recently-used, never exceeding its cap", async () => {
    let now = 1_000_000;
    const fetchFn = vi.fn(async () => new Response("", { status: 404 }));
    const svc = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      fetchFn: fetchFn as unknown as typeof fetch,
      now: () => now,
      negativeTtlMs: 1_000,
      maxCacheEntries: 3,
    });

    await svc.prefetch(["AAA1", "BBB2", "CCC3"].map((callsign) => ({ callsign, lat: 0, lng: 0 })));
    expect(svc.cacheSize).toBe(3);

    // A hit on AAA1 makes it most-recent, so BBB2 is now the LRU entry.
    fetchFn.mockClear();
    await svc.resolve("AAA1");
    expect(fetchFn).not.toHaveBeenCalled();

    // Full and nothing expired → evict LRU down to the low-water mark (2 of 3)
    // → BBB2 goes, then DDD4 is inserted.
    await svc.prefetch([{ callsign: "DDD4", lat: 0, lng: 0 }]);
    expect(svc.cacheSize).toBe(3);
    fetchFn.mockClear(); // DDD4's own lookup
    await svc.resolve("AAA1"); // recently used → kept, no fetch
    expect(fetchFn).not.toHaveBeenCalled();
    await svc.resolve("BBB2"); // LRU → evicted → refetched
    expect(fetchFn).toHaveBeenCalledTimes(1);

    // Everything expires → the sweep clears it before inserting.
    now += 5_000;
    await svc.prefetch([{ callsign: "EEE5", lat: 0, lng: 0 }]);
    expect(svc.cacheSize).toBe(1);
  });
});

// The corridor gate only asks "is the plane anywhere near this filing?". These
// are the wrong routes it let through, each of which became a wrong "correct
// answer" in the app's route quiz (tester report, 2026-12). The route is still
// RETURNED in every case here (older apps see what they always saw); what
// changes is `confidence`, which the app's quiz reads.
describe("route confidence (assessRoute)", () => {
  const SFO = { lat: 37.618999, lon: -122.375 };
  const LAX = { lat: 33.942501, lon: -118.407997 };
  const DAL = { lat: 32.847099, lon: -96.851799 };
  const HOU = { lat: 29.645399, lon: -95.2789 };

  const SFO_LAX = { originIcao: "KSFO", destIcao: "KLAX" };
  const LAX_SFO = { originIcao: "KLAX", destIcao: "KSFO" };
  const DAL_HOU = { originIcao: "KDAL", destIcao: "KHOU" };

  function at(
    latitude: number,
    longitude: number,
    trackDeg: number | null,
    extra: Partial<TrackedPlane> = {},
  ): TrackedPlane {
    return { latitude, longitude, trackDeg, ...extra };
  }

  // Over the Central Valley, roughly halfway between SFO and LAX.
  const MID_VALLEY = [35.8, -120.4] as const;
  // 15 km southeast of SFO, over the bay.
  const BY_SFO = [37.5, -122.3] as const;

  it("a plane flying the filed direction enroute is confident", () => {
    const r = assessRoute(
      SFO_LAX,
      SFO,
      LAX,
      at(...MID_VALLEY, 140, { altitudeMeters: 10_000 }),
      "fixed",
    );
    expect(r).toMatchObject({ ...SFO_LAX, confidence: "high", check: "enroute", filing: "fixed" });
    expect(r.trackErrDeg).toBeLessThan(10);
  });

  it("low altitude far from both filed airports is low: it is using a third airport", () => {
    // Backtest 2026-12-12: a callsign filed Sacramento → Orange County seen
    // climbing out of SFO, pointed southeast. On the corridor, track fine,
    // but at 1,500 m some 200 km from either filed airport.
    const r = assessRoute(
      SFO_LAX,
      SFO,
      LAX,
      at(...MID_VALLEY, 140, { altitudeMeters: 1_500, verticalRateMps: 8 }),
      "fixed",
    );
    expect(r).toMatchObject({ confidence: "low", check: "low_far_from_endpoints" });
  });

  it("no altitude reported enroute still falls back to the track check", () => {
    const r = assessRoute(SFO_LAX, SFO, LAX, at(...MID_VALLEY, 140), "fixed");
    expect(r).toMatchObject({ confidence: "high", check: "enroute" });
  });

  it("REVERSED fixed filing: flying B → A under a callsign filed A → B is low", () => {
    // Same spot, same corridor, opposite direction: northwest toward SFO on a
    // callsign filed SFO → LAX. Before this check the quiz asked "where's it
    // headed?" with LAX as the answer, for a plane that had just left LAX.
    const r = assessRoute(
      SFO_LAX,
      SFO,
      LAX,
      at(...MID_VALLEY, 320, { altitudeMeters: 10_000 }),
      "fixed",
    );
    expect(r).toMatchObject({ ...SFO_LAX, confidence: "low", check: "track" });
    expect(r.trackErrDeg).toBeGreaterThan(150);
  });

  it("enroute with no reported track cannot be checked, so it is low", () => {
    expect(assessRoute(SFO_LAX, SFO, LAX, at(...MID_VALLEY, null), "fixed")).toMatchObject({
      confidence: "low",
      check: "no_track",
    });
  });

  it("STALE filing sharing a hub: leaving Dallas northwest on a DAL → HOU filing is low", () => {
    // Southwest reuses flight numbers. The plane is 40 km northwest of Love
    // Field, climbing toward Denver; the filing on the callsign says Houston
    // (south-southeast). Position alone passes: it is right next to an
    // airport on the filing.
    const leavingForDenver = at(33.1, -97.15, 310, { altitudeMeters: 3200, verticalRateMps: 11 });
    expect(assessRoute(DAL_HOU, DAL, HOU, leavingForDenver, "fixed")).toMatchObject({
      confidence: "low",
      check: "departure_track",
    });
    // Further out on the same heading it is beyond the endpoint by more than
    // an approach or departure pattern explains.
    const wellNorthwest = at(33.9, -98.0, 310, { altitudeMeters: 9000, verticalRateMps: 6 });
    expect(assessRoute(DAL_HOU, DAL, HOU, wellNorthwest, "fixed")).toMatchObject({
      confidence: "low",
      check: "beyond_endpoint",
    });
  });

  it("the same filing on a plane really leaving Dallas for Houston is confident", () => {
    const leavingForHouston = at(32.52, -96.7, 150, { altitudeMeters: 3000, verticalRateMps: 10 });
    expect(assessRoute(DAL_HOU, DAL, HOU, leavingForHouston, "fixed")).toMatchObject({
      confidence: "high",
      check: "departure",
    });
  });

  it("just off the runway the track is the runway heading, so only the climb is checked", () => {
    // 8 km out, still heading the 'wrong' way before the turn. Not a
    // contradiction: every departure looks like this for the first minute.
    const rotating = at(32.9, -96.9, 310, { altitudeMeters: 600, verticalRateMps: 12 });
    expect(assessRoute(DAL_HOU, DAL, HOU, rotating, "fixed")).toMatchObject({
      confidence: "high",
      check: "departure",
    });
  });

  it("DEPARTURE next to the filed destination: low and climbing means it just left", () => {
    // Filed LAX → SFO, but the plane is 15 km from SFO climbing through
    // 900 m. It took off from the airport the filing says it is headed to.
    const climbingOut = at(...BY_SFO, 120, { altitudeMeters: 900, verticalRateMps: 12 });
    expect(assessRoute(LAX_SFO, LAX, SFO, climbingOut, "fixed")).toMatchObject({
      confidence: "low",
      check: "climbing_at_destination",
    });
  });

  it("ARRIVAL next to the filed destination: descending is confident whatever the track", () => {
    // On the downwind, pointing away from the field, but descending.
    const downwind = at(...BY_SFO, 120, { altitudeMeters: 1200, verticalRateMps: -4 });
    expect(assessRoute(LAX_SFO, LAX, SFO, downwind, "fixed")).toMatchObject({
      confidence: "high",
      check: "arrival",
    });
  });

  it("level near the filed destination falls back to the track", () => {
    const inbound = at(...BY_SFO, 300, { altitudeMeters: 1200, verticalRateMps: 0 });
    expect(assessRoute(LAX_SFO, LAX, SFO, inbound, "fixed")).toMatchObject({
      confidence: "high",
      check: "arrival",
    });
    const outbound = at(...BY_SFO, 120, { altitudeMeters: 1200 });
    expect(assessRoute(LAX_SFO, LAX, SFO, outbound, "fixed")).toMatchObject({
      confidence: "low",
      check: "heading_away_from_destination",
    });
  });

  it("ARRIVAL next to the filed origin: low and descending means it is landing there", () => {
    const landing = at(...BY_SFO, 300, { altitudeMeters: 900, verticalRateMps: -4 });
    expect(assessRoute(SFO_LAX, SFO, LAX, landing, "fixed")).toMatchObject({
      confidence: "low",
      check: "descending_at_origin",
    });
  });

  it("cruising altitude over an endpoint is a plane passing over, not using it", () => {
    const overDallas = at(33.0, -96.9, 150, { altitudeMeters: 11_000, verticalRateMps: 0 });
    expect(assessRoute(DAL_HOU, DAL, HOU, overDallas, "fixed")).toMatchObject({
      confidence: "low",
      check: "overflying_origin",
    });
  });

  it("a vertical rate reported on the ground is ignored", () => {
    const taxiing = at(32.85, -96.85, 130, { verticalRateMps: -6, onGround: true });
    expect(assessRoute(DAL_HOU, DAL, HOU, taxiing, "fixed")).toMatchObject({
      confidence: "high",
      check: "departure",
    });
  });

  it("MISSING coordinates or no position: returned, but never confident", () => {
    expect(assessRoute(SFO_LAX, undefined, LAX, at(...MID_VALLEY, 140), "fixed")).toMatchObject({
      ...SFO_LAX,
      confidence: "low",
      check: "no_coords",
    });
    expect(assessRoute(SFO_LAX, SFO, LAX, undefined, "fixed")).toMatchObject({
      confidence: "low",
      check: "no_position",
    });
  });

  it("KNOWN LIMIT: a stale filing into a shared hub looks like any other arrival", () => {
    // Filed LAX → SFO, really flying Seattle → SFO: descending next to SFO.
    // Nothing in the geometry says the far end is wrong. Only per-flight data
    // (a paid API) can catch this one; pinned here so nobody assumes it is
    // covered.
    const fromSeattle = at(37.75, -122.45, 150, { altitudeMeters: 1500, verticalRateMps: -5 });
    expect(assessRoute(LAX_SFO, LAX, SFO, fromSeattle, "fixed")).toMatchObject({
      confidence: "high",
      check: "arrival",
    });
  });
});

describe("route confidence on the wire (enrich / resolve)", () => {
  const SFO_LAX_ROW = {
    callsign: "SWA1234",
    airport_codes: "KSFO-KLAX",
    _airports: [
      { icao: "KSFO", iata: "SFO", location: "San Francisco", lat: 37.618999, lon: -122.375 },
      { icao: "KLAX", iata: "LAX", location: "Los Angeles", lat: 33.942501, lon: -118.407997 },
    ],
  };
  const NO_COORDS_ROW = {
    callsign: "SWA1234",
    airport_codes: "KSFO-KLAX",
    _airports: [
      { icao: "KSFO", iata: "SFO", location: "San Francisco" },
      { icao: "KLAX", iata: "LAX", location: "Los Angeles" },
    ],
  };
  const UAL1375_ROW = {
    callsign: "UAL1375",
    airport_codes: "KONT-KSFO-KORD",
    _airports: [
      { icao: "KONT", iata: "ONT", location: "Ontario", lat: 34.056, lon: -117.600998 },
      { icao: "KSFO", iata: "SFO", location: "San Francisco", lat: 37.618999, lon: -122.375 },
      { icao: "KORD", iata: "ORD", location: "Chicago", lat: 41.9786, lon: -87.9048 },
    ],
  };

  async function warm(row: typeof SFO_LAX_ROW | typeof NO_COORDS_ROW | typeof UAL1375_ROW) {
    const fetchFn = vi.fn(async () => routeset([row])) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    await svc.prefetch([{ callsign: row.callsign, lat: 0, lng: 0 }]);
    return svc;
  }

  it("enrich stamps each plane with its own verdict from the feed's track and vertical rate", async () => {
    const svc = await warm(SFO_LAX_ROW);
    const southbound = planeAt("SWA1234", 35.8, -120.4, 140);
    const northbound = planeAt("SWA1234", 35.8, -120.4, 320);
    svc.enrich([southbound, northbound]);
    expect(southbound.route).toMatchObject({
      destIcao: "KLAX",
      confidence: "high",
      filing: "fixed",
    });
    // The reversed plane still gets the route (older apps show it as before)…
    expect(northbound.route).toMatchObject({ destIcao: "KLAX", confidence: "low", check: "track" });
    // …and the two planes do not share one mutable object.
    expect(southbound.route).not.toBe(northbound.route);
  });

  it("enrich reads the feed's vertical rate near an endpoint", async () => {
    const svc = await warm(SFO_LAX_ROW);
    const landingAtOrigin = {
      ...planeAt("SWA1234", 37.5, -122.3, 300),
      altitudeMeters: 900,
      verticalRateMps: -4,
    };
    svc.enrich([landingAtOrigin]);
    expect(landingAtOrigin.route).toMatchObject({
      confidence: "low",
      check: "descending_at_origin",
    });
  });

  it("a fixed filing with no airport coordinates is returned ungated but marked low", async () => {
    const svc = await warm(NO_COORDS_ROW);
    // Over Seattle: with coordinates the corridor gate would withhold this.
    const ac = [planeAt("SWA1234", 47.6, -122.3, 300)];
    svc.enrich(ac);
    expect(ac[0].route).toMatchObject({
      originIcao: "KSFO",
      confidence: "low",
      check: "no_coords",
    });
  });

  it("a picked leg is assessed like any other route and labelled as a leg", async () => {
    const svc = await warm(UAL1375_ROW);
    expect(
      await svc.resolve("UAL1375", {
        latitude: 37.5,
        longitude: -121.96,
        trackDeg: 300,
        altitudeMeters: 1500,
        verticalRateMps: -5,
      }),
    ).toMatchObject({ originIcao: "KONT", destIcao: "KSFO", filing: "leg", confidence: "high" });
  });

  it("resolve() without a position returns a fixed filing as low (nothing was checked)", async () => {
    const svc = await warm(SFO_LAX_ROW);
    expect(await svc.resolve("SWA1234")).toMatchObject({
      originIcao: "KSFO",
      confidence: "low",
      check: "no_position",
    });
  });

  it("resolve() joins a lookup already in flight instead of answering null", async () => {
    // The catch-time window: the poll's enrich has just kicked the lookup for
    // a plane that appeared a moment ago, and the catch asks for the same
    // callsign before it lands. This used to answer null and cost the catch
    // its route.
    let release: (r: Response) => void = () => {};
    const fetchFn = vi.fn(
      () =>
        new Promise<Response>((resolve) => {
          release = resolve;
        }),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    svc.enrich([planeAt("SWA1234", 35.8, -120.4, 140)]);
    const pending = svc.resolve("SWA1234", { latitude: 35.8, longitude: -120.4, trackDeg: 140 });
    release(routeset([SFO_LAX_ROW]));
    expect(await pending).toMatchObject({
      originIcao: "KSFO",
      destIcao: "KLAX",
      confidence: "high",
    });
    expect(fetchFn).toHaveBeenCalledTimes(1);
  });

  it("a failed in-flight lookup releases its waiters with null (no hang)", async () => {
    let fail: (e: Error) => void = () => {};
    const fetchFn = vi.fn(
      () =>
        new Promise<Response>((_, reject) => {
          fail = reject;
        }),
    ) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    svc.enrich([planeAt("SWA1234", 35.8, -120.4, 140)]);
    const pending = svc.resolve("SWA1234");
    // Standing-data host fails, then the API fallback fails.
    fail(new Error("boom"));
    await Promise.resolve();
    await Promise.resolve();
    fail(new Error("boom"));
    expect(await pending).toBeNull();
  });

  it("resolve() stops waiting on a slow in-flight lookup and answers null", async () => {
    const fetchFn = vi.fn(() => new Promise<Response>(() => {})) as unknown as typeof fetch;
    const svc = new AdsbLolRouteService({
      baseUrl: "https://example.test",
      fetchFn,
      inFlightWaitMs: 20,
    });
    svc.enrich([planeAt("SWA1234", 35.8, -120.4, 140)]);
    expect(await svc.resolve("SWA1234")).toBeNull();
  });

  it("candidates() does not widen when a track was given and the pick is still undecided", async () => {
    const svc = await warm(UAL1375_ROW);
    // Next to SFO, tracking due north: points cleanly at neither leg.
    expect(
      await svc.candidates("UAL1375", { latitude: 37.5, longitude: -121.96, trackDeg: 180 }),
    ).toEqual([]);
  });

  it("candidates() offers every leg the position allows when the pick is ambiguous", async () => {
    const svc = await warm(UAL1375_ROW);
    // Next to SFO with no track: resolve() will not choose between arriving
    // from ONT and leaving for ORD…
    const nearSfo = { latitude: 37.5, longitude: -121.96, trackDeg: null };
    expect(await svc.resolve("UAL1375", nearSfo)).toBeNull();
    // …but a guess naming either leg's endpoint can still be verified.
    const legs = (await svc.candidates("UAL1375", nearSfo)).map(
      (r) => `${r.originIcao}→${r.destIcao}`,
    );
    expect(legs).toEqual(["KONT→KSFO", "KSFO→KORD"]);
    // A decisive pick narrows it to the one leg.
    const arriving = await svc.candidates("UAL1375", { ...nearSfo, trackDeg: 300 });
    expect(arriving.map((r) => r.destIcao)).toEqual(["KSFO"]);
    // Off every corridor: nothing to verify against.
    expect(
      await svc.candidates("UAL1375", { latitude: 47.6, longitude: -122.3, trackDeg: 300 }),
    ).toEqual([]);
  });
});
