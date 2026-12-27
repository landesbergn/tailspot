/**
 * Catch ingestion (WP 1.5) + catch listing for Hangar restore (issue #58).
 *
 *   GET /v1/catches?limit=500&offset=0   (auth required)
 *     → 200 { total, catches: [{ catchUuid, icao24, callsign, typecode,
 *              rarity, points, firstOfType, guessKind, guessValue,
 *              guessCorrect, caughtAt, observerLat, observerLon,
 *              aircraftAltitudeMeters, registration, manufacturer, model,
 *              notable, pressSize }…] }
 *     `pressSize` (additive, 2026-12-13) is the stored press size, as the
 *     upload reply reports it, so a restored card can show the multi-catch
 *     bonus that `points` already includes.
 *       401 bad/absent token
 *     Returns ONLY the authenticated device's catches, oldest first. `total`
 *     is the device's full count so the client can page (limit ≤ 500) and
 *     size its restore prompt. Photos are not (and cannot be) included —
 *     they were never uploaded.
 *
 *   POST /v1/catches   (auth required)
 *     body { catchUuid, icao24, callsign|null, caughtAt, observer{…}, aircraft{…},
 *            guess?: { kind: "route"|"type", value: string, localCorrect?: boolean },
 *            notableClaim?: true }
 *     → 201 { catchId, points, rarity, typecode, firstOfType, guessCorrect, pressSize,
 *             notable, duplicate:false }
 *       200 { …, duplicate:true }   when catchUuid was already ingested (replay)
 *       401 bad/absent token
 *       422 malformed body
 *
 *   POST /v1/catches/:catchUuid/guess   (auth required; one-time backfill)
 *     body { kind: "route"|"type", value: string, localCorrect: boolean }
 *     → 200 { applied, points, guessKind, guessCorrect }
 *         applied:true  — the guess was stored and the catch re-scored
 *         applied:false — the catch already had a guess; nothing changed
 *       404 { code: "catch_not_found" }  not this device's catch
 *       409 { code: "after_cutover" }    inserted after GUESS_RECREDIT_CUTOVER
 *       401 / 422 / 429 as above
 *     Clients 1.1.0 to 1.2.2 uploaded each catch before its bonus-round guess
 *     resolved, so ~1,950 correct guesses never earned their bonus. The 1.2.3
 *     client sends each stored guess here once. TYPE guesses are verified on
 *     the server; ROUTE guesses trust `localCorrect` (see points.ts,
 *     GUESS_RECREDIT_CUTOVER). The `code` field lets the client tell this
 *     route's 404 apart from the framework 404 an older server returns for an
 *     unknown route.
 *
 * NOTABLE PLANES (additive 2026-11-21, scoring v11, going forward only).
 * The app sends `notableClaim: true` for a catch it showed as notable (the
 * star came from GET /v1/aircraft). The claim is only a request: the server
 * pays the +50% bonus and freezes `notable_kind`/`notable_name` on the row
 * when its OWN directory (src/notable/) lists the airframe, or the catch's
 * callsign is notable in itself (AF1, AF2: notable/callsigns.ts). No claim, no
 * bonus, so app versions before 1.2.7 and every catch already stored are
 * untouched. `notable` on the POST response and on each GET item is what the
 * row stores: `{ kind, label, name? }` or an explicit `null`, always present
 * (the app reads a MISSING key as "this server predates notable planes").
 * GET /v1/aircraft differs: there the key is omitted for an ordinary plane.
 *
 * Server-side resolution: the icao24 is looked up in the metadata store →
 * typecode → rarity → points. The client sends NO points/rarity (deliberately);
 * we never trust client scoring.
 *
 * The optional `guess` block (game-layer PR1) carries the bonus-round guess
 * VALUE — the ICAO airport ident or typecode the user picked — never a verdict
 * the server scores (an optional `localCorrect` is logged only).
 * The server verifies it against its OWN truth ("type" → the registry-resolved
 * typecode for the icao24, the same resolution the scorer uses; "route" → the
 * RouteResolver behind GET /v1/routes/:callsign, correct iff the value matches
 * EITHER endpoint) and a correct guess earns +25% (route or type) of the
 * base via the canonical scorer — except a ROUTE guess on a catch whose own
 * `caughtAt` predates the 2026-08-13 re-balance cutover, which earns the
 * legacy +10% (the re-balance is going-forward only; see points.ts).
 * Verification failure (resolver down, no route
 * on file, no callsign) scores the guess incorrect but NEVER fails the catch.
 *
 * Anti-cheat is INSTRUMENTED, NEVER ENFORCED: we compute a plausibility verdict,
 * store it on the row, log a counter — but the response is byte-shape-identical
 * regardless of the verdict, so a cheater gets no oracle to probe the validator.
 */

