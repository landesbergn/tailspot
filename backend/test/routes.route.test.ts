import type { FastifyInstance } from "fastify";
import { afterEach, describe, expect, it, vi } from "vitest";
import { buildApp } from "../src/app.js";
import { AdsbLolRouteService } from "../src/providers/adsblolRoutes.js";
import type { AircraftRoute } from "../src/providers/types.js";

/**
 * GET /v1/routes/:callsign — the catch route-backfill endpoint, end to end via
 * app.inject() with an injected fake resolver (no network, no DB). The
 * resolver seam is what production wires to AdsbLolRouteService; its resolve()
 * behaviour has its own unit test below.
 */
describe("GET /v1/routes/:callsign", () => {
  let app: FastifyInstance;

  afterEach(async () => {
    await app?.close();
  });

  const route: AircraftRoute = {
    originIcao: "RJTT",
    destIcao: "KSFO",
    originName: "Tokyo",
    destName: "San Francisco",
  };

  it("returns the resolved route, uppercasing the callsign", async () => {
    const resolve = vi.fn(async () => route);
    app = await buildApp({ routeResolver: { resolve }, rateLimitNow: () => 0 });
    const res = await app.inject({ method: "GET", url: "/v1/routes/ana858" });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ callsign: "ANA858", route });
    expect(resolve).toHaveBeenCalledWith("ANA858", undefined);
  });

  it("passes lat/lng/track through to the resolver for leg picking", async () => {
    const resolve = vi.fn(async () => route);
    app = await buildApp({ routeResolver: { resolve }, rateLimitNow: () => 0 });
    const res = await app.inject({
      method: "GET",
      url: "/v1/routes/UAL1375?lat=37.5&lng=-121.96&track=300",
    });
    expect(res.statusCode).toBe(200);
    expect(resolve).toHaveBeenCalledWith("UAL1375", {
      latitude: 37.5,
      longitude: -121.96,
      trackDeg: 300,
      altitudeMeters: null,
      verticalRateMps: null,
    });
  });

  it("passes alt/vrate through for the arrival-versus-departure check; junk is dropped", async () => {
    const resolve = vi.fn(async () => route);
    app = await buildApp({ routeResolver: { resolve }, rateLimitNow: () => 0 });
    await app.inject({
      method: "GET",
      url: "/v1/routes/UAL1375?lat=37.5&lng=-121.96&track=300&alt=1500&vrate=-4.5",
    });
    expect(resolve).toHaveBeenLastCalledWith("UAL1375", {
      latitude: 37.5,
      longitude: -121.96,
      trackDeg: 300,
      altitudeMeters: 1500,
      verticalRateMps: -4.5,
    });
    await app.inject({
      method: "GET",
      url: "/v1/routes/UAL1375?lat=37.5&lng=-121.96&alt=abc&vrate=9999",
    });
    expect(resolve).toHaveBeenLastCalledWith("UAL1375", {
      latitude: 37.5,
      longitude: -121.96,
      trackDeg: null,
      altitudeMeters: null,
      verticalRateMps: null,
    });
  });

  it("serves the route's confidence fields as the resolver returned them (additive)", async () => {
    const checked = {
      ...route,
      confidence: "low" as const,
      filing: "fixed" as const,
      check: "track",
    };
    app = await buildApp({
      routeResolver: { resolve: async () => checked },
      rateLimitNow: () => 0,
    });
    const res = await app.inject({ method: "GET", url: "/v1/routes/ANA858?lat=37.5&lng=-121.96" });
    expect(res.json().route).toEqual(checked);
  });

  it("position without track resolves with trackDeg null; malformed/partial position degrades to none", async () => {
    const resolve = vi.fn(async () => route);
    app = await buildApp({ routeResolver: { resolve }, rateLimitNow: () => 0 });

    await app.inject({ method: "GET", url: "/v1/routes/UAL1375?lat=37.5&lng=-121.96" });
    expect(resolve).toHaveBeenLastCalledWith("UAL1375", {
      latitude: 37.5,
      longitude: -121.96,
      trackDeg: null,
      altitudeMeters: null,
      verticalRateMps: null,
    });

    // lat alone, junk values, out-of-range → position dropped, never a 400.
    for (const qs of ["lat=37.5", "lat=abc&lng=-121.96", "lat=95&lng=-121.96"]) {
      const res = await app.inject({ method: "GET", url: `/v1/routes/UAL1375?${qs}` });
      expect(res.statusCode, qs).toBe(200);
      expect(resolve).toHaveBeenLastCalledWith("UAL1375", undefined);
    }
  });

  it("returns route: null as a normal 200 when nothing is on file", async () => {
    app = await buildApp({
      routeResolver: { resolve: async () => null },
      rateLimitNow: () => 0,
    });
    const res = await app.inject({ method: "GET", url: "/v1/routes/N4521C" });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ callsign: "N4521C", route: null });
  });

  it("rejects garbage callsigns without touching the resolver", async () => {
    const resolve = vi.fn(async () => null);
    app = await buildApp({ routeResolver: { resolve }, rateLimitNow: () => 0 });
    for (const bad of ["a", "waytoolongcallsign", "AN%858"]) {
      const res = await app.inject({
        method: "GET",
        url: `/v1/routes/${encodeURIComponent(bad)}`,
      });
      expect(res.statusCode, bad).toBe(400);
    }
    expect(resolve).not.toHaveBeenCalled();
  });

  it("maps a resolver failure to 502 (client retries a later pass)", async () => {
    app = await buildApp({
      routeResolver: {
        resolve: async () => {
          throw new Error("upstream down");
        },
      },
      rateLimitNow: () => 0,
    });
    const res = await app.inject({ method: "GET", url: "/v1/routes/ANA858" });
    expect(res.statusCode).toBe(502);
  });

  it("rate limits per IP with Retry-After", async () => {
    app = await buildApp({
      routeResolver: { resolve: async () => null },
      rateLimitNow: () => 0, // frozen clock → the bucket never refills
    });
    let limited = 0;
    for (let i = 0; i < 125; i++) {
      const res = await app.inject({ method: "GET", url: "/v1/routes/ANA858" });
      if (res.statusCode === 429) {
        limited++;
        expect(res.headers["retry-after"]).toBeDefined();
      }
    }
    expect(limited).toBe(5); // capacity 120/min
  });

  it("is absent when no resolver is configured", async () => {
    app = await buildApp({ rateLimitNow: () => 0 }); // NODE_ENV=test → no default service
    const res = await app.inject({ method: "GET", url: "/v1/routes/ANA858" });
    expect(res.statusCode).toBe(404);
  });
});

describe("AdsbLolRouteService.resolve", () => {
  it("cache-first: one upstream GET, then map reads", async () => {
    const fetchFn = vi.fn(
      async () =>
        new Response(
          JSON.stringify({
            callsign: "ANA858",
            airport_codes: "RJTT-KSFO",
            _airports: [
              { icao: "RJTT", location: "Tokyo" },
              { icao: "KSFO", location: "San Francisco" },
            ],
          }),
          { status: 200 },
        ),
    );
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    const first = await svc.resolve("ANA858");
    expect(first).toMatchObject({
      originIcao: "RJTT",
      destIcao: "KSFO",
      originName: "Tokyo",
      destName: "San Francisco",
    });
    const second = await svc.resolve("ANA858");
    expect(second).toEqual(first);
    expect(fetchFn).toHaveBeenCalledTimes(1);
  });

  it("negative-caches a 404 as null", async () => {
    const fetchFn = vi.fn(async () => new Response("", { status: 404 }));
    const svc = new AdsbLolRouteService({ baseUrl: "https://example.test", fetchFn });
    expect(await svc.resolve("N4521C")).toBeNull();
    expect(await svc.resolve("N4521C")).toBeNull();
    expect(fetchFn).toHaveBeenCalledTimes(1);
  });
});
