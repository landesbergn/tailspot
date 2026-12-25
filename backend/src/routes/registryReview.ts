/**
 * The registry import's review list, for a reviewer with no database access.
 *
 *   GET /v1/admin/registry-review
 *   Authorization: Bearer <REGISTRY_REVIEW_TOKEN>
 *     → 200 { run: ReviewRunBody | null, recent: [ { runId, at, status, reviewLines } ] }
 *     → 404 { error: "not found" }      // no token configured, or missing/wrong token
 *     → 429 { error: "rate limited" }
 *
 * `run` is the newest stored import run (`registry_review_runs.body`, shape in
 * `src/registry/reviewRunTypes.ts`), or null when none is stored yet. `recent`
 * is the newest 30 runs, newest first, without their bodies.
 *
 * PRIVATE. The body names caught planes and what the importer could not
 * settle about them, so it is served only to a caller holding the one shared
 * secret. Three rules follow from that:
 *
 *   1. Every refusal is one and the same 404, never 401/403: a
 *      private route does not advertise itself (the house rule, see
 *      routes/stats.ts). A wrong token, a missing header and a server with no
 *      token configured are indistinguishable to the caller. Until the secret
 *      is set the route in effect does not exist. A configured token shorter
 *      than `MIN_REGISTRY_REVIEW_TOKEN_LENGTH` counts as not configured (the
 *      app logs that once at start-up, without the value).
 *   2. The token is read from the Authorization header ONLY. Never a query
 *      parameter: URLs are logged (by us, by Fly's proxy, by the caller's
 *      tooling) and a secret in one is a secret in every log.
 *   3. The compare is constant-time. Unlike a device token (see
 *      identity/token.ts) there is no database lookup in the way: the secret
 *      itself is compared with caller input, in this process. Both sides are
 *      hashed with SHA-256 first, so `timingSafeEqual` always gets two
 *      32-byte buffers and neither the token's length nor a matching prefix
 *      shows up in the timing.
 *
 * The per-IP limiter is taken first, before the header is looked at, so
 * guessing is metered like everything else. The answer is `no-store`: it is
 * private and it changes with every import run.
 */

import { createHash, timingSafeEqual } from "node:crypto";
import type { FastifyInstance } from "fastify";
import { ipKey } from "../identity/clientIp.js";
import type { RateLimiter } from "../identity/rateLimiter.js";
import { bearerFromAuthHeader } from "../identity/token.js";
import type { RegistryReviewStore } from "../registry/reviewRunStore.js";

/**
 * Shortest secret the route accepts as configured. 32 characters of
 * base64url or hex is at least 128 bits, which the per-IP limit puts far out
 * of reach of guessing; anything shorter is more likely a placeholder or a
 * typo than a secret.
 */
export const MIN_REGISTRY_REVIEW_TOKEN_LENGTH = 32;

export interface RegistryReviewRouteOptions {
  store: RegistryReviewStore;
  /**
   * The shared secret. Undefined, empty or shorter than
   * `MIN_REGISTRY_REVIEW_TOKEN_LENGTH` means not configured: every request
   * gets the 404.
   */
  token: string | undefined;
  /** Per-IP limiter, applied before the token is looked at. */
  ipLimiter: RateLimiter;
}

function sha256(value: string): Buffer {
  return createHash("sha256").update(value, "utf8").digest();
}

export function registerRegistryReviewRoute(
  app: FastifyInstance,
  opts: RegistryReviewRouteOptions,
): void {
  const { store, ipLimiter } = opts;
  const configured =
    opts.token !== undefined && opts.token.length >= MIN_REGISTRY_REVIEW_TOKEN_LENGTH
      ? sha256(opts.token)
      : null;

  app.get("/v1/admin/registry-review", async (request, reply) => {
    const rl = ipLimiter.take(ipKey(request));
    if (!rl.allowed) {
      reply.header("Retry-After", String(rl.retryAfterSeconds));
      return reply.code(429).send({ error: "rate limited" });
    }

    const presented = bearerFromAuthHeader(request.headers.authorization);
    if (
      configured === null ||
      presented === null ||
      !timingSafeEqual(sha256(presented), configured)
    ) {
      return reply.code(404).send({ error: "not found" });
    }

    reply.header("Cache-Control", "no-store");
    return store.latest();
  });
}
