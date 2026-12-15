/**
 * Leaderboard (WP 1.5; calendar windows + weekly/monthly champions).
 *
 *   GET /v1/leaderboard?window=week|month|all&limit=50   (auth OPTIONAL)
 *     → 200 {
 *         entries:   [{ rank, handle, points, catches }…],   // in-window
 *         totalCatchers: number, // enabled, named catchers with >0 in-window points
 *         me:        { rank, points, weeklyWins, monthlyWins, everToppedAllTime } | null,
 *         window:    "week" | "month" | "all",
 *         resetsAt:  ISO-8601 of the next boundary | null (all-time),
 *         champions: [{ handle, points, weekStart }…] | null (week window only),
 *         monthlyChampions: [{ handle, points, monthStart }…] | null (month window only)
 *       }
 *     → 429 { error: "rate limited" }   // per-IP flood control (+ Retry-After)
 *
 * Windows are CALENDAR windows that turn over at midnight US Eastern time
 * (Noah 2026-12-14; midnight UTC before that): week = Monday 00:00 Eastern,
 * month = 1st 00:00 Eastern. `identity/windows.ts` has the rule and the
 * changeover. `window` absent or unrecognized →
 * "all", so pre-windows clients see the all-time board with the exact fields
 * they already parse (the new top-level fields are additive-only).
 *
 * Only devices WITH a claimed handle appear in `entries` — anonymous devices
 * accrue points invisibly (and still occupy ranks, so a handled device's rank
 * reflects its TRUE standing among everyone). `me` is present whenever a valid
 * token is sent, even if that device has no handle (so a player can see their
 * rank before choosing a public name); null otherwise. A device with ZERO
 * in-window points gets `me.rank` 0 = unranked (the old createdAt tiebreak
 * ranked it behind every device row ever registered, so a new user whose
 * first catch hadn't synced yet saw "458th"). `me.weeklyWins` /
 * `me.monthlyWins` / `me.everToppedAllTime` are LIFETIME facts (not window-scoped) and
 * ride along on every window for simplicity.
 *
 * Week window only: `me.lastWeekRank` / `me.lastWeekPoints` are the caller's
 * FINAL standing in the last closed week (rank 0 = no points that week). The
 * app's weekly recap reads them (2026-11-09); additive, other windows omit them.
 *
 * `champions` is the LAST CLOSED week's champion(s) — plural on shared crowns
 * (a points tie crowns everyone), empty when that week had zero catches (the
 * only champion-less case; there is NO winner floor), and null off the week
 * window. Champions are decided lazily on read (`ensureWeeksDecided`): the
 * first week-window request after a Monday boundary freezes the previous
 * week's crown(s), backfilling any older never-decided weeks along the way.
 *
 * Points are a SQL aggregate (sum of in-window catch points per device) — no
 * materialized rank table at this scale. Tie-break: points DESC, then
 * registration time ASC (deterministic — earlier registrants win ties).
 */

import type { FastifyInstance } from "fastify";
import { resolveDevice } from "../identity/auth.js";
import { ipKey } from "../identity/clientIp.js";
import type { RateLimiter } from "../identity/rateLimiter.js";
import type {
  CatchStore,
  ChampionEntry,
  IdentityStore,
  MonthlyChampionEntry,
} from "../identity/store.js";
import {
  monthStart,
  nextMonthStart,
  nextWeekStart,
  parseWindow,
  periodKey,
  previousMonthStart,
  previousWeekStart,
  weekStart,
} from "../identity/windows.js";

export interface LeaderboardRouteOptions {
  identityStore: IdentityStore;
  catchStore: CatchStore;
  /** Injectable clock for deterministic window tests. Defaults to wall time. */
  now?: () => Date;
  /** Per-IP flood control (429 + Retry-After). Absent → unmetered (tests). */
  ipLimiter?: RateLimiter;
}

const DEFAULT_LIMIT = 50;
const MAX_LIMIT = 200;

