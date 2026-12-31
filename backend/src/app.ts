import { sql } from "drizzle-orm";
import Fastify, { type FastifyInstance } from "fastify";
import {
  DrizzleOvertakenStore,
  type OvertakenStore,
  type OvertakenSummary,
  evaluateOvertaken,
} from "./challenges/overtaken.js";
import { PrivatePointsScorer } from "./challenges/scorer.js";
import { type ChallengeStore, DrizzleChallengeStore } from "./challenges/store.js";
import { registerCompression } from "./compression.js";
import { type Database, getDb } from "./db/client.js";
import { installErrorHandler } from "./errorHandler.js";
import { RateLimiter } from "./identity/rateLimiter.js";
import {
  type CatchStore,
  DrizzleCatchStore,
  DrizzleIdentityStore,
  type IdentityStore,
} from "./identity/store.js";
import { makeRegistryEnrichSink } from "./ingest/feedEnrich.js";
import { DrizzleMetadataStore, type MetadataStore } from "./metadata/store.js";
import {
  apiErrorRateTitle,
  backupBudgetTitle,
  backupFeedInUseTitle,
  feedOutageTitle,
  feedRefusingTitle,
  feedRequestCapTitle,
} from "./monitoring/alertTitles.js";
import { ErrorRateAlerter } from "./monitoring/errorRate.js";
import { errorDetail, reportToSentry } from "./monitoring/report.js";
import { NotableDirectory } from "./notable/directory.js";
import type { NotableLookup } from "./notable/mapping.js";
import {
  AdsbLolRouteService,
  type RouteEnricher,
  type RouteResolver,
} from "./providers/adsblolRoutes.js";
import { isPacedRefusal } from "./providers/backupQuota.js";
import { CircuitOpenError } from "./providers/circuitBreaker.js";
import { SlowPrimaryError } from "./providers/fallback.js";
import { SustainedFallbackAlerter } from "./providers/fallbackAlert.js";
import {
  type Bbox,
  type PositionProvider,
  chainIncludesAdsbLol,
  selectProvider,
} from "./providers/index.js";
import { UpstreamBudget } from "./providers/upstreamBudget.js";
import { type ApnsTransport, Http2ApnsTransport, createApnsTransport } from "./push/apns.js";
import { makeFeedStamper } from "./registry/feedStamp.js";
import { DrizzleRegistryReviewStore, type RegistryReviewStore } from "./registry/reviewRunStore.js";
import { serializeRequest } from "./requestLog.js";
import { registerAircraftRoute } from "./routes/aircraft.js";
import { registerCatchesRoute } from "./routes/catches.js";
import { type ChallengesAvailability, registerChallengesRoutes } from "./routes/challenges.js";
import { registerDevicesRoutes } from "./routes/devices.js";
import { type FeedProbeResult, makeFeedProbe, parseCanaryBbox } from "./routes/feedProbe.js";
import { registerHandlesRoute } from "./routes/handles.js";
import { registerInvitesRoutes } from "./routes/invites.js";
import { registerLeaderboardRoute } from "./routes/leaderboard.js";
import { registerMetadataRoute } from "./routes/metadata.js";
import {
  MIN_REGISTRY_REVIEW_TOKEN_LENGTH,
  registerRegistryReviewRoute,
} from "./routes/registryReview.js";
import { registerRoutesRoute } from "./routes/routes.js";
import {
  MIN_SENTRY_HOOK_SECRET_LENGTH,
  SENTRY_HOOK_PATH,
  registerSentryHookRoute,
  triageFireUrl,
} from "./routes/sentryHook.js";
import { registerStatsRoute } from "./routes/stats.js";
import { registerStreakForgivenessRoute } from "./routes/streakForgiveness.js";
import {
  DrizzleStreakForgivenessStore,
  type StreakForgivenessStore,
} from "./streaks/forgiveness.js";

/**
 * buildApp() is an app factory — it creates and configures a Fastify instance
 * but does NOT call `.listen()`.
 *
 * Why a factory?  Tests call `buildApp()` and use Fastify's built-in
 * `app.inject()` to fire requests over a fake in-process transport — no real
 * TCP port, no port conflicts, no network needed.  The production entrypoint
 * (`src/index.ts`) calls the same factory and then adds `.listen()`.
 * This keeps test setup trivial and prevents "address already in use" races.
 */
