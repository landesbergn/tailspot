import { describe, expect, it } from "vitest";
import {
  apiErrorRateTitle,
  backupBudgetTitle,
  backupFeedInUseTitle,
  feedOutageTitle,
  feedPair,
  feedProblem,
  feedRefusingTitle,
  feedRequestCapTitle,
  siteDownTitle,
} from "../src/monitoring/alertTitles.js";
import { CircuitOpenError } from "../src/providers/circuitBreaker.js";
import { SlowPrimaryError } from "../src/providers/fallback.js";
import { UpstreamError } from "../src/providers/types.js";

const PAIR = "adsbfi+adsblolreapi";
const LIMITS = { perHour: 300, perDay: 1000, hourBurst: 20 };
const http = (status: number) =>
  new UpstreamError(`adsbfi returned HTTP ${status} (retry-after=120)`, undefined, { status });
const timeout = () => {
  const abort = new Error("This operation was aborted");
  abort.name = "AbortError";
  return new UpstreamError("adsbfi request failed", abort);
};

describe("feedProblem", () => {
  it("says what the feed did, in plain words", () => {
    expect(feedProblem(http(521))).toBe("is down (HTTP 521)");
    expect(feedProblem(http(429))).toBe("is rate-limiting us (HTTP 429)");
    expect(feedProblem(http(403))).toBe("is refusing us (HTTP 403)");
    expect(feedProblem(timeout())).toBe("is timing out");
    expect(feedProblem(new SlowPrimaryError("adsbfi", "adsblolreapi", 2000))).toBe(
      "is slow (no answer in 2 s)",
    );
    expect(feedProblem(new UpstreamError("adsbfi returned no aircraft array"))).toBe(
      "is sending bad answers",
    );
    expect(feedProblem(new UpstreamError("adsbfi request failed", new Error("ECONNRESET")))).toBe(
      "is not answering",
    );
    expect(feedProblem("boom")).toBe("is not answering");
  });

  it("reports what opened a circuit, not the open circuit", () => {
    expect(feedProblem(new CircuitOpenError("adsbfi", 90_000, http(521)))).toBe(
      "is down (HTTP 521)",
    );
    expect(feedProblem(new CircuitOpenError("adsbfi", undefined, timeout()))).toBe("is timing out");
  });
});

describe("alert titles", () => {
  it("backup feed in use: names the primary, its fault, and that users are fine", () => {
    // The 2026-12-11 01:37 UTC alert, which read "Position feed fallback
    // sustained for ~6 min".
    expect(
      backupFeedInUseTitle(PAIR, 359_913, new CircuitOpenError("adsbfi", 120_000, http(521))),
    ).toBe(
      "On backup feed: adsb.fi is down (HTTP 521), 6 min so far. Users still get planes; nothing to do",
    );
  });

  it("outage: names both feeds and the user impact", () => {
    expect(feedOutageTitle(PAIR, 16 * 60_000)).toBe(
      "OUTAGE: no live plane data, 16 min so far. adsb.fi and adsb.lol re-api both failing; users see errors",
    );
    expect(feedOutageTitle("adsbfi", 5 * 60_000)).toBe(
      "OUTAGE: no live plane data, 5 min so far. adsb.fi is failing; users see errors",
    );
  });

  it("feed refusing us: says what to check", () => {
    expect(feedRefusingTitle("adsbfi", http(429))).toBe(
      "adsb.fi is rate-limiting us (HTTP 429). Check our request rate: repeats can get the IP banned",
    );
    expect(feedRefusingTitle("adsblolreapi", http(403))).toBe(
      "adsb.lol re-api is refusing us (HTTP 403). Check whether our IP or API key is blocked",
    );
    expect(feedRefusingTitle("adsbfi", new Error("?"))).toBe(
      "adsb.fi is refusing our requests. Check our request rate and whether we are blocked",
    );
  });

  it("backup budget: paced is harmless, spent says until when", () => {
    const event = { provider: "adsblolreapi", usedThisHour: 120, usedToday: 400, limits: LIMITS };
    expect(backupBudgetTitle({ ...event, reason: "pace" })).toBe(
      "Backup feed rationed: adsb.lol re-api requests are ahead of pace (120/300 this hour). Users get planes up to 30 s old; nothing to do",
    );
    expect(backupBudgetTitle({ ...event, reason: "hour", usedThisHour: 300 })).toBe(
      "Backup feed off until the next hour: adsb.lol re-api request budget spent (300/300 this hour). Users see errors if the main feed fails",
    );
    expect(backupBudgetTitle({ ...event, reason: "day", usedToday: 1000 })).toBe(
      "Backup feed off until 00:00 UTC: adsb.lol re-api request budget spent (1000/1000 today). Users see errors if the main feed fails",
    );
  });

  it("request cap, API errors and the website", () => {
    expect(feedRequestCapTitle(7 * 60_000)).toBe(
      "At our feed request cap, 7 min so far: more active areas than we can refresh. Users get planes up to 30 s old",
    );
    expect(
      apiErrorRateTitle({
        errors: 10,
        total: 83,
        windowMs: 5 * 60_000,
        routes: [
          { route: "/v1/aircraft", errors: 8 },
          { route: "/v1/catches", errors: 2 },
        ],
      }),
    ).toBe(
      "API errors: 12% of requests failed (10 of 83 in 5 min). Mostly /v1/aircraft (8), /v1/catches (2)",
    );
    expect(
      siteDownTitle({ url: "https://tailspot.app/", consecutiveFailures: 3, error: "HTTP 502" }),
    ).toBe("Website down: tailspot.app is not loading (HTTP 502, 3 checks in a row)");
    expect(
      siteDownTitle({
        url: "https://tailspot.app/.well-known/apple-app-site-association",
        consecutiveFailures: 3,
        error: "HTTP 404",
      }),
    ).toBe(
      "Invite links broken: tailspot.app is not serving its app-link file (HTTP 404, 3 checks in a row)",
    );
  });

  it("feedPair copes with a single feed and an unknown name", () => {
    expect(feedPair("adsbfi+adsblol")).toEqual({ primary: "adsb.fi", backup: "adsb.lol" });
    expect(feedPair("fixture")).toEqual({ primary: "fixture", backup: undefined });
  });
});