import type { FastifyInstance, FastifyReply, FastifyRequest } from "fastify";
import { isBeforeFloor, storedCaughtAt } from "../catches/caughtAtBounds.js";
import {
  GUESS_RECREDIT_CLOSES,
  GUESS_RECREDIT_CUTOVER,
  type GuessKind,
  isGuessKind,
} from "../catches/points.js";
import {
  type AircraftPosition,
  type ObserverPose,
  type ValidationResult,
  validateCatch,
} from "../catches/validateCatch.js";
import { resolveDevice } from "../identity/auth.js";
import { ipKey } from "../identity/clientIp.js";
import type { RateLimiter } from "../identity/rateLimiter.js";
import type { CatchStore, IdentityStore } from "../identity/store.js";
import { notableFor } from "../notable/callsigns.js";
import type { NotableLookup } from "../notable/mapping.js";
import type { RouteResolver, TrackedPlane } from "../providers/adsblolRoutes.js";

export interface CatchesRouteOptions {
  identityStore: IdentityStore;
  catchStore: CatchStore;
  /**
   * Per-device limiter for DELETE /v1/catches/:uuid. Its own bucket: a Hangar
   * row can group dozens of catches, and a bulk delete must not spend the
   * budget the next real catch upload needs. Defaults to `catchLimiter`.
   */
  deleteLimiter?: RateLimiter;
  /** Per-device write limiter for catches. */
  catchLimiter: RateLimiter;
  /**
   * Per-device limiter for the one-time guess re-credit. Its own bucket: the
   * sweep can send a few hundred calls for a heavy user, and that must not
   * spend the budget a fresh catch upload needs. Defaults to `catchLimiter`.
   */
  guessRecreditLimiter?: RateLimiter;
  /** Override for GUESS_RECREDIT_CUTOVER (tests). */
  guessRecreditCutover?: Date;
  /** Override for GUESS_RECREDIT_CLOSES (tests). */
  guessRecreditCloses?: Date;
  /**
   * Per-device read limiter for GET /v1/catches. The honest client reads this
   * endpoint a handful of times per launch (one probe, then 500-row pages), so
   * 30/min is far above real use while stopping a paging loop from turning one
   * token into unbounded database work.
   */
  listLimiter: RateLimiter;
  /**
   * Per-IP limiter for EVERY bearer route here, applied before the token
   * lookup — the same shared instance the handle route uses. Meters
   * unauthenticated probing, which otherwise costs the prober nothing and costs
   * us a DB round-trip per attempt.
   */
  bearerIpLimiter: RateLimiter;
  /**
   * Fired AFTER a catch upload has been answered, with the uploading device's
   * id. Production hangs the challenge "someone passed you" evaluation off it
   * (see challenges/overtaken.ts); most tests leave it undefined.
   *
   * It is a `void` callback, not an awaited one, on purpose: nothing it does
   * may delay or fail the upload. The route schedules it with `setImmediate`
   * so it runs after the reply is on the wire, and the callback itself owns
   * its error handling.
   */
  onCatchIngested?: (deviceId: string) => void;
  /**
   * How `onCatchIngested` is deferred. Production leaves it as `setImmediate`
   * — the reply is already on the wire by the time the task runs. Tests inject
   * a collector so the after-reply work is deterministic instead of a sleep.
   */
  scheduleAfterReply?: (task: () => void) => void;
  /**
   * Route-guess verifier — the SAME resolver behind GET /v1/routes/:callsign
   * (in production the adsb.lol standing-data lookup, shared cache). Optional:
   * when absent (non-adsblol deployment, most tests), a route guess simply
   * verifies as incorrect — the catch itself is never blocked.
   */
  routeResolver?: RouteResolver;
  /**
   * The notable-planes directory, which confirms an upload's `notableClaim`.
   * Omitted → no claim is ever confirmed.
   */
  notable?: NotableLookup;
  /** Injectable clock (unix seconds) for deterministic validation in tests. */
  nowSeconds?: () => number;
}