export interface BuildAppOptions {
  /**
   * Position provider override (tests inject a stub here). Production passes
   * nothing and we select from POSITION_PROVIDER env once, at build time.
   */
  provider?: PositionProvider;
  /** Tile-cache TTL / staleness override (env-tunable in production). */
  cacheConfig?: Parameters<typeof registerAircraftRoute>[1]["cacheConfig"];
  /** Injectable clock (unix ms) for deterministic cache tests. */
  now?: () => number;
  /**
   * Per-fresh-fetch snapshot hook (tests inject a spy). Production defaults to
   * the registry-enrich sink when DATABASE_URL is set; left undefined in the
   * DB-less route tests so they never touch Postgres.
   */
  onFreshSnapshot?: Parameters<typeof registerAircraftRoute>[1]["onFreshSnapshot"];
  /**
   * Registry-stamped feed (`REGISTRY_FEED_TYPES=1`): /v1/aircraft carries the
   * registry's typecode/registration wherever the registry has one. Read once
   * at construction; tests pass a boolean. Default off.
   */
  registryFeedTypes?: boolean;
  /** Database the feed stamp reads (tests inject PGlite). Default: the production handle. */
  feedStampDb?: () => Database;
  /** Feed-stamp lookup timeout, ms (tests). Default 250. */
  feedStampTimeoutMs?: number;
  /**
   * Origin → destination route enricher (tests inject a fake or omit). Production
   * defaults to the adsb.lol routeset lookup when the adsb.lol provider is
   * active; left undefined in tests so they never hit the network.
   */
  routeEnricher?: RouteEnricher;
  /**
   * Per-callsign route resolver for GET /v1/routes/{callsign} AND for
   * POST /v1/catches route-guess verification (tests inject a fake). Production
   * defaults to the SAME AdsbLolRouteService instance as the enricher (shared
   * cache); absent both → the endpoint isn't registered and route guesses
   * verify as incorrect (never blocking the catch).
   */
  routeResolver?: RouteResolver;
  /**
   * Metadata store override (tests inject a PGlite-backed or in-memory store
   * here). Production passes nothing and we lazily build a Drizzle store over
   * the `DATABASE_URL` Postgres connection.
   */
  metadataStore?: MetadataStore;
  /** Identity store override (devices + handles). Lazily built over Postgres in prod. */
  identityStore?: IdentityStore;
  /** Catch store override (catches + leaderboard). Lazily built over Postgres in prod. */
  catchStore?: CatchStore;
  /**
   * The notable-planes directory (src/notable/): stamps `notable` on
   * /v1/aircraft and confirms an uploaded catch's notable claim. Omitted
   * (production), the app loads the committed snapshot; tests inject a small
   * one.
   */
  notableDirectory?: NotableLookup;
  /** Injectable clock (unix seconds) for deterministic catch-validation tests. */
  nowSeconds?: () => number;
  /** Override for GUESS_RECREDIT_CLOSES (tests). */
  guessRecreditCloses?: Date;
  /** Challenge store override (tests inject a PGlite-backed store). Lazily built over Postgres in prod. */
  challengeStore?: ChallengeStore;
  /**
   * Challenges feature flag (spec §11.2 kill switch). Production reads
   * `CHALLENGES_ENABLED === "true"` once at build time; tests pass a function
   * so a suite can flip it mid-run. When off, every challenge route except
   * GET /v1/challenges/config answers 404.
   */
  challengesEnabled?: () => boolean;
  /**
   * What GET /v1/challenges/config reports. Production: `CHALLENGES_AVAILABILITY`
   * ("testflight" | "public", default "testflight") and `CHALLENGES_MIN_BUILD`
   * (default 0). Tests override.
   */
  challengesConfig?: { availability: ChallengesAvailability; minBuild: number };
  /**
   * APNs transport override (tests inject a fake that records payloads).
   * Production builds one from APNS_* env; absent credentials yield a no-op
   * transport that logs "push disabled" once at startup.
   */
  apnsTransport?: ApnsTransport;
  /**
   * Overtaken-detection store override (tests inject a PGlite-backed one).
   * Production wraps the same Postgres handle + challenge store.
   */
  overtakenStore?: OvertakenStore;
  /**
   * How post-reply work (the overtaken evaluation) is deferred. Production uses
   * `setImmediate`; tests pass a collector so the after-reply work can be run
   * and awaited deterministically instead of slept on.
   */
  scheduleAfterReply?: (task: () => void) => void;
  /**
   * Called synchronously with the promise of each scheduled overtaken
   * evaluation, so a test can await it. Production leaves it undefined.
   */
  onOvertakenEvaluation?: (evaluation: Promise<OvertakenSummary>) => void;
  /**
   * Forgiven-streak-days store override for GET /v1/streak-forgiveness (tests
   * inject a PGlite-backed or stub one). Lazily built over Postgres in prod.
   */
  streakForgivenessStore?: StreakForgivenessStore;
  /**
   * Stored-import-run store override for GET /v1/admin/registry-review (tests
   * inject a PGlite-backed or stub one). Lazily built over Postgres in prod.
   */
  registryReviewStore?: RegistryReviewStore;
  /**
   * The shared secret for GET /v1/admin/registry-review. Production reads
   * `REGISTRY_REVIEW_TOKEN` once at build time; a value passed here wins over
   * the environment, an explicit `undefined` included. Unset, empty or shorter
   * than 32 characters means the route answers 404 to everyone.
   */
  registryReviewToken?: string;
  /**
   * The three secrets of POST /v1/hooks/sentry. Production reads
   * `SENTRY_HOOK_SECRET`, `TRIAGE_FIRE_URL` and `TRIAGE_FIRE_TOKEN` once at
   * build time; passing this object (even empty) wins over the environment.
   * Any of the three missing or unusable means the route answers 404 to
   * everyone. `fetchFn` replaces the outgoing request in tests.
   */
  sentryHook?: {
    secret?: string;
    fireUrl?: string;
    fireToken?: string;
    fetchFn?: typeof fetch;
    /** Called when a background fire request has ended (tests wait on it). */
    onFireSettled?: (fireStatus: number | null) => void;
  };
  /** Injectable clock (unix ms) for the rate limiters (tests pass a fake). */
  rateLimitNow?: () => number;
  /**
   * Browser origins allowed to read GET /v1/stats (tests override). Production
   * defaults to the marketing site and its preview deployment;
   * `STATS_ALLOWED_ORIGINS` (comma-separated) extends it without a code change.
   */
  statsAllowedOrigins?: readonly string[];
  /**
   * Handle-suggestion candidate generator override (tests force a known set,
   * including a pre-claimed handle, to assert availability filtering). Production
   * uses the default word-bank generator.
   */
  handleCandidateGenerator?: (batchSize: number) => string[];
  /**
   * Readiness probe override (tests inject success/failure). Production pings
   * Postgres (`SELECT 1`) through the shared pool — see GET /readyz.
   */
  readyProbe?: () => Promise<void>;
  /**
   * Position-feed probe override for GET /readyz (tests inject a hang or a
   * canned result). Production probes the live tile cache for `canaryBbox` —
   * see routes/feedProbe.ts.
   */
  feedProbe?: () => Promise<FeedProbeResult>;
  /**
   * The sky the readiness canary watches. Production reads `CANARY_BBOX` once
   * at build time (default: the Bay Area); tests pass a bbox that matches
   * their stub provider's fixture.
   */
  canaryBbox?: Bbox;
  /**
   * Upstream request budget override. Production builds one from
   * `UPSTREAM_RPS` (default 0.8/s, under adsb.fi's 1/s). When `provider` is
   * injected (tests) there is no budget unless one is passed here, so route
   * tests are not slowed by real waits.
   */
  upstreamBudget?: UpstreamBudget;
  /**
   * Route log lines to this stream instead of the default logger (which is off
   * under NODE_ENV=test). Tests use it to assert what the server logs.
   */
  logStream?: { write(line: string): void };
}

