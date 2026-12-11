import * as Sentry from "@sentry/node";
import type { ErrorEvent } from "@sentry/node";
import type { FastifyBaseLogger } from "fastify";
import { afterAll, beforeAll, describe, expect, it } from "vitest";
import { ALERT_SOURCE, errorDetail, reportToSentry } from "../src/monitoring/report.js";
import { UpstreamError } from "../src/providers/types.js";

// The real SDK with the request integration on, and nothing sent: beforeSend
// keeps each event and drops it.
const sent: ErrorEvent[] = [];
const log = { warn: () => undefined } as unknown as FastifyBaseLogger;

beforeAll(() => {
  Sentry.init({
    dsn: "https://public@o0.ingest.sentry.io/0",
    defaultIntegrations: false,
    integrations: [Sentry.requestDataIntegration()],
    beforeSend: (event) => {
      sent.push(event);
      return null;
    },
  });
});

afterAll(async () => {
  await Sentry.close();
});

async function reportInsideRequest(
  ...args: Parameters<typeof reportToSentry> extends [unknown, ...infer Rest] ? Rest : never
): Promise<ErrorEvent> {
  sent.length = 0;
  await Sentry.withIsolationScope(async (isolation) => {
    // What the HTTP integration records for the request an alert fires inside.
    isolation.setTransactionName("GET /readyz");
    isolation.setSDKProcessingMetadata({
      normalizedRequest: {
        method: "GET",
        url: "https://api.tailspot.app/readyz",
        headers: { "user-agent": "SentryUptimeBot/1.0" },
      },
    });
    reportToSentry(log, ...args);
    await expect.poll(() => sent.length, { timeout: 10_000 }).toBe(1);
  });
  return sent[0] as ErrorEvent;
}

describe("reportToSentry", () => {
  it("files an alert under the monitor, not the request that tripped it", async () => {
    const event = await reportInsideRequest("On backup feed", "error", ["position-feed-fallback"], {
      minutes_so_far: 6,
    });

    expect(event.message).toBe("On backup feed");
    expect(event.level).toBe("error");
    expect(event.fingerprint).toEqual(["position-feed-fallback"]);
    expect(event.transaction).toBe(ALERT_SOURCE);
    expect(event.request).toBeUndefined();
    expect(event.tags).toMatchObject({ alert: "position-feed-fallback" });
    expect(event.extra).toMatchObject({ minutes_so_far: 6 });
  });

  it("leaves the request's own scope as it was", async () => {
    await Sentry.withIsolationScope(async (isolation) => {
      isolation.setTransactionName("GET /v1/aircraft");
      sent.length = 0;
      reportToSentry(log, "alert", "warning", ["a"]);
      await expect.poll(() => sent.length, { timeout: 10_000 }).toBe(1);
      Sentry.captureMessage("an ordinary event");
      await expect.poll(() => sent.length, { timeout: 10_000 }).toBe(2);
      expect(sent[1]?.transaction).toBe("GET /v1/aircraft");
      expect(sent[1]?.tags?.alert).toBeUndefined();
    });
  });
});

describe("errorDetail", () => {
  it("is the message, with the cause when the message does not carry it", () => {
    expect(errorDetail(new UpstreamError("adsbfi returned HTTP 521 (retry-after=120)"))).toBe(
      "adsbfi returned HTTP 521 (retry-after=120)",
    );
    expect(errorDetail(new UpstreamError("adsbfi request failed", new Error("aborted")))).toBe(
      "adsbfi request failed (cause: aborted)",
    );
    expect(errorDetail("plain")).toBe("plain");
  });
});