const ICAO24_RE = /^[0-9a-f]{6}$/;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const MAX_CALLSIGN_LENGTH = 16;
/** Mirrors CALLSIGN_PATTERN in routes.ts (GET /v1/routes). */
const ROUTE_CALLSIGN_RE = /^[A-Za-z0-9]{2,10}$/;

/** A finite number, optionally bounded to ±range. */
function num(v: unknown, range?: number): number | null {
  if (typeof v !== "number" || !Number.isFinite(v)) return null;
  if (range !== undefined && (v < -range || v > range)) return null;
  return v;
}

/**
 * A finite number, or null for an explicit null OR an absent key (nullable
 * fields: absent ≡ null, since Swift's synthesized encoding omits nil keys).
 * Returns undefined only for a PRESENT non-number, which is malformed.
 */
function numOrNull(v: unknown): number | null | undefined {
  if (v === null || v === undefined) return null;
  if (typeof v === "number" && Number.isFinite(v)) return v;
  return undefined; // signals malformed (present but not number|null)
}

/** Guess values are short idents (4-char ICAO airports, ≤4-char typecodes);
 *  anything longer is garbage we refuse to store. */
const GUESS_VALUE_MAX_LENGTH = 16;

/** Page-size bounds for GET /v1/catches. A 500 cap comfortably covers the
 *  biggest real device today (<100 catches) in one page while still bounding
 *  a pathological request; the client pages by offset until it has `total`. */
const LIST_DEFAULT_LIMIT = 500;
const LIST_MAX_LIMIT = 500;

/** Parse a non-negative int query param, with a default and an optional cap. */
function intParam(v: unknown, fallback: number, max?: number): number {
  const n = typeof v === "string" ? Number.parseInt(v, 10) : typeof v === "number" ? v : Number.NaN;
  if (!Number.isFinite(n) || n < 0) return fallback;
  const floored = Math.floor(n);
  return max === undefined ? floored : Math.min(floored, max);
}

