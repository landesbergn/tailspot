import { createHmac } from "node:crypto";
import type { FastifyInstance } from "fastify";
import { afterEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import { summariseSentryHook, triageFireUrl } from "../src/routes/sentryHook.js";

/**
 * POST /v1/hooks/sentry — a signed Sentry webhook in, one fire request out.
 *
 * Asserts the fence (every refusal is the answer an unknown path gets: nothing
 * configured, one secret missing, a secret too short, a fire URL on another
 * host, a missing or wrong signature), what is sent (URL, headers, and a body
 * holding the summary and nothing else from the payload), the 10-minute
 * de-dup, the hourly cap, a failed fire request (502, then a retry relays),
 * and the per-IP limit taken before the signature is looked at.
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
  /** What the stubbed fire request does next: a status code, or "throw". */
  let fireAnswer: number | "throw" = 200;

  afterEach(async () => {
    await app?.close();
    app = undefined;
    fired = [];
    clock = 0;
    fireAnswer = 200;
  });

  const fetchFn = (async (input: RequestInfo | URL, init?: RequestInit) => {
    fired.push({ url: String(input), init: init ?? {} });
    if (fireAnswer === "throw") throw new Error("connect ECONNREFUSED");
    return new Response("{}", { status: fireAnswer });
  }) as typeof fetch;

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
      sentryHook: { ...config, fetchFn },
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

    // One line for the relay, and no secret, signature or payload in any line.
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

  it("answers 502 when the fire request fails, and relays a retry", async () => {
    const lines: string[] = [];
    const a = await build(undefined, { logStream: { write: (line) => lines.push(line) } });

    fireAnswer = 500;
    const refused = await post(a, eventAlert("1"));
    expect(refused.statusCode).toBe(502);
    expect(refused.json()).toEqual({ ok: false });

    fireAnswer = "throw";
    const down = await post(a, eventAlert("1"));
    expect(down.statusCode).toBe(502);
    expect(down.json()).toEqual({ ok: false });

    fireAnswer = 200;
    const retry = await post(a, eventAlert("1"));
    expect(retry.statusCode).toBe(200);
    expect(retry.json()).toEqual({ ok: true, relayed: true });
    expect(fired).toHaveLength(3);
    // Relayed now, so the next delivery is a duplicate again.
    expect((await post(a, eventAlert("1"))).json().reason).toBe("duplicate");

    const failures = lines
      .filter((l) => l.includes("fire request failed"))
      .map((l) => JSON.parse(l));
    expect(failures.map((l) => l.fireStatus)).toEqual([500, null]);
    expect(lines.join("")).not.toContain("ECONNREFUSED");
    expect(lines.join("")).not.toContain(FIRE_TOKEN);
  });

  it("gives up on a fire request that hangs", async () => {
    await app?.close();
    const { registerSentryHookRoute } = await import("../src/routes/sentryHook.js");
    const { RateLimiter } = await import("../src/identity/rateLimiter.js");
    const Fastify = (await import("fastify")).default;
    app = Fastify();
    let aborted = false;
    registerSentryHookRoute(app, {
      secret: SECRET,
      fireUrl: FIRE_URL,
      fireToken: FIRE_TOKEN,
      ipLimiter: new RateLimiter({ capacity: 30, windowMs: 600_000 }),
      fireTimeoutMs: 20,
      fetchFn: ((_input: RequestInfo | URL, init?: RequestInit) =>
        new Promise<Response>((_resolve, reject) => {
          init?.signal?.addEventListener("abort", () => {
            aborted = true;
            reject(new Error("aborted"));
          });
        })) as typeof fetch,
    });
    const res = await post(app, eventAlert("1"));
    expect(res.statusCode).toBe(502);
    expect(aborted).toBe(true);
  });

  it("is capped at 30 per 10 min per IP, counted before the signature is looked at", async () => {
    const a = await build();
    const ip = "203.0.113.7";
    for (let i = 0; i < 30; i++) {
      const res = await post(a, eventAlert("1"), { ip, signature: i % 2 === 0 ? null : undefined });
      expect(res.statusCode).toBe(i % 2 === 0 ? 404 : 200);
    }
    const denied = await post(a, eventAlert("1"), { ip });
    expect(denied.statusCode).toBe(429);
    expect(denied.json()).toEqual({ error: "rate limited" });
    expect(Number(denied.headers["retry-after"])).toBeGreaterThan(0);
    expect((await post(a, eventAlert("1"), { ip, signature: null })).statusCode).toBe(429);
    // Another address has its own bucket.
    expect((await post(a, eventAlert("1"), { ip: "203.0.113.8" })).statusCode).toBe(200);
  });

  it("keeps the app's 64 KB body limit, and leaves JSON parsing on other routes alone", async () => {
    const a = await build();
    const big = JSON.stringify(eventAlert("1", { padding: "x".repeat(70_000) }));
    expect((await post(a, big)).statusCode).toBe(413);
    expect(fired).toHaveLength(0);

    // The raw-body parser is scoped to this route: elsewhere bad JSON is still a 400.
    const elsewhere = await a.inject({
      method: "POST",
      url: "/v1/devices",
      headers: { "content-type": "application/json" },
      payload: "{not json",
    });
    expect(elsewhere.statusCode).toBe(400);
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
