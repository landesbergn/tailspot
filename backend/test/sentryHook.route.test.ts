import { createHmac } from "node:crypto";
import Fastify, { type FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { RateLimiter } from "../src/identity/rateLimiter.js";
import {
  registerSentryHookRoute,
  startsTriage,
  summariseSentryHook,
  triageFireUrl,
} from "../src/routes/sentryHook.js";

/**
 * POST /v1/hooks/sentry — a signed Sentry webhook in, one fire request out.
 *
 * Asserts the fence (every refusal is the answer an unknown path gets: nothing
 * configured, one secret missing, a secret too short, a fire URL on another
 * host, a missing or wrong signature), what is sent (URL, headers, and a body
 * holding the summary and nothing else from the payload), the 10-minute
 * de-dup, the hourly cap, that the answer does not wait for the fire request,
 * a failed fire request (logged, and the next alert relays), which resources
 * and actions start a run, the 1 MB body limit on this route alone and only
 * while it is on,
 * and the per-IP limit, taken before the signature and answered with the same 404.
 *
 * Every value here is made up for the test.
 */

const SECRET = "hook-secret-0123456789abcdefghijklmnopqrstuv"; // 44 characters
const FIRE_URL = "https://api.anthropic.com/v1/claude_code/routines/trig_test/fire";
const FIRE_TOKEN = "fire-token-for-tests";
const URL_PATH = "/v1/hooks/sentry";

interface Fired {
  url: string;
  init: RequestInit;
}

/** A Sentry issue-alert webhook body, with the kinds of things that must not be forwarded. */
function eventAlert(issueId: string, extra: Record<string, unknown> = {}) {
  return {
    action: "triggered",
    installation: { uuid: "11111111-2222-3333-4444-555555555555" },
    actor: { type: "application", id: "sentry", name: "Sentry" },
    data: {
      event: {
        issue_id: issueId,
        title: "TypeError: boom",
        level: "error",
        web_url: `https://sentry.io/organizations/acme/issues/${issueId}/events/abc/`,
        issue_url: `https://sentry.io/api/0/issues/${issueId}/`,
        url: "https://sentry.io/api/0/projects/acme/api/events/abc/",
        message: "PRIVATE-MESSAGE",
        culprit: "PRIVATE-CULPRIT",
        user: { ip_address: "198.51.100.23", email: "person@example.com" },
        request: { url: "https://api.example.com/PRIVATE-PATH", headers: [["Cookie", "PRIVATE"]] },
        ...extra,
      },
      triggered_rule: "Any new issue",
      issue_alert: { title: "Any new issue", settings: [] },
    },
  };
}

describe("POST /v1/hooks/sentry", () => {
  let app: FastifyInstance | undefined;
  let fired: Fired[] = [];
  let clock = 0;
  /**
   * What the stubbed fire request does next: a status code, "throw" (the
   * request rejects), "throw-sync" (the call itself throws) or "hold" (it
   * stays open until `release` is called).
   */
  let fireAnswer: number | "throw" | "throw-sync" | "hold" = 200;
  let release: Array<(status: number) => void> = [];
  /** The status of each fire request that has ended, in order. */
  let settled: Array<number | null> = [];
  let waiting: Array<() => void> = [];
  let unhandled: unknown[] = [];
  const onUnhandled = (reason: unknown) => unhandled.push(reason);

  beforeEach(() => {
    process.on("unhandledRejection", onUnhandled);
  });

  afterEach(async () => {
    for (const open of release) open(200);
    await app?.close();
    app = undefined;
    // One turn of the event loop, so a rejection nobody handled is reported.
    await new Promise<void>((resolve) => setImmediate(resolve));
    process.off("unhandledRejection", onUnhandled);
    expect(unhandled).toEqual([]);
    fired = [];
    clock = 0;
    fireAnswer = 200;
    release = [];
    settled = [];
    waiting = [];
    unhandled = [];
  });

  const fetchFn = ((input: RequestInfo | URL, init?: RequestInit) => {
    fired.push({ url: String(input), init: init ?? {} });
    if (fireAnswer === "throw-sync") throw new Error("PRIVATE-SYNC-FAILURE");
    if (fireAnswer === "throw") return Promise.reject(new Error("connect ECONNREFUSED"));
    if (fireAnswer === "hold") {
      return new Promise<Response>((resolve) => {
        release.push((status) => resolve(new Response("{}", { status })));
      });
    }
    return Promise.resolve(new Response("{}", { status: fireAnswer }));
  }) as typeof fetch;

  const onFireSettled = (status: number | null) => {
    settled.push(status);
    for (const wake of waiting.splice(0)) wake();
  };

  /**
   * Wait until every fire request started so far has ended and been logged.
   * The route answers before the fire request is done, so a test that looks
   * at its outcome waits here. No timer: the route calls `onFireSettled`.
   */
  async function flush(): Promise<void> {
    while (settled.length < fired.length) {
      await new Promise<void>((resolve) => waiting.push(resolve));
    }
  }

  async function build(
    config: { secret?: string; fireUrl?: string; fireToken?: string } = {
      secret: SECRET,
      fireUrl: FIRE_URL,
      fireToken: FIRE_TOKEN,
    },
    extra: { logStream?: { write(line: string): void } } = {},
  ): Promise<FastifyInstance> {
    await app?.close();
    app = await buildApp({
      sentryHook: { ...config, fetchFn, onFireSettled },
      // The test moves this clock by hand; it also drives the rate limiters.
      rateLimitNow: () => clock,
      ...extra,
    });
    return app;
  }

  const sign = (raw: string, secret = SECRET) =>
    createHmac("sha256", secret).update(raw, "utf8").digest("hex");

  /** Post `payload` as Sentry would. `signature: undefined` signs it; `null` sends none. */
  function post(
    a: FastifyInstance,
    payload: unknown,
    o: { signature?: string | null; resource?: string; ip?: string } = {},
  ) {
    const raw = typeof payload === "string" ? payload : JSON.stringify(payload);
    const signature = o.signature === undefined ? sign(raw) : o.signature;
    return a.inject({
      method: "POST",
      url: URL_PATH,
      headers: {
        "content-type": "application/json",
        "sentry-hook-resource": o.resource ?? "event_alert",
        ...(signature === null ? {} : { "sentry-hook-signature": signature }),
        ...(o.ip === undefined ? {} : { "fly-client-ip": o.ip }),
      },
      payload: raw,
    });
  }

  /** What an unknown path answers, with this route's path in it. */
  async function unknownPathAnswer(a: FastifyInstance) {
    const res = await a.inject({
      method: "POST",
      url: "/v1/hooks/nothing-here",
      headers: { "content-type": "application/json" },
      payload: "{}",
    });
    expect(res.statusCode).toBe(404);
    return {
      body: res.body.replace("/v1/hooks/nothing-here", URL_PATH),
      contentType: res.headers["content-type"],
    };
  }

  it("answers like an unknown path until all three secrets are set", async () => {
    const configs = [
      {},
      { fireUrl: FIRE_URL, fireToken: FIRE_TOKEN },
      { secret: SECRET, fireToken: FIRE_TOKEN },
      { secret: SECRET, fireUrl: FIRE_URL },
      { secret: SECRET, fireUrl: FIRE_URL, fireToken: "" },
    ];
    for (const config of configs) {
      const a = await build(config);
      const unknown = await unknownPathAnswer(a);
      // Signed with the right secret: it still does not exist.
      const res = await post(a, eventAlert("1"));
      expect(res.statusCode).toBe(404);
      expect(res.body).toBe(unknown.body);
      expect(res.headers["content-type"]).toBe(unknown.contentType);
    }
    expect(fired).toHaveLength(0);
  });

  it("treats a secret under 32 characters as not set, and says so once without the value", async () => {
    const short = "only-31-characters-long-secret!";
    expect(short).toHaveLength(31);
    const lines: string[] = [];
    const a = await build(
      { secret: short, fireUrl: FIRE_URL, fireToken: FIRE_TOKEN },
      { logStream: { write: (line) => lines.push(line) } },
    );
    const raw = JSON.stringify(eventAlert("1"));
    expect((await post(a, raw, { signature: sign(raw, short) })).statusCode).toBe(404);
    expect(fired).toHaveLength(0);
    expect(lines.filter((l) => l.includes("SENTRY_HOOK_SECRET is too short"))).toHaveLength(1);
    expect(lines.join("")).not.toContain(short);
  });

  it("is off when the fire URL is not https on api.anthropic.com", async () => {
    const bad = [
      "https://api.anthropic.com.example.net/v1/claude_code/routines/trig_test/fire",
      "https://example.net/v1/claude_code/routines/trig_test/fire",
      "http://api.anthropic.com/v1/claude_code/routines/trig_test/fire",
      "https://api.anthropic.com:8443/v1/claude_code/routines/trig_test/fire",
      "https://user:pass@api.anthropic.com/v1/claude_code/routines/trig_test/fire",
      "https://api.anthropic.com@example.net/fire",
      "not a url",
    ];
    for (const fireUrl of bad) {
      expect(triageFireUrl(fireUrl)).toBeNull();
      const lines: string[] = [];
      const a = await build(
        { secret: SECRET, fireUrl, fireToken: FIRE_TOKEN },
        { logStream: { write: (line) => lines.push(line) } },
      );
      expect((await post(a, eventAlert("1"))).statusCode).toBe(404);
      expect(lines.filter((l) => l.includes("TRIAGE_FIRE_URL is not"))).toHaveLength(1);
      expect(lines.join("")).not.toContain(fireUrl);
    }
    expect(fired).toHaveLength(0);
    expect(triageFireUrl(FIRE_URL)).toBe(FIRE_URL);
  });

  it("answers a missing or wrong signature exactly like an unknown path", async () => {
    const a = await build();
    const unknown = await unknownPathAnswer(a);
    const raw = JSON.stringify(eventAlert("1"));
    const good = sign(raw);
    const flipped = (good[0] === "0" ? "1" : "0") + good.slice(1);

    const refused = [
      await post(a, raw, { signature: null }),
      await post(a, raw, { signature: "" }),
      await post(a, raw, { signature: flipped }),
      await post(a, raw, { signature: good.slice(0, -2) }),
      await post(a, raw, { signature: `${good}00` }),
      await post(a, raw, { signature: "z".repeat(64) }),
      await post(a, raw, { signature: sign(raw, "another-secret-0123456789abcdefghijkl") }),
      // Signed for other bytes: the same JSON with different spacing.
      await post(a, raw, { signature: sign(JSON.stringify(eventAlert("1"), null, 2)) }),
      // Not JSON at all, and unsigned: no parse error gives the route away.
      await post(a, "{not json", { signature: null }),
    ];
    for (const res of refused) {
      expect(res.statusCode).toBe(404);
      expect(res.body).toBe(unknown.body);
      expect(res.headers["content-type"]).toBe(unknown.contentType);
    }
    expect(fired).toHaveLength(0);
  });

  it("relays a signed alert: the right URL and headers, and only the summary", async () => {
    const lines: string[] = [];
    const a = await build(undefined, { logStream: { write: (line) => lines.push(line) } });
    const raw = JSON.stringify(eventAlert("1117540176"));
    const signature = sign(raw);
    const res = await post(a, raw, { signature });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ ok: true, relayed: true });

    expect(fired).toHaveLength(1);
    const { url, init } = fired[0];
    expect(url).toBe(FIRE_URL);
    expect(init.method).toBe("POST");
    expect(init.headers).toEqual({
      Authorization: `Bearer ${FIRE_TOKEN}`,
      "anthropic-version": "2023-06-01",
      "anthropic-beta": "experimental-cc-routine-2026-04-01",
      "Content-Type": "application/json",
    });
    expect(init.redirect).toBe("error");
    expect(init.signal).toBeInstanceOf(AbortSignal);

    const sent = JSON.parse(String(init.body));
    expect(Object.keys(sent)).toEqual(["text"]);
    expect(JSON.parse(sent.text)).toEqual({
      source: "sentry",
      resource: "event_alert",
      action: "triggered",
      issueId: "1117540176",
      title: "TypeError: boom",
      level: "error",
      url: "https://sentry.io/organizations/acme/issues/1117540176/events/abc/",
      rule: "Any new issue",
    });
    for (const leak of ["PRIVATE", "198.51.100.23", "person@example.com", "11111111-2222"]) {
      expect(String(init.body)).not.toContain(leak);
    }

    // One line for the relay, written when the fire request ends, and no secret, signature or payload in any line.
    await flush();
    const log = lines.join("");
    const relayLines = lines.filter((l) => l.includes("sentry hook relayed"));
    expect(relayLines).toHaveLength(1);
    expect(JSON.parse(relayLines[0])).toMatchObject({ resource: "event_alert", fireStatus: 200 });
    for (const secret of [SECRET, FIRE_TOKEN, signature, "TypeError: boom", "PRIVATE"]) {
      expect(log).not.toContain(secret);
    }
  });

  it("reads an issue webhook from data.issue", async () => {
    const a = await build();
    const res = await post(
      a,
      {
        action: "created",
        data: {
          issue: {
            id: "42",
            shortId: "BACKEND-7",
            title: "x".repeat(400),
            level: "fatal",
            url: "https://sentry.io/api/0/organizations/acme/issues/42/",
            web_url: "https://acme.sentry.io/issues/42/",
            culprit: "PRIVATE-CULPRIT",
          },
        },
      },
      { resource: "issue" },
    );
    expect(res.json()).toEqual({ ok: true, relayed: true });
    const summary = JSON.parse(JSON.parse(String(fired[0].init.body)).text);
    expect(summary).toEqual({
      source: "sentry",
      resource: "issue",
      action: "created",
      issueId: "42",
      shortId: "BACKEND-7",
      title: "x".repeat(300),
      level: "fatal",
      url: "https://acme.sentry.io/issues/42/",
    });
  });

  it("drops a url that is not https on sentry.io", async () => {
    for (const web_url of [
      "https://sentry.io.example.net/issues/1/",
      "https://notsentry.io/issues/1/",
      "http://sentry.io/issues/1/",
      "https://user:pass@sentry.io/issues/1/",
      "javascript:alert(1)",
      "/issues/1/",
      42,
    ]) {
      const summary = summariseSentryHook("event_alert", {
        data: { event: { issue_id: "1", title: "t", web_url } },
      });
      expect(summary).toEqual({ resource: "event_alert", issueId: "1", title: "t" });
    }
    // And over the wire: the alert is still relayed, without the url.
    const a = await build();
    const res = await post(
      a,
      eventAlert("9", { web_url: "https://example.net/phish", issue_url: "https://example.net/x" }),
    );
    expect(res.json()).toEqual({ ok: true, relayed: true });
    const summary = JSON.parse(JSON.parse(String(fired[0].init.body)).text);
    expect(summary.url).toBeUndefined();
    expect(String(fired[0].init.body)).not.toContain("example.net");
  });

  it("summarises a metric alert and an unknown resource from what is there", () => {
    expect(
      summariseSentryHook("metric_alert", {
        action: "critical",
        data: {
          description_title: "Critical: Too many errors",
          description_text: "PRIVATE",
          web_url: "https://sentry.io/organizations/acme/alerts/rules/details/7/",
          metric_alert: { id: "4", alert_rule: { id: "7", name: "Too many errors" } },
        },
      }),
    ).toEqual({
      resource: "metric_alert",
      action: "critical",
      title: "Critical: Too many errors",
      url: "https://sentry.io/organizations/acme/alerts/rules/details/7/",
      rule: "Too many errors",
    });
    expect(
      summariseSentryHook("comment", { action: "created", data: { comment: "PRIVATE" } }),
    ).toEqual({ resource: "comment", action: "created" });
    // Wrong shapes are read as absent, never thrown on.
    expect(summariseSentryHook(undefined, { action: 7, data: [1, 2] })).toEqual({ action: "7" });
    expect(summariseSentryHook("issue", { data: { issue: "nope" } })).toEqual({
      resource: "issue",
    });
  });

  it("answers an installation webhook without relaying, and a signed non-JSON body with 400", async () => {
    const a = await build();
    const res = await post(a, { action: "created", data: {} }, { resource: "installation" });
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ ok: true, relayed: false, reason: "installation" });

    for (const raw of ["{not json", "[1,2]", '"text"', ""]) {
      const bad = await post(a, raw);
      expect(bad.statusCode).toBe(400);
      expect(bad.json()).toEqual({ error: "invalid body" });
    }
    expect(fired).toHaveLength(0);
  });

  it("relays the same issue once per 10 minutes", async () => {
    const a = await build();
    expect((await post(a, eventAlert("1"))).json()).toEqual({ ok: true, relayed: true });

    clock += 9 * 60_000 + 59_000;
    const again = await post(a, eventAlert("1", { title: "A different title" }));
    expect(again.statusCode).toBe(200);
    expect(again.json()).toEqual({ ok: true, relayed: false, reason: "duplicate" });
    // Another issue is not held back by it.
    expect((await post(a, eventAlert("2"))).json()).toEqual({ ok: true, relayed: true });
    expect(fired).toHaveLength(2);

    clock += 1_000; // 10 minutes after the first relay
    expect((await post(a, eventAlert("1"))).json()).toEqual({ ok: true, relayed: true });
    expect(fired).toHaveLength(3);
  });

  it("de-duplicates by title when there is no issue id", async () => {
    const a = await build();
    const metric = (title: string) => ({ action: "critical", data: { description_title: title } });
    const o = { resource: "metric_alert" };
    expect((await post(a, metric("Critical: Too many errors"), o)).json().relayed).toBe(true);
    expect((await post(a, metric("Critical: Too many errors"), o)).json()).toEqual({
      ok: true,
      relayed: false,
      reason: "duplicate",
    });
    expect((await post(a, metric("Resolved: Too many errors"), o)).json().relayed).toBe(true);
  });

  it("sends at most 20 fire requests per rolling hour", async () => {
    const a = await build();
    for (let i = 0; i < 20; i++) {
      expect((await post(a, eventAlert(`i${i}`))).json()).toEqual({ ok: true, relayed: true });
      clock += 60_000;
    }
    // 20 minutes in: the 21st distinct issue is held.
    const capped = await post(a, eventAlert("i20"));
    expect(capped.statusCode).toBe(200);
    expect(capped.json()).toEqual({ ok: true, relayed: false, reason: "cap" });
    expect(fired).toHaveLength(20);

    // One hour after the first fire request there is room for one more, and
    // the held issue was not recorded as a duplicate.
    clock = 60 * 60_000;
    expect((await post(a, eventAlert("i20"), { ip: "203.0.113.9" })).json()).toEqual({
      ok: true,
      relayed: true,
    });
    expect((await post(a, eventAlert("i21"), { ip: "203.0.113.9" })).json().reason).toBe("cap");
    expect(fired).toHaveLength(21);
  });

  it("answers before the fire request is done", async () => {
    const lines: string[] = [];
    const a = await build(undefined, { logStream: { write: (line) => lines.push(line) } });
    fireAnswer = "hold";

    // The fire request is open and stays open; the webhook is answered anyway.
    const res = await post(a, eventAlert("1"));
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ ok: true, relayed: true });
    expect(fired).toHaveLength(1);
    expect(settled).toHaveLength(0);
    expect(lines.filter((l) => l.includes("sentry hook relayed"))).toHaveLength(0);

    // A second delivery while it is in flight is already a duplicate.
    expect((await post(a, eventAlert("1"))).json().reason).toBe("duplicate");
    expect(fired).toHaveLength(1);

    release[0](202);
    await flush();
    expect(settled).toEqual([202]);
    expect(lines.filter((l) => l.includes("sentry hook relayed"))).toHaveLength(1);
  });

  it("logs a failed fire request and lets the next alert for the issue through", async () => {
    const lines: string[] = [];
    const a = await build(undefined, { logStream: { write: (line) => lines.push(line) } });
    const accepted = { ok: true, relayed: true };

    // Refused, unreachable, and a fetch that throws before returning a promise:
    // Sentry is told 200 each time, and none of them is left as a duplicate.
    for (const answer of [500, "throw", "throw-sync", 302] as const) {
      fireAnswer = answer;
      const res = await post(a, eventAlert("1"));
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual(accepted);
      await flush();
    }
    expect(settled).toEqual([500, null, null, 302]);

    fireAnswer = 200;
    expect((await post(a, eventAlert("1"))).json()).toEqual(accepted);
    await flush();
    expect(fired).toHaveLength(5);
    // Relayed now, so the next delivery is a duplicate again.
    expect((await post(a, eventAlert("1"))).json().reason).toBe("duplicate");

    // One line per failure, with the status and nothing about the error.
    const failures = lines
      .filter((l) => l.includes("fire request failed"))
      .map((l) => JSON.parse(l));
    expect(failures.map((l) => l.fireStatus)).toEqual([500, null, null, 302]);
    for (const failure of failures) {
      expect(failure.level).toBe(40); // warn: logged, never an error report
      expect(failure.err).toBeUndefined();
    }
    const log = lines.join("");
    for (const hidden of ["ECONNREFUSED", "PRIVATE-SYNC-FAILURE", FIRE_TOKEN, SECRET]) {
      expect(log).not.toContain(hidden);
    }
    // No 5xx was answered, and (afterEach) nothing was left unhandled.
    expect(lines.filter((l) => /"statusCode":5\d\d/.test(l))).toHaveLength(0);
  });

  it("a failed fire request frees only its own entry", async () => {
    const a = await build();
    fireAnswer = "hold";
    expect((await post(a, eventAlert("1"))).json().relayed).toBe(true);
    // 10 minutes on, the first is still open and the issue is relayed again.
    clock += 10 * 60_000;
    expect((await post(a, eventAlert("1"))).json().relayed).toBe(true);
    // The old request now fails. The newer relay's entry must stay.
    release[0](500);
    await new Promise<void>((resolve) => {
      if (settled.length >= 1) resolve();
      else waiting.push(resolve);
    });
    expect(settled).toEqual([500]);
    expect((await post(a, eventAlert("1"))).json().reason).toBe("duplicate");
    release[1](200);
    await flush();
  });

  it("gives up on a fire request that hangs, after the answer has gone out", async () => {
    await app?.close();
    app = Fastify();
    let aborted = false;
    const ended = new Promise<number | null>((resolve) => {
      registerSentryHookRoute(app as FastifyInstance, {
        secret: SECRET,
        fireUrl: FIRE_URL,
        fireToken: FIRE_TOKEN,
        ipLimiter: new RateLimiter({ capacity: 30, windowMs: 600_000 }),
        fireTimeoutMs: 20,
        onFireSettled: resolve,
        fetchFn: ((_input: RequestInfo | URL, init?: RequestInit) =>
          new Promise<Response>((_resolve, reject) => {
            init?.signal?.addEventListener("abort", () => {
              aborted = true;
              reject(new Error("aborted"));
            });
          })) as typeof fetch,
      });
    });
    const res = await post(app, eventAlert("1"));
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ ok: true, relayed: true });
    expect(await ended).toBeNull();
    expect(aborted).toBe(true);
    // Freed: the next alert for the issue starts a new fire request.
    expect((await post(app, eventAlert("1"))).json()).toEqual({ ok: true, relayed: true });
  });

  it("closing the app waits for a fire request that is under way", async () => {
    const a = await build();
    fireAnswer = "hold";
    await post(a, eventAlert("1"));
    let closed = false;
    const closing = a.close().then(() => {
      closed = true;
    });
    await new Promise<void>((resolve) => setImmediate(resolve));
    expect(closed).toBe(false);
    release[0](200);
    await closing;
    expect(settled).toEqual([200]);
  });

  it("is capped at 30 per 10 min per IP, before the signature, and answers the cap like an unknown path", async () => {
    const a = await build();
    const unknown = await unknownPathAnswer(a);
    const ip = "203.0.113.7";
    for (let i = 0; i < 30; i++) {
      const res = await post(a, eventAlert("1"), { ip, signature: i % 2 === 0 ? null : undefined });
      expect(res.statusCode).toBe(i % 2 === 0 ? 404 : 200);
    }
    // Over the limit, signed or not: the same 404, no 429 and no Retry-After.
    for (const signature of [undefined, null]) {
      const denied = await post(a, eventAlert("2"), { ip, signature });
      expect(denied.statusCode).toBe(404);
      expect(denied.body).toBe(unknown.body);
      expect(denied.headers["content-type"]).toBe(unknown.contentType);
      expect(denied.headers["retry-after"]).toBeUndefined();
    }
    expect(fired).toHaveLength(1);
    // Another address has its own bucket.
    expect((await post(a, eventAlert("2"), { ip: "203.0.113.8" })).json().relayed).toBe(true);
  });

  it("relays only what should start a triage run", async () => {
    const a = await build();
    const ignored = { ok: true, relayed: false, reason: "ignored" };
    const issue = (action: string, id: string) => ({ action, data: { issue: { id, title: "t" } } });
    const metric = (action: string) => ({ action, data: { description_title: `${action}: m` } });

    const quiet: Array<[string, unknown]> = [
      ["issue", issue("resolved", "1")],
      ["issue", issue("assigned", "1")],
      ["issue", issue("archived", "1")],
      ["issue", { data: { issue: { id: "1" } } }],
      ["metric_alert", metric("resolved")],
      ["error", { action: "created", data: { error: { issue_id: "1", title: "t" } } }],
      ["comment", { action: "created", data: { issue_id: "1" } }],
      ["seer", { action: "root_cause_completed", data: {} }],
      ["something_new", { action: "created", data: { issue: { id: "1" } } }],
    ];
    for (const [resource, payload] of quiet) {
      const res = await post(a, payload, { resource });
      expect(res.statusCode).toBe(200);
      expect(res.json()).toEqual(ignored);
    }
    expect(fired).toHaveLength(0);

    // Ignored ones left no de-dup entry: issue 1's own alert still relays.
    const loud: Array<[string, unknown]> = [
      ["issue", issue("created", "1")],
      ["issue", issue("unresolved", "2")],
      ["metric_alert", metric("critical")],
      ["metric_alert", metric("warning")],
      ["event_alert", eventAlert("3")],
    ];
    for (const [resource, payload] of loud) {
      const res = await post(a, payload, { resource, ip: "203.0.113.20" });
      expect(res.json()).toEqual({ ok: true, relayed: true });
    }
    expect(fired).toHaveLength(5);

    expect(startsTriage("event_alert", undefined)).toBe(true);
    expect(startsTriage(undefined, "created")).toBe(false);
    expect(startsTriage("issue", ["created"])).toBe(false);
  });

  it("keeps the app's 64 KB body limit while the route is off", async () => {
    const big = JSON.stringify(eventAlert("1", { padding: "x".repeat(70_000) }));
    const off = await build({ secret: SECRET, fireUrl: FIRE_URL });
    const unknownPath = await off.inject({
      method: "POST",
      url: "/v1/hooks/nothing-here",
      headers: { "content-type": "application/json" },
      payload: big,
    });
    const res = await post(off, big);
    expect(res.statusCode).toBe(413);
    expect(res.body).toBe(unknownPath.body);
    // Under the limit it is the usual 404.
    expect((await post(off, eventAlert("1"))).statusCode).toBe(404);

    // The same body is taken once the route is on.
    const on = await build();
    expect((await post(on, big)).json()).toEqual({ ok: true, relayed: true });
  });

  it("takes a body up to 1 MB on this route, and leaves other routes as they were", async () => {
    const a = await build();
    // About 200 KB, the size of an event with a long stack trace.
    const big = JSON.stringify(eventAlert("1", { padding: "x".repeat(200_000) }));
    expect(big.length).toBeGreaterThan(200_000);
    const res = await post(a, big);
    expect(res.statusCode).toBe(200);
    expect(res.json()).toEqual({ ok: true, relayed: true });
    expect(fired).toHaveLength(1);
    // The padding stays here: the outgoing body is still the short summary.
    expect(String(fired[0].init.body).length).toBeLessThan(600);

    const tooBig = JSON.stringify(eventAlert("2", { padding: "x".repeat(1_100_000) }));
    expect((await post(a, tooBig)).statusCode).toBe(413);
    expect(fired).toHaveLength(1);

    // Elsewhere the limit is still 64 KB, and bad JSON is still a 400: the
    // larger limit and the raw-body parser belong to this route alone.
    const devices = (payload: string) =>
      a.inject({
        method: "POST",
        url: "/v1/devices",
        headers: { "content-type": "application/json" },
        payload,
      });
    expect((await devices(JSON.stringify({ padding: "x".repeat(70_000) }))).statusCode).toBe(413);
    expect((await devices("{not json")).statusCode).toBe(400);
  });
});