/** Parse the limit query param, clamped to [1, MAX_LIMIT], defaulting on absent/bad. */
function parseLimit(v: unknown): number {
  const n = typeof v === "string" ? Number.parseInt(v, 10) : typeof v === "number" ? v : Number.NaN;
  if (!Number.isFinite(n) || n < 1) return DEFAULT_LIMIT;
  return Math.min(Math.floor(n), MAX_LIMIT);
}

export function registerLeaderboardRoute(
  app: FastifyInstance,
  opts: LeaderboardRouteOptions,
): void {
  const { identityStore, catchStore } = opts;
  const clock = opts.now ?? (() => new Date());

  app.get("/v1/leaderboard", async (request, reply) => {
    // Meter before any DB work: an all-time read is several full-table
    // aggregations, and this route is unauthenticated.
    const rl = opts.ipLimiter?.take(ipKey(request));
    if (rl && !rl.allowed) {
      reply.header("Retry-After", String(rl.retryAfterSeconds));
      return reply.code(429).send({ error: "rate limited" });
    }
    const q = request.query as Record<string, unknown>;
    const limit = parseLimit(q.limit);
    const window = parseWindow(q.window);
    const now = clock();

    // Window scoping: `since` bounds the point sums/ranks; `resetsAt` tells
    // the client when this board rolls over (null = never, the all-time board).
    let since: Date | undefined;
    let resetsAt: string | null = null;
    let champions: ChampionEntry[] | null = null;
    let monthlyChampions: MonthlyChampionEntry[] | null = null;

    // Monthly crowns also feed Profile, which requests the all-time standing.
    // Decide them on every leaderboard read so opening Profile after a month
    // boundary is sufficient to reveal the new badge. The steady-state cost is
    // one indexed point read.
    await catchStore.ensureMonthsDecided(now);

    if (window === "week") {
      since = weekStart(now);
      resetsAt = nextWeekStart(now).toISOString();
      // Decide-on-read: freeze any closed-but-undecided weeks, then serve the
      // last closed week's champion(s).
      await catchStore.ensureWeeksDecided(now);
      champions = await catchStore.champions(periodKey(previousWeekStart(now)));
    } else if (window === "month") {
      since = monthStart(now);
      resetsAt = nextMonthStart(now).toISOString();
      monthlyChampions = await catchStore.monthlyChampions(periodKey(previousMonthStart(now)));
    }

    const { entries, totalCatchers } = await catchStore.leaderboard(limit, since);

    // Serving the all-time board just computed the all-time #1 — observe it
    // into the topper ledger (first sighting wins) before `me` reads the flag,
    // so a player who IS #1 sees `everToppedAllTime: true` on this very
    // response.
    if (window === "all") {
      await catchStore.recordAlltimeTopper(now);
    }

    // `me` is best-effort: a valid token → the caller's standing; no/invalid
    // token → null. Auth is OPTIONAL here, so a missing token is not an error.
    const device = await resolveDevice(identityStore, request.headers.authorization);
    let me: {
      rank: number;
      points: number;
      weeklyWins: number;
      monthlyWins: number;
      everToppedAllTime: boolean;
      lastWeekRank?: number;
      lastWeekPoints?: number;
    } | null = null;
    if (device) {
      const standing = await catchStore.myStanding(device.id, since);
      if (standing) {
        // Independent point reads — issued together, not serially.
        const [weeklyWins, monthlyWins, everToppedAllTime, lastWeek] = await Promise.all([
          catchStore.weeklyWins(device.id),
          catchStore.monthlyWins(device.id),
          catchStore.everToppedAllTime(device.id),
          window === "week" && since
            ? catchStore.myStanding(device.id, previousWeekStart(now), since)
            : Promise.resolve(null),
        ]);
        me = {
          rank: standing.rank,
          points: standing.points,
          weeklyWins,
          monthlyWins,
          everToppedAllTime,
          ...(lastWeek ? { lastWeekRank: lastWeek.rank, lastWeekPoints: lastWeek.points } : {}),
        };
      }
    }

    return reply.code(200).send({
      entries,
      totalCatchers,
      me,
      window,
      resetsAt,
      champions,
      monthlyChampions,
    });
  });
}