export async function buildApp(options: BuildAppOptions = {}): Promise<FastifyInstance> {
  const app = Fastify({
    // Request lines carry the real client IP and user agent (see requestLog.ts).
    logger: options.logStream
      ? { level: "info", stream: options.logStream, serializers: { req: serializeRequest } }
      : process.env.NODE_ENV !== "test" && {
          level: "info",
          serializers: { req: serializeRequest },
        },
    // ── Resource ceilings (256 MB shared-cpu VM — see fly.toml) ──────────────
    // Fastify ships with NO request timeout and NO connection timeout, so a
    // client that opens a socket and dribbles bytes (or never finishes a body)
    // holds a connection and its buffers indefinitely. On a single small VM
    // that is a free denial-of-service. Every real request here finishes in
    // tens of milliseconds; the upstream ADS-B fetch is the slow path and it
    // has its own timeout well under 15 s.
    requestTimeout: 15_000,
    // Idle-socket ceiling: kills sockets that connect and then say nothing.
    // Longer than requestTimeout so it never pre-empts a legitimate slow
    // request — it only reaps sockets that aren't making one.
    connectionTimeout: 30_000,
    // 64 KB, down from Fastify's 1 MB default. Every body this API accepts is
    // tiny: POST /v1/devices is literally `{}`, a handle claim is a few dozen
    // bytes, and POST /v1/catches is ~300–400 bytes. 64 KB leaves ~150× head-
    // room over the largest real request while making a memory-exhaustion
    // upload pointless. Raising this needs a matching look at the VM size.
    bodyLimit: 65_536,
    // DELIBERATELY FALSE (was true from 2026-06-10 until 2026-09-06).
    // `trustProxy: true` makes `request.ip` the LEFTMOST X-Forwarded-For entry
    // — a value the client writes. Verified against production on 2026-09-06:
    // 30 GETs to /v1/handles/suggestions returned 429, then the same request
    // with `X-Forwarded-For: 10.9.8.1` returned 200, and every subsequent
    // invented value bought another full bucket. Every per-IP limit was
    // decorative. With this false, `request.ip` is the real TCP peer and can't
    // be forged; the "everyone shares one bucket behind the proxy" problem the
    // 2026-06-10 fix was solving is now solved properly, by reading the
    // Fly-Proxy-set `Fly-Client-IP` header — see src/identity/clientIp.ts,
    // which is the ONLY thing rate limiters key on.
    trustProxy: false,
  });

  // Gzip JSON bodies over 1 KB for clients that accept it (all iOS builds do,
  // via URLSession). The aircraft list is the main beneficiary.
  registerCompression(app);

  // 5xx bodies never carry err.message (drizzle puts SQL + params in it).
  installErrorHandler(app);

  // Alert when 5xx answers pile up, whatever produced them: most of ours are
  // deliberate 503 replies that Sentry's error handler never sees. /readyz and
  // /healthz are excluded: the uptime monitor already pages on those.
  const errorRateAlerter = new ErrorRateAlerter({
    now: options.rateLimitNow,
    onAlert: (alert) => {
      const { errors, total, windowMs, routes } = alert;
      const pct = Math.round((errors / total) * 100);
      const mins = Math.round(windowMs / 60_000);
      const top = routes
        .slice(0, 3)
        .map((r) => `${r.route} ${r.errors}`)
        .join(", ");
      const message = `API 5xx rate ${pct}% (${errors} of ${total}) over ${mins} min: ${top}`;
      app.log.error({ errors, total, routes }, message);
      reportToSentry(app.log, apiErrorRateTitle(alert), "error", ["api-5xx-rate"], {
        errors,
        total,
        window_minutes: mins,
        routes,
      });
    },
  });
  app.addHook("onResponse", async (request, reply) => {
    const route = request.routeOptions.url ?? "unmatched";
    if (route === "/readyz" || route === "/healthz") return;
    // Sentry's own webhook. Counting its failures could raise the 5xx alert
    // in Sentry, whose webhook lands on this route again.
    if (route === SENTRY_HOOK_PATH) return;
    errorRateAlerter.record(reply.statusCode, route);
  });

  // Provider is selected ONCE at build time (env read here, not per-request).
  // The default is adsb.fi with an adsb.lol fallback; every engaged
  // fallback is logged — a silently-dead primary must not look healthy (the
  // client-side silent-failover lesson from the 2026-06-21 cutover).
  //
  // A log line is enough to explain an incident after the fact, but nobody
  // watches the Fly log live, so a primary that stays dead for hours reads as
  // a healthy system. The alerter turns the engage/recover edges into ONE
  // Sentry message per hour once the fallback has been engaged for five
  // minutes (a flapping feed counts as engaged: a run only ends after two
  // quiet minutes) — the timing logic lives in SustainedFallbackAlerter and
  // is unit-tested with an injected clock.
  // (Since 2026-10-20 the primary is adsb.fi and the fallback adsb.lol.)
  // Whether the backup failed the last time it was asked. The alert below
  // fires on the primary's failures alone, so without this it would say users
  // are fine in the middle of an outage.
  let backupFailing = false;
  const fallbackAlerter = new SustainedFallbackAlerter({
    // Shares the rate limiters' injectable clock (same unix-ms units), the way
    // the /v1/stats memo does — one fake clock per test, not three.
    now: options.rateLimitNow,
    onAlert: ({ engagedForMs, primaryError }) => {
      const minutes = Math.round(engagedForMs / 60_000);
      app.log.error(
        { err: primaryError, engagedForMs },
        `primary position feed has been down for ~${minutes} min; still serving the fallback`,
      );
      // Fingerprint pinned so every hour of one incident lands in ONE issue
      // (the minutes in the title vary) and never merges with the outage
      // issue below. reportToSentry imports the SDK lazily; see its header.
      reportToSentry(
        app.log,
        backupFeedInUseTitle(provider.name, engagedForMs, primaryError, !backupFailing),
        // A warning while the backup serves: it shows in Sentry and emails
        // nobody (rule 6197797 emails for error and above; Noah's call,
        // 2026-12-10). With the backup failing too it is an error again.
        backupFailing ? "error" : "warning",
        ["position-feed-fallback"],
        {
          minutes_so_far: minutes,
          primary_error: errorDetail(primaryError),
          backup_serving: !backupFailing,
        },
      );
    },
  });
  // The second, louder alerter: BOTH feeds failing. Same state machine, same
  // thresholds, different edge — it engages on FallbackProvider.onBothFailed
  // and clears when EITHER feed serves. This is the "users are getting 503"
  // signal; the one above is "we are on the backup feed". From 2026-10-03 to
  // 2026-10-19 only the first existed, so a total outage read as a degraded
  // one. (The uptime canary on /readyz is the belt to this suspender.)
  const outageAlerter = new SustainedFallbackAlerter({
    now: options.rateLimitNow,
    onAlert: ({ engagedForMs, primaryError }) => {
      const minutes = Math.round(engagedForMs / 60_000);
      app.log.error(
        { err: primaryError, engagedForMs },
        `position feed DOWN for ~${minutes} min: both providers failing, clients get 503 past the last-good window`,
      );
      reportToSentry(
        app.log,
        feedOutageTitle(provider.name, engagedForMs),
        "fatal",
        ["position-feed-outage"],
        { minutes_so_far: minutes, latest_error: errorDetail(primaryError) },
      );
    },
  });
  // A feed that answers 429 or 403 is telling us to stop, and adsb.fi counts
  // those answers toward an IP ban: that gets its own alert, at most hourly
  // per feed. Other circuit openings are logged only; if they last, the
  // sustained-fallback and outage alerters above already page.
  const lastRejectedAlertAt = new Map<string, number>();
  const alertNow = options.rateLimitNow ?? Date.now;
  const provider =
    options.provider ??
    selectProvider(
      process.env,
      {
        onFallback: (err) => {
          // While the primary's circuit is open every request "fails" instantly;
          // the opening itself was logged once, so don't repeat it per poll.
          // A hedge on a slow primary is not logged per request either: the
          // "position feed fetched" line names the feed that served and how
          // long it took, and the alerter below reports a slow spell.
          if (!(err instanceof CircuitOpenError) && !(err instanceof SlowPrimaryError)) {
            app.log.warn({ err }, "primary position feed failed; serving the fallback feed");
          }
          fallbackAlerter.recordFallback(err);
        },
        onRecovered: () => {
          app.log.info("primary position feed recovered; fallback disengaged");
          backupFailing = false;
          fallbackAlerter.recordRecovery();
          outageAlerter.recordRecovery();
        },
        // Not logged here: the aircraft route already warns per request when it
        // has nothing to serve, and a log line per poll during an outage is
        // noise. The alerter turns the stream into one message per hour.
        // A paced refusal is not an outage: the backup answered that tile
        // seconds ago and the cache serves it.
        onBothFailed: (err) => {
          if (isPacedRefusal(err)) return;
          backupFailing = true;
          outageAlerter.recordFallback(err);
        },
        onHedgeCapReached: (cap) =>
          app.log.warn(
            { cap },
            "hedged feed requests reached today's cap; a slow primary is now waited for until 00:00 UTC",
          ),
        onSecondaryServed: () => {
          backupFailing = false;
          outageAlerter.recordRecovery();
        },
      },
      {
        now: options.rateLimitNow,
        onOpen: ({ provider: feed, cooldownMs, error, rejected }) => {
          const secs = Math.round(cooldownMs / 1000);
          app.log.warn(
            { err: error, provider: feed, cooldownMs },
            `${feed} circuit opened; skipping it for ${secs} s`,
          );
          if (!rejected) return;
          const now = alertNow();
          const last = lastRejectedAlertAt.get(feed);
          if (last !== undefined && now - last < 60 * 60_000) return;
          lastRejectedAlertAt.set(feed, now);
          // The upstream's error carries its rate-limit headers.
          reportToSentry(
            app.log,
            feedRefusingTitle(feed, error),
            "error",
            ["position-feed-rejected", feed],
            { feed, upstream_error: errorDetail(error), skipping_for_seconds: secs },
          );
        },
        onClose: ({ provider: feed, openForMs }) => {
          app.log.info(
            { provider: feed, openForMs },
            `${feed} circuit closed after ${Math.round(openForMs / 1000)} s`,
          );
        },
      },
      {
        now: options.rateLimitNow,
        // Our own budget, not the upstream, kept a request from the backup
        // feed. At most once per clock hour per kind (QuotaProvider). Pacing
        // is the budget working, so it is a warning; a spent hour or day means
        // the backup is dark until the window ends.
        onLimited: (event) => {
          const { provider: feed, reason, usedThisHour, usedToday, limits } = event;
          const what =
            reason === "pace"
              ? `Backup feed ${feed} is being paced by our request budget`
              : `Backup feed ${feed} is dark: our request budget for the ${reason} is spent`;
          app.log.warn({ provider: feed, reason, usedThisHour, usedToday, limits }, what);
          reportToSentry(
            app.log,
            backupBudgetTitle(event),
            reason === "pace" ? "warning" : "error",
            ["backup-feed-budget", feed, reason],
            {
              feed,
              used_this_hour: usedThisHour,
              used_today: usedToday,
              limit_per_hour: limits.perHour,
              limit_per_day: limits.perDay,
              what_to_do:
                "If adsb.lol has raised the key's limits, raise REAPI_LIMITS in src/providers/backupQuota.ts and deploy.",
            },
          );
        },
      },
    );

  // Cache TTL / staleness from env, overridable per-build (tests pass explicit
  // values). Falls back to TileCache's documented defaults when unset.
  const cacheConfig = options.cacheConfig ?? {
    ttlSeconds: envInt("CACHE_TTL_SECONDS"),
    staleMaxSeconds: envInt("STALE_MAX_SECONDS"),
    tileSizeDeg: envFloat("CACHE_TILE_SIZE_DEG"),
  };

  // ── Rate limiters ─────────────────────────────────────────────────────────
  //
  // In-memory token buckets, one per concern, declared here because several
  // routes share one instance. Read RateLimiter's header for the two caveats
  // that shape these numbers: limits are PER MACHINE (we run two, so the real
  // ceiling is 2× everything below — accepted), and buckets are keyed by the
  // Fly-Proxy-observed client IP (src/identity/clientIp.ts), never by anything
  // the client can set.
  //
  // Per-IP limits are deliberately generous because MANY PHONES SHARE ONE IPv4
  // (carrier CGNAT, airport and café Wi-Fi) — a limit tuned to one device would
  // 429 a whole coffee shop. Per-device limits can be tight, since a device
  // token maps to exactly one phone.
  //
  // The clock is injectable so tests drive the buckets deterministically; the
  // limiters live as long as the app instance.
  const rlNow = options.rateLimitNow;
  const registerLimiter = new RateLimiter({ capacity: 20, windowMs: 60_000 }, rlNow); // 20/min per IP
  const handleLimiter = new RateLimiter({ capacity: 5, windowMs: 60_000 }, rlNow); // 5/min per device
  const catchLimiter = new RateLimiter({ capacity: 60, windowMs: 60_000 }, rlNow); // 60/min per device
  // Hangar deletes: their own bucket so a bulk delete can't starve uploads.
  const catchDeleteLimiter = new RateLimiter({ capacity: 120, windowMs: 60_000 }, rlNow); // 120/min per device
  // The one-time guess re-credit sweep: its own bucket so a few hundred
  // back-to-back calls can't starve uploads. The client paces itself under it.
  const guessRecreditLimiter = new RateLimiter({ capacity: 120, windowMs: 60_000 }, rlNow); // 120/min per device
  const suggestLimiter = new RateLimiter({ capacity: 30, windowMs: 60_000 }, rlNow); // 30/min per IP
  // 120/min per IP on the position poll. The client polls every 10 s normally
  // and every 2 s when data-starved (30/min worst case per phone), so this is
  // headroom for ~4 simultaneously-starved phones on one IP — and a hard stop
  // on a runaway loop, which is what actually threatens the upstream quota.
  const aircraftLimiter = new RateLimiter({ capacity: 120, windowMs: 60_000 }, rlNow);
  // 300/min per IP on metadata. Sized off the real burst: the ambient prefetch
  // can fire 40–60 lookups in a few seconds on a first launch near SFO, and the
  // app renders a 429 as an error pill, so being stingy here is a visible bug.
  const metadataLimiter = new RateLimiter({ capacity: 300, windowMs: 60_000 }, rlNow);
  // 30/min per DEVICE on the Hangar restore read (one probe + 500-row pages per
  // launch in the honest client).
  const catchesListLimiter = new RateLimiter({ capacity: 30, windowMs: 60_000 }, rlNow);
  // 300/min per IP on the (unauthenticated) leaderboard. The honest client
  // reads it on Profile/Leaderboard opens — a handful per minute at most —
  // and shipped clients show a 429 as an error, so the ceiling is sized for
  // many phones behind one CGNAT / venue Wi-Fi IP; it only stops a loop from
  // turning full-table aggregations into DB load.
  const leaderboardLimiter = new RateLimiter({ capacity: 300, windowMs: 60_000 }, rlNow);
  // 120/min per IP across ALL bearer routes, taken BEFORE the token lookup so
  // unauthenticated probing is metered — previously a bad token cost the
  // attacker one request and cost us a database round-trip, unbounded. Shared
  // by the bearer routes in devices.ts, catches.ts and challenges.ts; the
  // per-device limiters still apply after auth.
  const bearerIpLimiter = new RateLimiter({ capacity: 120, windowMs: 60_000 }, rlNow);
  // Challenges (spec §10.3). Per-device limits are abuse ceilings, not product
  // limits (D15: no cap on how many challenges a person creates or joins).
  const challengeCreateLimiter = new RateLimiter({ capacity: 30, windowMs: 3_600_000 }, rlNow); // 30/h per device
  const challengeReadLimiter = new RateLimiter({ capacity: 120, windowMs: 60_000 }, rlNow); // 120/min per device
  const challengeMutateLimiter = new RateLimiter({ capacity: 30, windowMs: 3_600_000 }, rlNow); // 30/h per device
  // Invite-code lookups: per IP, BEFORE any token or DB read — this limiter is
  // what makes a ~30-bit code unguessable in practice.
  const inviteIpLimiter = new RateLimiter({ capacity: 30, windowMs: 60_000 }, rlNow); // 30/min per IP
  const challengeConfigIpLimiter = new RateLimiter({ capacity: 60, windowMs: 60_000 }, rlNow); // 60/min per IP
  // Push-token registration: 30/h per device, the same ceiling as the other
  // per-device mutations. The honest client calls it once per launch at most
  // (APNs hands back the same token until the app is reinstalled).
  const pushTokenLimiter = new RateLimiter({ capacity: 30, windowMs: 3_600_000 }, rlNow);
  // GET /v1/streak-forgiveness: unauthenticated, so per IP. The honest client
  // asks a few times a day and the answer is memoised, so this is only a
  // ceiling on how fast one address can spin the route — generous for the same
  // shared-IPv4 reason as the other per-IP limits.
  const streakForgivenessLimiter = new RateLimiter({ capacity: 120, windowMs: 60_000 }, rlNow); // 120/min per IP
  // GET /v1/admin/registry-review: 30 per 10 min per IP, taken before the
  // token is looked at. The one honest caller reads it once a day (a handful
  // of times when someone is debugging), so unlike the limits above there is
  // no shared-IPv4 crowd to leave room for, and a slow refill is what brakes
  // a wrong-token guesser: about 4,300 tries a day per address per machine
  // against a secret of 128 bits or more.
  const registryReviewLimiter = new RateLimiter({ capacity: 30, windowMs: 600_000 }, rlNow);
  // POST /v1/hooks/sentry: the same 30 per 10 min per IP, taken before the
  // signature is looked at. Sentry sends one webhook per alert, and the route
  // relays at most 20 an hour, so an honest sender stays far under it.
  const sentryHookLimiter = new RateLimiter({ capacity: 30, windowMs: 600_000 }, rlNow);

  // ── Routes ────────────────────────────────────────────────────────────────

  /**
   * GET /healthz
   * Fly.io health check (fly.toml [[http_service.checks]]). Returns 200 as long
   * as the process is up and can handle requests. Deliberately NO DB ping and
   * NO upstream probe: Fly restarts machines that fail this check, and
   * restarting the API because the *database* or *adsb.lol* is down would just
   * add churn on top of the real outage. End-to-end readiness (process + DB +
   * position feed) lives at /readyz, registered after the aircraft route below.
   *
   * The body is deliberately just `{ status: "ok" }`. It used to include the
   * package version, which told an unauthenticated caller exactly which build
   * is running — free reconnaissance for anyone matching a dependency CVE to a
   * release. Nothing consumed it — no deploy script, no iOS code path, and no
   * Sentry release tag (instrument.ts sets no `release`) — so it's gone rather
   * than moved behind auth. Version at a glance: `fly image show -a tailspot-api`.
   */
  app.get("/healthz", async () => {
    return { status: "ok" };
  });

  // Notable planes: one directory for the whole app, so the star the
  // aircraft feed shows and the claim the catch upload confirms always agree.
  const notableDirectory =
    options.notableDirectory ??
    NotableDirectory.fromSnapshot({
      onError: (err) =>
        app.log.error({ err }, "notable snapshot failed to load; no plane is notable"),
    });

  // GET /v1/aircraft — cached, single-flighted position proxy (WP 1.3).
  //
  // Opportunistic registry enrichment: each fresh upstream fetch carries the
  // typecode/registration for foreign airframes the FAA registry can't resolve,
  // so we fire-and-forget those into the registry (non-destructive). Gated on
  // DATABASE_URL so the DB-less route tests never touch Postgres; an injected
  // override (tests) always wins. getDb()/Sentry stay untouched until a snapshot
  // actually arrives.
  const onFreshSnapshot =
    options.onFreshSnapshot ??
    (process.env.DATABASE_URL
      ? makeRegistryEnrichSink(getDb, (err) =>
          app.log.warn({ err }, "opportunistic registry enrich failed"),
        )
      : undefined);
  // Registry-stamped feed (off unless REGISTRY_FEED_TYPES=1): the registry's
  // typecode/registration replace the feed's before a snapshot is cached.
  // Needs a database: without DATABASE_URL (and no injected handle) it stays off.
  const feedStampDb = options.feedStampDb ?? (process.env.DATABASE_URL ? getDb : undefined);
  const stampSnapshot =
    (options.registryFeedTypes ?? process.env.REGISTRY_FEED_TYPES === "1") && feedStampDb
      ? makeFeedStamper({
          getDb: feedStampDb,
          timeoutMs: options.feedStampTimeoutMs,
          onStats: (stats) => app.log.info(stats, "position feed registry stamp"),
          onWarn: (err) =>
            app.log.warn({ err }, "registry feed stamp skipped; serving the feed unstamped"),
        })
      : undefined;
  // Opportunistic origin → destination enrichment: adsb.lol carries route only
  // via a separate per-callsign GET, so each served snapshot is passed through a
  // per-callsign-cached lookup that attaches `route` without blocking the
  // position response (see AdsbLolRouteService). Enabled whenever adsb.lol is
  // anywhere in the provider chain — the composite's name is the members
  // joined by "+", and since 2026-10-20 adsb.lol is the FALLBACK half of the
  // default "adsbfi+adsblol" ("adsbfi+adsblolreapi" with the re-api key, so
  // the match is on the "adsblol" prefix) — and outside tests (so the route suite never
  // hits the network); an injected override (tests) always wins. Route
  // lookups stay adsb.lol-direct whichever feed serves positions: routes are
  // cached per callsign, non-blocking metadata, and adsb.lol is the only
  // aggregator with a route DB. They read vrs-standing-data.adsb.lol first and
  // reach api.adsb.lol (and its 500/day quota) only on a transport error.
  const routeEnricher =
    options.routeEnricher ??
    (process.env.NODE_ENV !== "test" && chainIncludesAdsbLol(provider.name)
      ? new AdsbLolRouteService({
          onError: (err) => app.log.warn({ err }, "route lookup failed"),
        })
      : undefined);
  // ── Upstream request budget ───────────────────────────────────────────────
  // At most UPSTREAM_RPS (default 0.8) feed requests per second from this
  // process, under adsb.fi's 1/s. When the budget is spent, requests wait up
  // to 2 s for a slot: a tile with nothing servable goes first, and a tile up
  // to 30 s old queues to refresh behind it, served from cache if its turn
  // can't come in time. See providers/upstreamBudget.ts and TileCache.get.
  //
  // If the budget stays saturated for five minutes (same state machine as the
  // feed alerters: a run ends after two quiet minutes), that is the signal to
  // revisit capacity, so it alerts at most hourly.
  const upstreamBudget =
    options.upstreamBudget ??
    (options.provider === undefined
      ? new UpstreamBudget({ ratePerSecond: envFloat("UPSTREAM_RPS") })
      : undefined);
  const SATURATED_CACHE_AGE_SECONDS = 20;
  const budgetAlerter = new SustainedFallbackAlerter({
    now: options.rateLimitNow,
    onAlert: ({ engagedForMs }) => {
      const minutes = Math.round(engagedForMs / 60_000);
      const message = `Position feed request budget saturated for ~${minutes} min: serving cached planes up to 30 s old`;
      app.log.error({ engagedForMs, refused: upstreamBudget?.refused }, message);
      reportToSentry(
        app.log,
        feedRequestCapTitle(engagedForMs),
        "error",
        ["position-feed-budget"],
        {
          minutes_so_far: minutes,
          refused: upstreamBudget?.refused,
          what_to_do:
            "Raise UPSTREAM_RPS if the primary feed allows it, widen tiles, or add a feed.",
        },
      );
    },
  });
  const tileCache = registerAircraftRoute(app, {
    provider,
    throttle: upstreamBudget
      ? {
          budget: upstreamBudget,
          onThrottled: (event) => {
            if (event.kind === "refused") {
              app.log.warn(event, "position feed budget refused a tile with nothing cached");
              budgetAlerter.recordFallback(event);
              return;
            }
            // A refresh serves cache only when its turn in line can't come
            // within maxWaitMs. Once, at ~11 s old, can be a brief burst; a
            // refresh deferred until the cache is twice the TTL old means
            // the budget is genuinely short.
            if ((event.cacheAgeSeconds ?? 0) >= SATURATED_CACHE_AGE_SECONDS) {
              budgetAlerter.recordFallback(event);
            }
          },
          onGranted: () => budgetAlerter.recordRecovery(),
        }
      : undefined,
    ipLimiter: aircraftLimiter,
    cacheConfig,
    now: options.now,
    onFreshSnapshot,
    stampSnapshot,
    routeEnricher,
    notable: notableDirectory,
    // One info line per genuine upstream fetch (≤ 1 per tile per 10 s): which
    // feed answered, how many planes, how long it took. This is the record of
    // "which API served when" — the engage/recover warnings above only mark
    // the edges, and during the 2026-10-20 outage nothing said which feed had
    // produced any given response.
    onUpstreamFetch: (event) => app.log.info(event, "position feed fetched"),
  });

  /**
   * GET /readyz
   * End-to-end readiness: 200 only when the process is up, Postgres answers a
   * `SELECT 1`, AND the position feed can serve planes for the canary bbox
   * through the same tile cache the phones use. This is the URL the external
   * uptime monitor watches (Sentry monitor 8072647). Three failure modes, one
   * URL, because the free Sentry plan has exactly one uptime slot:
   *
   *   { "status": "ok" | "unavailable",
   *     "checks": { "db": "ok" | "unavailable",
   *                 "feed": "ok" | "stale" | "fallback" | "unavailable" | "timeout",
   *                 "feedSource": "organic" | "probe",      // absent on timeout
   *                 "feedProvider": "adsbfi" | "adsblol" } }  // the feed that
   *                                                           // produced the proof
   *
   * `stale` (serving last-good) and `fallback` (on the backup feed) are still
   * 200 — users are getting planes — but visible in the body for a human
   * reading the monitor's captured response. `unavailable` / `timeout` on
   * either check is 503. Until 2026-10-19 this route checked only the DB, and
   * a sixteen-day feed outage never turned it red (see routes/feedProbe.ts).
   *
   * Budgets: the DB gets 3 s, the feed 4 s, both run concurrently, so the
   * response always lands inside the monitor's 5 s timeout. A probe that
   * overruns is reported, not awaited; the timers are cleared so injected test
   * probes don't leak into vitest's open-handle check. The DB probe is resolved
   * lazily per-request (same pattern as the stores below): building the app
   * never touches DATABASE_URL, so DB-less tests stay DB-less.
   */
  const readyProbe =
    options.readyProbe ??
    (async () => {
      await getDb().execute(sql`select 1`);
    });
  const feedProbe =
    options.feedProbe ??
    makeFeedProbe(tileCache, options.canaryBbox ?? parseCanaryBbox(process.env.CANARY_BBOX), {
      now: options.now,
    });
  app.get("/readyz", async (request, reply) => {
    // Each probe is entered through a resolved promise so a probe that throws
    // synchronously (a misconfigured injection, a getDb() that rejects before
    // awaiting) is a 503 like any other failure, never a 500 out of Promise.all.
    let feedSource: "organic" | "probe" | undefined;
    let feedProvider: string | undefined;
    const [db, feed] = await Promise.all([
      withTimeout(Promise.resolve().then(readyProbe), 3_000, "database probe").then(
        () => "ok" as const,
        (err: unknown) => {
          request.log.warn({ err }, "readiness: database probe failed");
          return "unavailable" as const;
        },
      ),
      withTimeout(Promise.resolve().then(feedProbe), 4_000, "position feed probe").then(
        (result) => {
          feedSource = result.source;
          feedProvider = result.provider;
          if (result.status === "unavailable") {
            request.log.warn({ err: result.error }, "readiness: position feed probe failed");
            return result.status;
          }
          // Fresh data while the primary is down is worth naming: it says the
          // backup feed is carrying the product right now.
          return result.status === "ok" && fallbackAlerter.isEngaged ? "fallback" : result.status;
        },
        (err: unknown) => {
          // makeFeedProbe never rejects, so a rejection here is the deadline —
          // or an injected/broken probe, which is an outage of the probe itself.
          const timedOut = err instanceof ProbeTimeoutError;
          request.log.warn(
            { err },
            timedOut
              ? "readiness: position feed probe timed out"
              : "readiness: position feed probe threw",
          );
          return timedOut ? ("timeout" as const) : ("unavailable" as const);
        },
      ),
    ]);
    const ready = db === "ok" && (feed === "ok" || feed === "stale" || feed === "fallback");
    // `feedSource` says whether the feed verdict came from a phone's own recent
    // fetch (`organic`, no request made) or the canary tile (`probe`); absent on
    // a timeout. It is what a human reads to know whether the canary is spending
    // upstream quota.
    const body = {
      status: ready ? "ok" : "unavailable",
      checks: {
        db,
        feed,
        ...(feedSource ? { feedSource } : {}),
        ...(feedProvider ? { feedProvider } : {}),
      },
    };
    return ready ? body : reply.code(503).send(body);
  });

  // GET /v1/routes/{callsign} — per-callsign route lookup for the iOS catch
  // route backfill (2026-07-04). Shares the enricher's cache when the default
  // AdsbLolRouteService is in play (a hot flight is a map read); an injected
  // resolver (tests) always wins. Registered only when a resolver exists —
  // a non-adsblol deployment simply has no route data to serve.
  const routeResolver =
    options.routeResolver ??
    (routeEnricher instanceof AdsbLolRouteService ? routeEnricher : undefined);
  if (routeResolver) {
    // 120/min per IP — one backfill pass over an old Hangar is ~1/callsign.
    const routeLimiter = new RateLimiter({ capacity: 120, windowMs: 60_000 }, rlNow);
    registerRoutesRoute(app, { resolver: routeResolver, routeLimiter });
  }

  // GET /v1/metadata/{icao24} — FAA + DOC 8643 merged lookup (WP 1.4).
  //
  // The store is resolved lazily: when an override is injected (tests) we use
  // it; otherwise we build a Drizzle store over the production Postgres
  // connection. We only call `getDb()` (which requires DATABASE_URL) when the
  // route actually handles a request, NOT at build time — so a test that builds
  // the app without a metadata store (e.g. the aircraft-route suite, which has
  // no database) never touches DATABASE_URL.
  let metadataStore = options.metadataStore;
  registerMetadataRoute(app, {
    ipLimiter: metadataLimiter,
    store: {
      lookup: (icao24) => {
        metadataStore ??= new DrizzleMetadataStore(getDb());
        return metadataStore.lookup(icao24);
      },
    },
  });

  // ── Identity + catches + leaderboard (WP 1.5) ───────────────────────────────
  //
  // Stores are resolved lazily over the shared production Postgres connection
  // (same pattern as metadata): a test that builds the app without these stores
  // never touches DATABASE_URL. When overrides are injected (tests), they win.
  // Memoized lazy getters: build the Drizzle store on first use (which is the
  // only point we touch DATABASE_URL). Statement-form assignment in a block body
  // so the lazy wiring stays a statement, not an expression.
  let identityStore = options.identityStore;
  function getIdentityStore(): IdentityStore {
    if (!identityStore) identityStore = new DrizzleIdentityStore(getDb());
    return identityStore;
  }
  let catchStore = options.catchStore;
  function getCatchStore(): CatchStore {
    if (!catchStore) catchStore = new DrizzleCatchStore(getDb());
    return catchStore;
  }
  const identity: IdentityStore = {
    createDevice: (h) => getIdentityStore().createDevice(h),
    findByTokenHash: (h) => getIdentityStore().findByTokenHash(h),
    claimHandle: (id, h) => getIdentityStore().claimHandle(id, h),
    takenHandles: (hs) => getIdentityStore().takenHandles(hs),
    setPushToken: (id, t, e, n, b) => getIdentityStore().setPushToken(id, t, e, n, b),
    clearPushToken: (id) => getIdentityStore().clearPushToken(id),
  };
  const catchesStore: CatchStore = {
    resolveRarity: (icao, at) => getCatchStore().resolveRarity(icao, at),
    scoreCatch: (icao, opts) => getCatchStore().scoreCatch(icao, opts),
    isFirstOfType: (deviceId, typecode) => getCatchStore().isFirstOfType(deviceId, typecode),
    insertOrGet: (c) => getCatchStore().insertOrGet(c),
    recreditGuess: (id, uuid, g, cutover) => getCatchStore().recreditGuess(id, uuid, g, cutover),
    listCatches: (id, limit, offset) => getCatchStore().listCatches(id, limit, offset),
    deleteCatch: (id, catchUuid) => getCatchStore().deleteCatch(id, catchUuid),
    leaderboard: (n, since) => getCatchStore().leaderboard(n, since),
    myStanding: (id, since, until) => getCatchStore().myStanding(id, since, until),
    ensureWeeksDecided: (now) => getCatchStore().ensureWeeksDecided(now),
    champions: (weekStart) => getCatchStore().champions(weekStart),
    weeklyWins: (id) => getCatchStore().weeklyWins(id),
    ensureMonthsDecided: (now) => getCatchStore().ensureMonthsDecided(now),
    monthlyChampions: (monthStart) => getCatchStore().monthlyChampions(monthStart),
    monthlyWins: (id) => getCatchStore().monthlyWins(id),
    everToppedAllTime: (id) => getCatchStore().everToppedAllTime(id),
    recordAlltimeTopper: (now) => getCatchStore().recordAlltimeTopper(now),
    countCatches: () => getCatchStore().countCatches(),
  };

  // The catch-validation clock, hoisted: several routes below turn it into a
  // Date so their timestamps are deterministic under test.
  const injectedNowSeconds = options.nowSeconds;
  registerDevicesRoutes(app, {
    store: identity,
    registerLimiter,
    handleLimiter,
    bearerIpLimiter,
    pushTokenLimiter,
    // `apns_updated_at` shares the catch-validation clock so the route tests
    // can assert an exact timestamp; production passes nothing and it's wall time.
    now: injectedNowSeconds ? () => new Date(injectedNowSeconds() * 1000) : undefined,
  });
  registerHandlesRoute(app, {
    store: identity,
    suggestLimiter,
    generateCandidates: options.handleCandidateGenerator,
  });
  registerCatchesRoute(app, {
    identityStore: identity,
    catchStore: catchesStore,
    catchLimiter,
    deleteLimiter: catchDeleteLimiter,
    guessRecreditLimiter,
    listLimiter: catchesListLimiter,
    bearerIpLimiter,
    // Route-guess verification shares the /v1/routes resolver (same cache).
    routeResolver,
    notable: notableDirectory,
    // Challenge "someone passed you" pushes hang off a successful upload. A
    // hoisted function declaration, because the challenge wiring it needs is
    // built further down — it is only ever CALLED after a catch, long after
    // buildApp has returned.
    onCatchIngested: scheduleOvertaken,
    scheduleAfterReply: options.scheduleAfterReply,
    nowSeconds: options.nowSeconds,
    guessRecreditCloses: options.guessRecreditCloses,
  });
  // The leaderboard's window math shares the catch-validation clock
  // (`nowSeconds`, unix seconds) so window tests are deterministic; production
  // passes nothing and both fall back to wall time.
  const nowSeconds = injectedNowSeconds;
  registerLeaderboardRoute(app, {
    identityStore: identity,
    catchStore: catchesStore,
    now: nowSeconds ? () => new Date(nowSeconds() * 1000) : undefined,
    ipLimiter: leaderboardLimiter,
  });

  // ── Challenges v1 (spec docs/reviews/2026-09-15-challenges-v1-spec.html) ───
  // Store resolved lazily like the others; the scorer is the D18 quest seam.
  let challengeStore = options.challengeStore;
  function getChallengeStore(): ChallengeStore {
    if (!challengeStore) {
      challengeStore = new DrizzleChallengeStore(getDb(), new PrivatePointsScorer(getDb()), {
        warn: (obj, msg) => app.log.warn(obj, msg),
      });
    }
    return challengeStore;
  }
  const challengesStore: ChallengeStore = {
    create: (i, t) => getChallengeStore().create(i, t),
    findByCode: (c) => getChallengeStore().findByCode(c),
    findById: (id) => getChallengeStore().findById(id),
    participants: (id) => getChallengeStore().participants(id),
    participantCount: (id) => getChallengeStore().participantCount(id),
    isActiveParticipant: (id, d) => getChallengeStore().isActiveParticipant(id, d),
    join: (c, d, t) => getChallengeStore().join(c, d, t),
    leave: (c, d, t) => getChallengeStore().leave(c, d, t),
    cancel: (c, t) => getChallengeStore().cancel(c, t),
    standings: (c, t) => getChallengeStore().standings(c, t),
    finalizeIfDue: (c, t) => getChallengeStore().finalizeIfDue(c, t),
    listForDevice: (d, t, o) => getChallengeStore().listForDevice(d, t, o),
    catchLog: (c, d) => getChallengeStore().catchLog(c, d),
  };
  const challengesEnabled = options.challengesEnabled ?? challengesEnabledFromEnv();
  const challengesConfig = options.challengesConfig ?? challengesConfigFromEnv();
  const challengeNow = nowSeconds ? () => new Date(nowSeconds() * 1000) : () => new Date();
  const siteOrigins = options.statsAllowedOrigins ?? statsOriginsFromEnv();
  registerChallengesRoutes(app, {
    identityStore: identity,
    store: challengesStore,
    enabled: challengesEnabled,
    config: { ...challengesConfig, appStoreURL: APP_STORE_URL },
    allowedOrigins: siteOrigins,
    inviteBaseURL: INVITE_BASE_URL,
    now: challengeNow,
    bearerIpLimiter,
    createLimiter: challengeCreateLimiter,
    readLimiter: challengeReadLimiter,
    mutateLimiter: challengeMutateLimiter,
    configIpLimiter: challengeConfigIpLimiter,
  });
  registerInvitesRoutes(app, {
    identityStore: identity,
    store: challengesStore,
    enabled: challengesEnabled,
    allowedOrigins: siteOrigins,
    inviteBaseURL: INVITE_BASE_URL,
    now: challengeNow,
    inviteIpLimiter,
    mutateLimiter: challengeMutateLimiter,
    readLimiter: challengeReadLimiter,
    cacheNow: rlNow,
  });

  // ── Challenge push notifications ───────────────────────────────────────────
  //
  // The whole feature is optional in three independent ways: no APNs
  // credentials → a no-op transport (logged once at boot); CHALLENGES_ENABLED
  // off → no evaluation at all; no stored token on a device → nothing to send
  // to. None of them can fail a catch upload, which is the point.
  const apnsTransport =
    options.apnsTransport ??
    createApnsTransport({
      log: (message, detail) => app.log.info(detail ?? {}, message),
    });
  let overtakenStore = options.overtakenStore;
  function getOvertakenStore(): OvertakenStore {
    if (!overtakenStore) {
      // Its own scorer instance (they are stateless): the evaluation scores
      // inside the transaction that holds the challenge row lock, so it can't
      // borrow the challenge store's connection-bound one.
      overtakenStore = new DrizzleOvertakenStore(getDb(), new PrivatePointsScorer(getDb()));
    }
    return overtakenStore;
  }
  /**
   * Fire-and-forget the overtaken evaluation for a device that just uploaded a
   * catch. Called from `setImmediate` inside the catches route, so the reply is
   * already on the wire; `evaluateOvertaken` swallows and logs its own errors,
   * and the `.catch` here is the belt to that braces.
   */
  function scheduleOvertaken(deviceId: string): void {
    if (!challengesEnabled()) return;
    const evaluation = evaluateOvertaken(
      {
        store: getOvertakenStore(),
        transport: apnsTransport,
        log: {
          debug: (obj, msg) => app.log.debug(obj, msg),
          info: (obj, msg) => app.log.info(obj, msg),
          warn: (obj, msg) => app.log.warn(obj, msg),
        },
        now: challengeNow,
      },
      deviceId,
    );
    options.onOvertakenEvaluation?.(evaluation);
    void evaluation.catch((err) => app.log.warn({ err, deviceId }, "overtaken evaluation failed"));
  }

  // An HTTP/2 session to Apple outlives any single request, so it has to be
  // torn down with the app or vitest reports an open handle (and a production
  // shutdown would wait on it).
  if (apnsTransport instanceof Http2ApnsTransport) {
    app.addHook("onClose", async () => apnsTransport.close());
  }

  // GET /v1/stats — the marketing site's catch counter. Origin-gated + cached;
  // the rate limiters' clock doubles as the memo clock so tests can expire it.
  registerStatsRoute(app, {
    catchStore: catchesStore,
    allowedOrigins: options.statsAllowedOrigins ?? statsOriginsFromEnv(),
    now: rlNow,
  });

  // GET /v1/streak-forgiveness — the public list of forgiven streak days.
  // Rate-limited + memoised (same clock, so tests can expire the memo); the
  // store is resolved lazily like the others so DATABASE_URL is only read on
  // first use.
  let streakForgivenessStore = options.streakForgivenessStore;
  registerStreakForgivenessRoute(app, {
    store: {
      listDays: () => {
        if (!streakForgivenessStore) {
          streakForgivenessStore = new DrizzleStreakForgivenessStore(getDb());
        }
        return streakForgivenessStore.listDays();
      },
    },
    ipLimiter: streakForgivenessLimiter,
    now: rlNow,
  });

  // GET /v1/admin/registry-review — the newest stored import run, behind a
  // bearer secret. The store is resolved lazily like the others so
  // DATABASE_URL is only read on first use (and never without a valid token).
  const registryReviewToken =
    "registryReviewToken" in options
      ? options.registryReviewToken
      : process.env.REGISTRY_REVIEW_TOKEN?.trim() || undefined;
  if (registryReviewToken && registryReviewToken.length < MIN_REGISTRY_REVIEW_TOKEN_LENGTH) {
    // Said once, at start-up, and never with the value: the route itself
    // cannot tell a caller why it answers 404.
    app.log.warn(
      { length: registryReviewToken.length, minLength: MIN_REGISTRY_REVIEW_TOKEN_LENGTH },
      "REGISTRY_REVIEW_TOKEN is too short and is ignored; GET /v1/admin/registry-review answers 404",
    );
  }
  let registryReviewStore = options.registryReviewStore;
  registerRegistryReviewRoute(app, {
    store: {
      latest: () => {
        if (!registryReviewStore) {
          registryReviewStore = new DrizzleRegistryReviewStore(getDb());
        }
        return registryReviewStore.latest();
      },
    },
    token: registryReviewToken,
    ipLimiter: registryReviewLimiter,
  });

  // POST /v1/hooks/sentry — a Sentry alert webhook in, one authenticated
  // request out that starts the cloud triage run. Off (404) until all three
  // secrets are set.
  const sentryHook = options.sentryHook ?? {
    secret: process.env.SENTRY_HOOK_SECRET?.trim() || undefined,
    fireUrl: process.env.TRIAGE_FIRE_URL?.trim() || undefined,
    fireToken: process.env.TRIAGE_FIRE_TOKEN?.trim() || undefined,
  };
  // Said once, at start-up, and never with a value: the route itself cannot
  // tell a caller why it answers 404.
  const sentryHookOff = `POST ${SENTRY_HOOK_PATH} answers 404`;
  if (sentryHook.secret && sentryHook.secret.length < MIN_SENTRY_HOOK_SECRET_LENGTH) {
    app.log.warn(
      { length: sentryHook.secret.length, minLength: MIN_SENTRY_HOOK_SECRET_LENGTH },
      `SENTRY_HOOK_SECRET is too short and is ignored; ${sentryHookOff}`,
    );
  }
  if (sentryHook.fireUrl && triageFireUrl(sentryHook.fireUrl) === null) {
    app.log.warn(
      `TRIAGE_FIRE_URL is not an https://api.anthropic.com address and is ignored; ${sentryHookOff}`,
    );
  }
  const sentryHookSet = [sentryHook.secret, sentryHook.fireUrl, sentryHook.fireToken].filter(
    (value) => value !== undefined && value !== "",
  ).length;
  if (sentryHookSet === 1 || sentryHookSet === 2) {
    app.log.warn(
      { set: sentryHookSet, needed: 3 },
      `SENTRY_HOOK_SECRET, TRIAGE_FIRE_URL and TRIAGE_FIRE_TOKEN are not all set; ${sentryHookOff}`,
    );
  }
  registerSentryHookRoute(app, {
    secret: sentryHook.secret,
    fireUrl: sentryHook.fireUrl,
    fireToken: sentryHook.fireToken,
    ipLimiter: sentryHookLimiter,
    fetchFn: sentryHook.fetchFn,
    onFireSettled: sentryHook.onFireSettled,
    now: rlNow,
  });

  return app;
}