describe("SENTRY_HOOK_SECRET, TRIAGE_FIRE_URL, TRIAGE_FIRE_TOKEN", () => {
  let app: FastifyInstance | undefined;
  const names = ["SENTRY_HOOK_SECRET", "TRIAGE_FIRE_URL", "TRIAGE_FIRE_TOKEN"] as const;
  const saved = names.map((name) => process.env[name]);

  afterEach(async () => {
    await app?.close();
    app = undefined;
    names.forEach((name, i) => {
      if (saved[i] === undefined) Reflect.deleteProperty(process.env, name);
      else process.env[name] = saved[i];
    });
  });

  const raw = JSON.stringify({ action: "created", data: {} });
  const post = (a: FastifyInstance) =>
    a.inject({
      method: "POST",
      url: URL_PATH,
      headers: {
        "content-type": "application/json",
        // An installation notice is answered without any outgoing request.
        "sentry-hook-resource": "installation",
        "sentry-hook-signature": createHmac("sha256", SECRET).update(raw).digest("hex"),
      },
      payload: raw,
    });

  it("are the default, trimmed, when no option is passed", async () => {
    process.env.SENTRY_HOOK_SECRET = `  ${SECRET}\n`;
    process.env.TRIAGE_FIRE_URL = ` ${FIRE_URL} `;
    process.env.TRIAGE_FIRE_TOKEN = `${FIRE_TOKEN}\n`;
    app = await buildApp();
    expect((await post(app)).statusCode).toBe(200);
  });

  it("lose to an explicitly passed option, an empty one included", async () => {
    process.env.SENTRY_HOOK_SECRET = SECRET;
    process.env.TRIAGE_FIRE_URL = FIRE_URL;
    process.env.TRIAGE_FIRE_TOKEN = FIRE_TOKEN;
    app = await buildApp({ sentryHook: {} });
    expect((await post(app)).statusCode).toBe(404);
  });

  it("404 when one is unset, and the log says how many are set without any value", async () => {
    process.env.SENTRY_HOOK_SECRET = SECRET;
    process.env.TRIAGE_FIRE_URL = FIRE_URL;
    Reflect.deleteProperty(process.env, "TRIAGE_FIRE_TOKEN");
    const lines: string[] = [];
    app = await buildApp({ logStream: { write: (line) => lines.push(line) } });
    expect((await post(app)).statusCode).toBe(404);
    expect(lines.filter((l) => l.includes("are not all set"))).toHaveLength(1);
    expect(lines.join("")).not.toContain(SECRET);
    expect(lines.join("")).not.toContain(FIRE_URL);
  });

  it("404 and say nothing when none is set", async () => {
    for (const name of names) Reflect.deleteProperty(process.env, name);
    const lines: string[] = [];
    app = await buildApp({ logStream: { write: (line) => lines.push(line) } });
    expect((await post(app)).statusCode).toBe(404);
    expect(lines.filter((l) => l.includes("answers 404"))).toHaveLength(0);
  });
});
