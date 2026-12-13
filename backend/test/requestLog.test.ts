import type { FastifyInstance } from "fastify";
import { afterEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";

describe("incoming request log line", () => {
  let app: FastifyInstance;
  const logLines: Array<Record<string, unknown>> = [];

  async function incoming(headers: Record<string, string>) {
    logLines.length = 0;
    app = await buildApp({
      logStream: { write: (line: string) => logLines.push(JSON.parse(line)) },
    });
    await app.inject({ method: "GET", url: "/wp-config.php.bak", headers });
    const line = logLines.find((l) => l.msg === "incoming request");
    expect(line).toBeDefined();
    return line?.req as Record<string, unknown>;
  }

  afterEach(async () => {
    await app?.close();
  });

  it("records the Fly-Proxy client IP and user agent", async () => {
    const req = await incoming({
      "fly-client-ip": "20.220.243.36",
      "user-agent": "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0.0.0",
    });
    expect(req).toMatchObject({
      method: "GET",
      url: "/wp-config.php.bak",
      clientIp: "20.220.243.36",
      userAgent: "Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/126.0.0.0",
    });
  });

  it("never logs the client-written X-Forwarded-For as the client IP", async () => {
    const req = await incoming({ "fly-client-ip": "20.220.243.36", "x-forwarded-for": "10.9.8.1" });
    expect(req.clientIp).toBe("20.220.243.36");
    expect(JSON.stringify(req)).not.toContain("10.9.8.1");
  });

  it("falls back to the socket peer without Fly-Client-IP", async () => {
    const req = await incoming({});
    expect(req.clientIp).toBe(req.remoteAddress);
  });

  it("caps an oversized user agent", async () => {
    const req = await incoming({ "user-agent": "x".repeat(5000) });
    expect((req.userAgent as string).length).toBe(256);
  });

  it("does not log the authorization header", async () => {
    const req = await incoming({ authorization: "Bearer secret-device-token" });
    expect(JSON.stringify(req)).not.toContain("secret-device-token");
  });
});