// The preview site (web/fly.preview.toml) is on the list so a staged landing
// page shows the real number — the whole point of having a preview.
const DEFAULT_STATS_ORIGINS = [
  "https://tailspot.app",
  "https://www.tailspot.app",
  "https://tailspot-www-preview.fly.dev",
];

/** The default site origins plus any from `STATS_ALLOWED_ORIGINS` (comma-separated). */
function statsOriginsFromEnv(): string[] {
  const extra = (process.env.STATS_ALLOWED_ORIGINS ?? "")
    .split(",")
    .map((s) => s.trim())
    .filter((s) => s.length > 0);
  return [...DEFAULT_STATS_ORIGINS, ...extra];
}

/** The App Store listing, as the challenges config endpoint reports it. */
const APP_STORE_URL = "https://apps.apple.com/app/apple-store/id6773470079";

/** Invite links: `${INVITE_BASE_URL}/${code}` — the universal-link path the app claims. */
const INVITE_BASE_URL =
  process.env.CHALLENGES_INVITE_BASE_URL?.replace(/\/+$/, "") || "https://tailspot.app/c";

/** Kill switch: `CHALLENGES_ENABLED=true` turns the routes on; anything else is off. */
function challengesEnabledFromEnv(): () => boolean {
  const on = process.env.CHALLENGES_ENABLED === "true";
  return () => on;
}

