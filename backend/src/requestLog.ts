/**
 * How a request appears in the "incoming request" log line.
 *
 * Fastify's default serializer logs `remoteAddress`, which behind Fly is
 * always Fly Proxy's private address (172.16.x.x), so the logs could never say
 * who sent a request. On 2026-12-13 a WordPress scanner probed the API for two
 * minutes and the logs couldn't name it; only the website's nginx logs, which
 * record the forwarded IP, could. This adds the real client IP (the same
 * Fly-Proxy-set value the rate limiters key on, see identity/clientIp.ts) and
 * the user agent.
 *
 * Fly keeps app logs for about three days. Nothing here is stored in the
 * database or tied to a device. The privacy policy (web/public/privacy.html,
 * "Server logs") describes this; keep the two in step.
 */

import type { FastifyRequest } from "fastify";
import { clientIp } from "./identity/clientIp.js";

/** Caps a client-written header so one request can't bloat a log line. */
const MAX_USER_AGENT_LENGTH = 256;

export function serializeRequest(request: FastifyRequest) {
  const ua = request.headers["user-agent"];
  return {
    method: request.method,
    url: request.url,
    host: request.host,
    remoteAddress: request.ip,
    remotePort: request.socket?.remotePort,
    clientIp: clientIp(request),
    userAgent: typeof ua === "string" ? ua.slice(0, MAX_USER_AGENT_LENGTH) : undefined,
  };
}
