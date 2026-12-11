import { describe, expect, it } from "vitest";
import {
  MAX_TITLE_LENGTH,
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
    ).toBe("On backup feed, users unaffected: adsb.fi is down (HTTP 521), 6 min so far");
  });

  it("backup feed in use: never says users are fine while the backup is failing", () => {
    expect(backupFeedInUseTitle(PAIR, 65 * 60_000, timeout(), false)).toBe(
      "Main feed down, backup failing too: adsb.fi is timing out, 65 min so far",
    );
  });

  it("outage: names both feeds and the user impact", () => {
    expect(feedOutageTitle(PAIR, 16 * 60_000)).toBe(
      "OUTAGE, users see errors: adsb.fi and adsb.lol re-api both failing, 16 min so far",
    );
    expect(feedOutageTitle("adsbfi", 5 * 60_000)).toBe(
      "OUTAGE, users see errors: adsb.fi is failing, 5 min so far",
    );
  });

  it("feed refusing us: says what to check", () => {
    expect(feedRefusingTitle("adsbfi", http(429))).toBe(
      "adsb.fi is rate-limiting us (HTTP 429): check our request rate before it bans the IP",
    );
    expect(feedRefusingTitle("adsblolreapi", http(403))).toBe(
      "adsb.lol re-api is refusing us (HTTP 403): check if our IP or API key is blocked",
    );
    expect(feedRefusingTitle("adsbfi", new Error("?"))).toBe(
      "adsb.fi is refusing our requests: check our request rate and if we are blocked",
    );
  });

  it("backup budget: paced is harmless, spent says until when", () => {
    const event = { provider: "adsblolreapi", usedThisHour: 120, usedToday: 400, limits: LIMITS };
    expect(backupBudgetTitle({ ...event, reason: "pace" })).toBe(
      "Backup feed rationed (adsb.lol re-api 120/300 this hour): planes up to 30 s old, nothing to do",
    );
    expect(backupBudgetTitle({ ...event, reason: "hour", usedThisHour: 300 })).toBe(
      "Backup feed off until the next hour (adsb.lol re-api 300/300 this hour): errors if main feed fails",
    );
    expect(backupBudgetTitle({ ...event, reason: "day", usedToday: 1000 })).toBe(
      "Backup feed off until 00:00 UTC (adsb.lol re-api 1000/1000 today): errors if main feed fails",
    );
  });

  it("request cap, API errors and the website", () => {
    expect(feedRequestCapTitle(7 * 60_000)).toBe(
      "At our feed request cap, 7 min so far: users get planes up to 30 s old",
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
    ).toBe("API errors: 12% failed (10 of 83 in 5 min). Mostly /v1/aircraft (8), /v1/catches (2)");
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
      "Invite links broken: tailspot.app app-link file is not loading (HTTP 404, 3 checks in a row)",
    );
  });

  it("the part Sentry shows holds the whole title, at its longest", () => {
    // Sentry cuts a title at about 100 characters: the worst realistic inputs.
    const slow = new SlowPrimaryError("adsbfi", "adsblolreapi", 2500);
    const spent = { provider: "adsblolreapi", usedThisHour: 300, usedToday: 1000, limits: LIMITS };
    const titles = [
      backupFeedInUseTitle(PAIR, 23 * 60 * 60_000, slow),
      backupFeedInUseTitle(PAIR, 23 * 60 * 60_000, http(429), false),
      feedOutageTitle(PAIR, 23 * 60 * 60_000),
      feedRefusingTitle("adsblolreapi", http(429)),
      feedRefusingTitle("adsblolreapi", http(403)),
      backupBudgetTitle({ ...spent, reason: "pace" }),
      backupBudgetTitle({ ...spent, reason: "hour" }),
      backupBudgetTitle({ ...spent, reason: "day" }),
      feedRequestCapTitle(23 * 60 * 60_000),
    ];
    for (const title of titles) {
      expect(title.length, title).toBeLessThanOrEqual(MAX_TITLE_LENGTH);
    }
  });

  it("feedPair copes with a single feed and an unknown name", () => {
    expect(feedPair("adsbfi+adsblol")).toEqual({ primary: "adsb.fi", backup: "adsb.lol" });
    expect(feedPair("fixture")).toEqual({ primary: "fixture", backup: undefined });
  });
});