/** What /v1/challenges/config reports (spec §11.2). */
function challengesConfigFromEnv(): { availability: ChallengesAvailability; minBuild: number } {
  const availability: ChallengesAvailability =
    process.env.CHALLENGES_AVAILABILITY === "public" ? "public" : "testflight";
  return { availability, minBuild: envInt("CHALLENGES_MIN_BUILD") ?? 0 };
}

/** Parse an int env var, or undefined when unset/blank (lets defaults apply). */
function envInt(name: string): number | undefined {
  const raw = process.env[name];
  if (raw === undefined || raw.trim() === "") return undefined;
  const n = Number.parseInt(raw, 10);
  return Number.isFinite(n) ? n : undefined;
}

/** Parse a float env var, or undefined when unset/blank. */
function envFloat(name: string): number | undefined {
  const raw = process.env[name];
  if (raw === undefined || raw.trim() === "") return undefined;
  const n = Number.parseFloat(raw);
  return Number.isFinite(n) ? n : undefined;
}

/**
 * Race a probe against a deadline. Used by /readyz so one hung dependency
 * (a DB socket, an upstream that accepted the TCP connection and went quiet)
 * cannot drag the whole readiness answer past the uptime monitor's timeout —
 * a late answer and no answer look identical to the monitor. The timer is
 * always cleared, so a probe that settles first leaves nothing behind for
 * vitest's open-handle check, and a probe that loses the race keeps running
 * unobserved (Promise.race already subscribed to it, so a late rejection is
 * handled, not "unhandled").
 */
class ProbeTimeoutError extends Error {
  constructor(label: string, ms: number) {
    super(`${label} timed out after ${ms} ms`);
    this.name = "ProbeTimeoutError";
  }
}

function withTimeout<T>(probe: Promise<T>, ms: number, label: string): Promise<T> {
  let timer: NodeJS.Timeout | undefined;
  const deadline = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new ProbeTimeoutError(label, ms)), ms);
  });
  return Promise.race([probe, deadline]).finally(() => clearTimeout(timer));
}