export function registerCatchesRoute(app: FastifyInstance, opts: CatchesRouteOptions): void {
  const {
    identityStore,
    catchStore,
    catchLimiter,
    listLimiter,
    bearerIpLimiter,
    routeResolver,
    onCatchIngested,
  } = opts;
  const scheduleAfterReply = opts.scheduleAfterReply ?? ((task: () => void) => setImmediate(task));
  const nowSeconds = opts.nowSeconds ?? (() => Math.floor(Date.now() / 1000));

  /**
   * The pre-auth meter every route below shares: per-IP, taken BEFORE the token
   * lookup. Returns true when it answered the request (429 already sent).
   * Ordering matters — a limiter behind the auth check only ever meters
   * requests that already paid for a DB read.
   */
  function ipLimited(request: FastifyRequest, reply: FastifyReply): boolean {
    const rl = bearerIpLimiter.take(ipKey(request));
    if (rl.allowed) return false;
    reply.header("Retry-After", String(rl.retryAfterSeconds));
    reply.code(429).send({ error: "rate limited" });
    return true;
  }

  // ── GET /v1/catches — the device's own catches, for Hangar restore ────────
  // Auth REQUIRED (the bearer token both authenticates and scopes: a device
  // can only ever list itself — there is no deviceId parameter to probe).
  // Metered twice: per-IP before auth (anti-probing), per-device after.
  app.get("/v1/catches", async (request, reply) => {
    if (ipLimited(request, reply)) return reply;

    const device = await resolveDevice(identityStore, request.headers.authorization);
    if (!device) {
      return reply.code(401).send({ error: "unauthorized" });
    }

    const rl = listLimiter.take(`device:${device.id}`);
    if (!rl.allowed) {
      reply.header("Retry-After", String(rl.retryAfterSeconds));
      return reply.code(429).send({ error: "rate limited" });
    }

    const q = request.query as Record<string, unknown>;
    const limit = Math.max(1, intParam(q.limit, LIST_DEFAULT_LIMIT, LIST_MAX_LIMIT));
    const offset = intParam(q.offset, 0);

    const page = await catchStore.listCatches(device.id, limit, offset);
    return reply.code(200).send(page);
  });

  // ── DELETE /v1/catches/:catchUuid — the user deleted the catch ────────────
  // Before this route existed a Hangar delete was local-only, so the row
  // kept counting toward the leaderboard and challenge scores, and came back
  // on a Hangar restore. Idempotent: 204 whether or not a row was removed
  // (a retry after a lost reply, or a catch that never finished uploading,
  // is not an error). Scoped by the bearer token like every catches route.
  // Metered per device with `deleteLimiter` (the upload limiter when none is
  // passed).
  app.delete("/v1/catches/:catchUuid", async (request, reply) => {
    if (ipLimited(request, reply)) return reply;

    const device = await resolveDevice(identityStore, request.headers.authorization);
    if (!device) {
      return reply.code(401).send({ error: "unauthorized" });
    }

    const rl = (opts.deleteLimiter ?? catchLimiter).take(`device:${device.id}`);
    if (!rl.allowed) {
      reply.header("Retry-After", String(rl.retryAfterSeconds));
      return reply.code(429).send({ error: "rate limited" });
    }

    const { catchUuid } = request.params as { catchUuid: string };
    if (!UUID_RE.test(catchUuid)) {
      return reply.code(400).send({ error: "catchUuid must be a UUID" });
    }

    const removed = await catchStore.deleteCatch(device.id, catchUuid);
    // `removed: false` is normal (a retry, a never-uploaded catch) but worth
    // seeing: a device re-registered under a new id would show up as a run
    // of false deletes while its old catches keep counting.
    request.log.info({ deviceId: device.id, removed }, "catch delete");
    // The deleter's live challenge standings just moved. Re-run the same
    // post-catch evaluation so the stored placements are current — it never
    // notifies the device that changed, and only notifies someone whose
    // placement got WORSE, which a delete can't cause for anyone else.
    if (removed && onCatchIngested) {
      scheduleAfterReply(() => {
        try {
          onCatchIngested(device.id);
        } catch (err) {
          request.log.warn({ err, deviceId: device.id }, "post-delete hook failed");
        }
      });
    }
    return reply.code(204).send();
  });

  // ── POST /v1/catches/:catchUuid/guess — one-time late-guess re-credit ──
  // Scoped by the bearer token like every catches route: a device can only
  // re-credit its own catch. Metered per-IP before auth, per-device after.
  // Deliberately does NOT fire `onCatchIngested`: a sweep re-crediting dozens
  // of old catches must not set off a burst of "someone passed you" pushes.
  // Live challenge placements catch up at the next real catch.
  const recreditCutover = opts.guessRecreditCutover ?? GUESS_RECREDIT_CUTOVER;
  const recreditCloses = opts.guessRecreditCloses ?? GUESS_RECREDIT_CLOSES;
  app.post("/v1/catches/:catchUuid/guess", async (request, reply) => {
    if (ipLimited(request, reply)) return reply;

    const device = await resolveDevice(identityStore, request.headers.authorization);
    if (!device) {
      return reply.code(401).send({ error: "unauthorized" });
    }

    const rl = (opts.guessRecreditLimiter ?? catchLimiter).take(`device:${device.id}`);
    if (!rl.allowed) {
      reply.header("Retry-After", String(rl.retryAfterSeconds));
      return reply.code(429).send({ error: "rate limited" });
    }

    const { catchUuid } = request.params as { catchUuid: string };
    if (!UUID_RE.test(catchUuid)) {
      return reply.code(422).send({ error: "catchUuid must be a uuid" });
    }
    const body = (request.body ?? {}) as Record<string, unknown>;
    if (!isGuessKind(body.kind)) {
      return reply.code(422).send({ error: 'kind must be "route" or "type"' });
    }
    // Same normalization and bound as the upload route's guess block.
    const value = typeof body.value === "string" ? body.value.trim().toUpperCase() : "";
    if (value === "" || value.length > GUESS_VALUE_MAX_LENGTH) {
      return reply.code(422).send({ error: "value must be a short non-empty string" });
    }
    if (typeof body.localCorrect !== "boolean") {
      return reply.code(422).send({ error: "localCorrect must be a boolean" });
    }

    // The backfill window is over: answer like a too-new catch so the client
    // marks the row done and stops asking.
    if (nowSeconds() * 1000 >= recreditCloses.getTime()) {
      return reply
        .code(409)
        .send({ error: "the guess re-credit window has closed", code: "after_cutover" });
    }

    const result = await catchStore.recreditGuess(
      device.id,
      catchUuid,
      { kind: body.kind, value, localCorrect: body.localCorrect },
      recreditCutover,
    );
    request.log.info(
      { deviceId: device.id, kind: body.kind, status: result.status },
      "guess re-credit",
    );
    switch (result.status) {
      case "not_found":
        return reply.code(404).send({ error: "catch not found", code: "catch_not_found" });
      case "after_cutover":
        return reply
          .code(409)
          .send({ error: "catch is newer than the re-credit cutover", code: "after_cutover" });
      default:
        return reply.code(200).send({
          applied: result.status === "applied",
          points: result.state.points,
          guessKind: result.state.guessKind,
          guessCorrect: result.state.guessCorrect,
        });
    }
  });

  // (device, reason) pairs already logged at warn. A stuck catch is retried on
  // every upload pass, so repeats drop to debug (silent at the production info
  // level). Bounded like the API's other in-memory maps: cleared when full.
  const rejectionsSeen = new Set<string>();
  const REJECTIONS_SEEN_MAX = 10_000;

  app.post("/v1/catches", async (request, reply) => {
    if (ipLimited(request, reply)) return reply;

    const device = await resolveDevice(identityStore, request.headers.authorization);
    if (!device) {
      return reply.code(401).send({ error: "unauthorized" });
    }

    const rl = catchLimiter.take(`device:${device.id}`);
    if (!rl.allowed) {
      reply.header("Retry-After", String(rl.retryAfterSeconds));
      return reply.code(429).send({ error: "rate limited" });
    }

    // ── Parse + validate the body shape (422 on malformed) ──────────────────
    const body = (request.body ?? {}) as Record<string, unknown>;
    // Every rejection is logged with its reason. Clients retry a 422'd catch
    // forever and report nothing, so the server log is the only place a
    // rejected-catch class can surface (the absent-callsign 422 hid for four
    // months this way).
    const reject = (error: string) => {
      const seenKey = `${device.id}|${error}`;
      const firstTime = !rejectionsSeen.has(seenKey);
      if (firstTime) {
        if (rejectionsSeen.size >= REJECTIONS_SEEN_MAX) rejectionsSeen.clear();
        rejectionsSeen.add(seenKey);
      }
      request.log[firstTime ? "warn" : "debug"](
        {
          deviceId: device.id,
          // Client-controlled strings, truncated: one of these branches fires
          // precisely because icao24 is malformed (and could be ~64 KB).
          icao24: typeof body.icao24 === "string" ? body.icao24.slice(0, 32) : null,
          error,
          userAgent: request.headers["user-agent"]?.slice(0, 200) ?? null,
        },
        "catch rejected (422)",
      );
      return reply.code(422).send({ error });
    };

    const catchUuid = body.catchUuid;
    if (typeof catchUuid !== "string" || !UUID_RE.test(catchUuid)) {
      return reject("catchUuid must be a uuid");
    }
    const icao24Raw = body.icao24;
    if (typeof icao24Raw !== "string" || !ICAO24_RE.test(icao24Raw.toLowerCase())) {
      return reject("icao24 must be six hex digits");
    }
    const icao24 = icao24Raw.toLowerCase();

    // Absent ≡ null: shipped iOS builds omit the key (encodeIfPresent) when the
    // plane broadcasts no callsign. Only a present non-string is malformed.
    const callsignRaw = body.callsign;
    if (callsignRaw !== undefined && callsignRaw !== null && typeof callsignRaw !== "string") {
      return reject("callsign must be a string or null");
    }
    // Truncated, not rejected: real callsigns are ≤ 8 chars, and this was
    // unbounded (up to the 64 KB body) straight into a text column.
    const callsign =
      typeof callsignRaw === "string"
        ? callsignRaw.trim().slice(0, MAX_CALLSIGN_LENGTH) || null
        : null;

    const caughtAt = num(body.caughtAt);
    if (caughtAt === null) {
      return reject("caughtAt must be a unix-seconds number");
    }
    // Pre-launch is impossible → 422. Far-future is a fast phone clock →
    // stored/scored at server time below (see caughtAtBounds.ts).
    if (isBeforeFloor(caughtAt)) {
      return reject("caughtAt out of range");
    }

    const observerRaw = body.observer;
    const aircraftRaw = body.aircraft ?? null; // absent ≡ null, like callsign
    if (typeof observerRaw !== "object" || observerRaw === null) {
      return reject("observer object required");
    }
    // The aircraft block is NULLABLE (the whole object may be null). iOS Catch
    // rows recorded before WP 1.7 never stored the aircraft's position; they're
    // backfilled with aircraft:null. A present-but-non-object aircraft is still
    // malformed (422). Null → no angular validation, verdict "unverifiable".
    if (aircraftRaw !== null && typeof aircraftRaw !== "object") {
      return reject("aircraft must be an object or null");
    }
    const o = observerRaw as Record<string, unknown>;

    const obsLat = num(o.lat, 90);
    const obsLon = num(o.lon, 180);
    if (obsLat === null || obsLon === null) {
      return reject("observer.lat/lon must be valid coordinates");
    }
    // Pose angles are nullable (a catch from a device without a heading fix is
    // valid — it just validates as "unverifiable"). present-but-not-number → 422.
    const headingDeg = numOrNull(o.headingDeg);
    const elevationDeg = numOrNull(o.elevationDeg);
    const headingAccuracyDeg = numOrNull(o.headingAccuracyDeg);
    if (
      headingDeg === undefined ||
      elevationDeg === undefined ||
      headingAccuracyDeg === undefined
    ) {
      return reject("observer pose angles must be numbers or null");
    }

    // Parse the aircraft block only when present. Null → all aircraft fields null.
    let aircraft: AircraftPosition | null = null;
    let routePlane: TrackedPlane | undefined;
    if (aircraftRaw !== null) {
      const a = aircraftRaw as Record<string, unknown>;
      const acLat = num(a.lat, 90);
      const acLon = num(a.lon, 180);
      const acAlt = num(a.altitudeMeters);
      if (acLat === null || acLon === null || acAlt === null) {
        return reject("aircraft.lat/lon/altitudeMeters must be valid numbers");
      }
      const aircraftPositionTimestamp = numOrNull(a.positionTimestamp);
      if (aircraftPositionTimestamp === undefined) {
        return reject("aircraft.positionTimestamp must be a number or null");
      }
      aircraft = {
        lat: acLat,
        lon: acLon,
        altitudeMeters: acAlt,
        positionTimestamp: aircraftPositionTimestamp,
      };
      // Optional, additive (2026-12-12): the plane's ground track and vertical
      // rate at the catch. Read only by the route-guess check below, never
      // stored, and lenient on purpose: an app that sends neither (every
      // build before this) or sends junk simply verifies without them.
      const t = numOrNull(a.trackDeg);
      const v = numOrNull(a.verticalRateMps);
      routePlane = {
        latitude: acLat,
        longitude: acLon,
        trackDeg: typeof t === "number" && t >= 0 && t <= 360 ? t : null,
        altitudeMeters: acAlt,
        verticalRateMps: typeof v === "number" && Math.abs(v) <= 150 ? v : null,
      };
    }

    // ── Optional guess block: the guess VALUE, never a verdict ──────────────
    // Absent (or explicit null) = no guess. Present-but-malformed = 422, same
    // posture as every other body field. The value is normalized to uppercase
    // once here — both the verification compares and the stored audit copy use
    // the normalized form.
    const guessRaw = body.guess;
    let guess: { kind: GuessKind; value: string; localCorrect?: boolean } | null = null;
    if (guessRaw !== undefined && guessRaw !== null) {
      if (typeof guessRaw !== "object") {
        return reject("guess must be an object");
      }
      const g = guessRaw as Record<string, unknown>;
      if (!isGuessKind(g.kind)) {
        return reject('guess.kind must be "route" or "type"');
      }
      const value = typeof g.value === "string" ? g.value.trim().toUpperCase() : "";
      if (value === "" || value.length > GUESS_VALUE_MAX_LENGTH) {
        return reject("guess.value must be a short non-empty string");
      }
      // `localCorrect` (additive 2026-12-12) is the app's own verdict, sent
      // ONLY so a disagreement can be logged. It never scores anything.
      guess = {
        kind: g.kind,
        value,
        ...(typeof g.localCorrect === "boolean" ? { localCorrect: g.localCorrect } : {}),
      };
    }

    // ── Optional notable claim ──────────────────────────────────────────────
    // Absent (every app before 1.2.7, and every ordinary catch) = no claim.
    // A claim is confirmed against the server's own directory, so a forged
    // one on an ordinary airframe earns nothing.
    if (body.notableClaim !== undefined && typeof body.notableClaim !== "boolean") {
      return reject("notableClaim must be a boolean");
    }
    // Confirmed by airframe (the directory) or by the catch's own callsign
    // (Air Force One and Two, notable/callsigns.ts).
    const notable =
      body.notableClaim === true && opts.notable
        ? (notableFor(opts.notable, icao24, callsign) ?? null)
        : null;

    // ── Server-side scoring (typecode → rarity → points, regime-stamped) ────
    // First-of-type is server-authoritative (un-spoofable): resolve the typecode,
    // then check whether THIS device already holds a catch of it BEFORE inserting
    // — the new row is first-of-type iff none exists. The flag is frozen onto the
    // row and fed into the ONE canonical scorer (the same `scoreCatch` the
    // re-score job calls), which adds the +50%-of-base bonus. (The deliberate
    // double-resolve — once here, once inside `scoreCatch` — keeps the scorer the
    // single owner of the rarity→points mapping; the lookups are small + indexed.)
    // The catch's own moment picks the guess-bonus era (the 2026-08-13 route
    // re-balance is going-forward only) and the registry entry the airframe
    // resolves through (scoring v15: a hex that later moved to another
    // aircraft is typed as the one that covered the catch) — never the
    // scoring moment, so a delayed offline upload of an old catch scores as
    // it would have at the time.
    const caughtAtDate = new Date(storedCaughtAt(caughtAt, nowSeconds()) * 1000);
    const { typecode: resolvedTypecode } = await catchStore.resolveRarity(icao24, caughtAtDate);
    const firstOfType = await catchStore.isFirstOfType(device.id, resolvedTypecode);

    // ── Verify the guess against SERVER truth (never the client's) ──────────
    // "type": compare against the registry-resolved typecode — the same
    // resolution path the scorer uses, so the guess is checked against exactly
    // what the catch will be scored as. "route": resolve the callsign through
    // the standing-data RouteResolver; correct iff the value matches EITHER
    // endpoint (absorbs the asked-endpoint ambiguity — see the plan's §A4).
    // The resolve carries the plane's recorded position (and track, when the
    // app sent one) — the same inputs that produced the route the app quizzed
    // on. Without them a multi-leg filing resolved to nothing here and every
    // such guess scored wrong after the app had shown it as right.
    // Any verification gap — no resolver wired, no callsign, no route on file,
    // resolver failure — scores the guess incorrect and NEVER blocks the catch.
    let guessCorrect = false;
    // Emitted after the insert, and only for a fresh one: a replayed upload
    // re-verifies against today's filing but scores nothing, and would
    // inflate the mismatch count.
    let routeGuessLine: { line: Record<string, unknown>; mismatch: boolean } | undefined;
    if (guess?.kind === "type") {
      guessCorrect = resolvedTypecode !== null && guess.value === resolvedTypecode.toUpperCase();
    } else if (guess?.kind === "route") {
      // What the server could see, for the verdict log below.
      let outcome = "unverifiable";
      // Same shape gate as GET /v1/routes: the resolver caches every callsign
      // it sees (negative results included), so junk must never reach it.
      if (routeResolver && callsign !== null && ROUTE_CALLSIGN_RE.test(callsign)) {
        try {
          const cs = callsign.toUpperCase();
          const single = async () => {
            const route = await routeResolver.resolve(cs, routePlane);
            return route ? [route] : [];
          };
          const routes = routeResolver.candidates
            ? await routeResolver.candidates(cs, routePlane)
            : await single();
          // Either-endpoint match; the endpoints are optional on the wire type
          // and guess.value is non-empty, so a missing endpoint never matches.
          const value = guess.value;
          guessCorrect = routes.some(
            (route) =>
              value === route.originIcao?.toUpperCase() || value === route.destIcao?.toUpperCase(),
          );
          outcome = routes.length === 0 ? "no_route" : guessCorrect ? "match" : "no_match";
        } catch (err) {
          // Resolver transport failure: the bonus is forfeit (we can't verify,
          // and we never trust the client), but the catch goes through. Logged
          // for telemetry — a spike here means honest guesses are being eaten.
          outcome = "resolver_error";
          request.log.warn({ err, callsign, icao24 }, "route-guess verification failed");
        }
      }
      // One line per route guess, so the local-versus-server disagreement
      // rate can be counted from the logs (the July game-layer plan promised
      // this and it was never built). `mismatch` is null for apps that do not
      // send their own verdict. Warn when the app showed a bonus the server
      // is not paying: that is the case a player notices.
      const mismatch =
        guess.localCorrect === undefined ? null : guess.localCorrect !== guessCorrect;
      const line = {
        callsign,
        icao24,
        deviceId: device.id,
        guessValue: guess.value,
        serverCorrect: guessCorrect,
        localCorrect: guess.localCorrect ?? null,
        mismatch,
        outcome,
        hadPosition: routePlane !== undefined,
        hadTrack: routePlane?.trackDeg != null,
      };
      routeGuessLine = { line, mismatch: mismatch === true };
    }

    const { typecode, rarity, points, scoringVersion } = await catchStore.scoreCatch(icao24, {
      firstOfType,
      guess: guess ? { kind: guess.kind, correct: guessCorrect } : undefined,
      caughtAt: caughtAtDate,
      notable: notable !== null,
      callsign,
    });

    // ── Instrumented anti-cheat (stored, never enforced) ────────────────────
    const observer: ObserverPose = {
      lat: obsLat,
      lon: obsLon,
      headingDeg,
      elevationDeg,
      headingAccuracyDeg,
    };
    const validation: ValidationResult = validateCatch(observer, aircraft, caughtAt, nowSeconds());
    // A counter for telemetry — NOT a gate. We want to know the real-world
    // distribution of verdicts before deciding whether/how to ever enforce.
    request.log.info(
      { verdict: validation.verdict, icao24, deviceId: device.id },
      "catch validation verdict",
    );

    // ── Persist (idempotent on catchUuid) ───────────────────────────────────
    const { result, duplicate } = await catchStore.insertOrGet({
      catchUuid,
      deviceId: device.id,
      icao24,
      callsign,
      typecode,
      rarity,
      points,
      scoringVersion,
      firstOfType,
      guessKind: guess?.kind ?? null,
      guessValue: guess?.value ?? null,
      guessCorrect,
      caughtAt: caughtAtDate,
      observerLat: obsLat,
      observerLon: obsLon,
      headingDeg,
      elevationDeg,
      headingAccuracyDeg,
      aircraftLat: aircraft?.lat ?? null,
      aircraftLon: aircraft?.lon ?? null,
      aircraftAltitudeMeters: aircraft?.altitudeMeters ?? null,
      aircraftPositionTimestamp:
        aircraft?.positionTimestamp == null ? null : new Date(aircraft.positionTimestamp * 1000),
      validation,
      notable,
    });

    if (routeGuessLine && !duplicate) {
      if (routeGuessLine.mismatch) {
        request.log.warn(routeGuessLine.line, "route guess verdict mismatch");
      } else {
        request.log.info(routeGuessLine.line, "route guess verdict");
      }
    }

    // Post-upload side effects, scheduled AFTER the reply. A replay (the same
    // catchUuid twice) changes nothing about the standings, so only a fresh
    // insert triggers one.
    if (!duplicate && onCatchIngested) {
      scheduleAfterReply(() => {
        try {
          onCatchIngested(device.id);
        } catch (err) {
          request.log.warn({ err, deviceId: device.id }, "post-catch hook failed");
        }
      });
    }

    // Response NEVER varies on the verdict (no oracle). The only difference
    // between a fresh insert and a replay is the status code + `duplicate` flag.
    return reply.code(duplicate ? 200 : 201).send({
      catchId: result.catchId,
      points: result.points,
      rarity: result.rarity,
      typecode: result.typecode,
      firstOfType: result.firstOfType,
      guessCorrect: result.guessCorrect,
      // Scoring v10. `points` above already includes the multi-catch bonus
      // for the press as it stands now; the first row of a press reports 1.
      pressSize: result.pressSize,
      // Scoring v11. What the row stores: the object when the bonus is in
      // `points`, null otherwise. A replay reports the ORIGINAL decision.
      notable: result.notable,
      duplicate,
    });
  });
}
