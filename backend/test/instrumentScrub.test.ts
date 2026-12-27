import type { ErrorEvent } from "@sentry/node";
import { describe, expect, it } from "vitest";
import { redactUrlLocation, scrubEvent, scrubTransaction } from "../src/instrument.js";

/**
 * These assert the LAST line of defence before an event leaves the process.
 * Importing instrument.ts runs its module body, which is safe here: with no
 * SENTRY_DSN in the test env it takes the "disabled" branch and calls no init.
 */
function event(request: ErrorEvent["request"]): ErrorEvent {
  return { type: undefined, request } as ErrorEvent;
}

describe("scrubEvent", () => {
  it("redacts the authorization header whatever case the client sent", () => {
    for (const name of ["authorization", "Authorization", "AUTHORIZATION"]) {
      const scrubbed = scrubEvent(
        event({ headers: { [name]: "Bearer tsp_live_secret", "user-agent": "Tailspot/1.1.0" } }),
      );
      expect(scrubbed.request?.headers?.[name]).toBe("[redacted]");
      // Everything else survives — the point is to keep the event useful.
      expect(scrubbed.request?.headers?.["user-agent"]).toBe("Tailspot/1.1.0");
      expect(JSON.stringify(scrubbed)).not.toContain("tsp_live_secret");
    }
  });

  it("redacts the observer coordinates from a catch body but keeps the rest", () => {
    const scrubbed = scrubEvent(
      event({
        data: {
          icao24: "a1b2c3",
          caughtAt: 1_780_000_000,
          observer: { lat: 37.8715, lon: -122.273, headingDeg: 190 },
        },
      }),
    );
    const data = scrubbed.request?.data as Record<string, unknown>;
    expect(data.observer).toBe("[redacted: observer coordinates]");
    expect(data.icao24).toBe("a1b2c3");
    expect(JSON.stringify(scrubbed)).not.toContain("37.87");
    expect(JSON.stringify(scrubbed)).not.toContain("-122.27");
  });

  it("leaves events without request data alone", () => {
    expect(() => scrubEvent(event(undefined))).not.toThrow();
    expect(scrubEvent(event({ data: "raw string body" })).request?.data).toBe("raw string body");
    expect(scrubEvent(event({ headers: {} })).request?.headers).toEqual({});
  });

  it("blanks the bounding box in the request URL and query string", () => {
    const scrubbed = scrubEvent(
      event({
        url: "https://api.tailspot.app/v1/aircraft?lamin=37.5&lomin=-122.6&lamax=38.1&lomax=-121.9&v=2",
        query_string: "lamin=37.5&lomin=-122.6&lamax=38.1&lomax=-121.9&v=2",
      }),
    );
    expect(scrubbed.request?.url).toBe(
      "https://api.tailspot.app/v1/aircraft?lamin=-&lomin=-&lamax=-&lomax=-&v=2",
    );
    expect(scrubbed.request?.query_string).toBe("lamin=-&lomin=-&lamax=-&lomax=-&v=2");
    expect(JSON.stringify(scrubbed)).not.toContain("37.5");
    expect(JSON.stringify(scrubbed)).not.toContain("122.6");
  });

  it("drops a query string that is not plain text", () => {
    const scrubbed = scrubEvent(event({ query_string: [["lat", "37.87"]] }));
    expect(scrubbed.request?.query_string).toBe("[redacted]");
    expect(scrubEvent(event({ query_string: { lat: "37.87" } })).request?.query_string).toBe(
      "[redacted]",
    );
  });

  it("blanks upstream feed coordinates in breadcrumbs and exception text", () => {
    const e = event({ url: "https://api.tailspot.app/v1/aircraft" });
    e.breadcrumbs = [
      {
        category: "http",
        message: "GET https://opendata.adsb.fi/api/v3/lat/37.75/lon/-122.25/dist/30",
        data: { url: "https://api.adsb.lol/v2/point/37.75/-122.25/30", status_code: 429 },
      },
    ];
    e.exception = {
      values: [
        { type: "Error", value: "GET https://re-api.adsb.lol/?circle=37.75,-122.25,30 429" },
      ],
    };
    const text = JSON.stringify(scrubEvent(e));
    expect(text).not.toContain("37.75");
    expect(text).not.toContain("122.25");
    expect(text).toContain("/api/v3/lat/-/lon/-/dist/30");
    expect(text).toContain("/v2/point/-/-/30");
    expect(text).toContain("?circle=-");
    expect(text).toContain("429");
  });
});

describe("scrubTransaction", () => {
  it("blanks location in span descriptions, span data and the trace context", () => {
    const scrubbed = scrubTransaction({
      type: "transaction",
      request: { url: "https://api.tailspot.app/v1/routes/UAL1?lat=37.6&lng=-122.4" },
      contexts: {
        trace: { trace_id: "t", span_id: "s", data: { "url.query": "?lat=37.6&lng=-122.4" } },
      },
      spans: [
        {
          span_id: "a",
          trace_id: "t",
          start_timestamp: 0,
          description: "GET https://opendata.adsb.fi/api/v3/lat/37.75/lon/-122.25/dist/30",
          data: { "url.full": "https://opendata.adsb.fi/api/v3/lat/37.75/lon/-122.25/dist/30" },
        },
      ],
    } as Parameters<typeof scrubTransaction>[0]);
    const text = JSON.stringify(scrubbed);
    for (const leak of ["37.6", "122.4", "37.75", "122.25"]) expect(text).not.toContain(leak);
    expect(text).toContain("/v1/routes/UAL1?lat=-&lng=-");
  });
});

describe("redactUrlLocation", () => {
  it("leaves text without a location alone", () => {
    expect(redactUrlLocation("GET /v1/leaderboard?window=week 500")).toBe(
      "GET /v1/leaderboard?window=week 500",
    );
    expect(redactUrlLocation("/v1/metadata/a1b2c3")).toBe("/v1/metadata/a1b2c3");
  });
});
