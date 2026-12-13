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
 * Location query values are blanked before logging: /v1/aircraft's
 * lamin/lomin/lamax/lomax box is drawn around the user and is polled every
 * ~10 s, and /v1/routes' lat/lng is a plane near them. Next to an IP those
 * would rebuild a movement trail, which the privacy policy promises we don't
 * keep.
 *
 * Fly keeps app logs for about three days. IPs are never written to the
 * database, but other log lines under the same reqId can carry a device ID,
 * so a log can connect the two. The privacy policy (web/public/privacy.html,
 * "Server logs") says so; keep the two in step.
 */

import type { FastifyRequest } from "fastify";
import { clientIp } from "./identity/clientIp.js";

/** Query parameters whose values reveal where the user is. */
const LOCATION_PARAMS = /([?&](?:lamin|lomin|lamax|lomax|lat|lng)=)[^&#]*/gi;

/** The request URL with location values replaced by "-". */
export function redactLocation(url: string): string {
  return url.replace(LOCATION_PARAMS, "$1-");
}

/** Caps a client-written header so one request can't bloat a log line. */
const MAX_USER_AGENT_LENGTH = 256;

export function serializeRequest(request: FastifyRequest) {
  const ua = request.headers["user-agent"];
  return {
    method: request.method,
    url: redactLocation(request.url),
    host: request.host,
    remoteAddress: request.ip,
    remotePort: request.socket?.remotePort,
    clientIp: clientIp(request),
    userAgent: typeof ua === "string" ? ua.slice(0, MAX_USER_AGENT_LENGTH) : undefined,
  };
}
