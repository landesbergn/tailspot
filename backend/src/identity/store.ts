/**
 * The identity store seam (WP 1.5).
 *
 * Mirrors the metadata store pattern: the routes depend only on these
 * interfaces, never on Drizzle directly, so storage is swappable and tests can
 * inject a PGlite-backed implementation. Production injects the Drizzle stores
 * built over the Postgres connection.
 *
 * Two stores live here because identity and catches are distinct concerns that
 * happen to share a database: `IdentityStore` owns devices + handles;
 * `CatchStore` owns catch ingestion + the leaderboard aggregate + the
 * typecode→rarity resolution catches need.
 *
 * **Transient-connection retry.** Every *idempotent* DB op below is wrapped in
 * `withDbRetry` (same policy as `DrizzleMetadataStore`), so a pooled connection
 * dropped mid-query — a Fly `.flycast` recycle, a brief DB restart — self-heals
 * on a fresh connection instead of 500ing (Sentry BROKEN-DARKNESS-5055-7 hit the
 * leaderboard reads, which had no retry). Only reads and ON CONFLICT DO NOTHING
 * writes are wrapped; the two non-idempotent writes — `createDevice`'s plain
 * INSERT and `claimHandle`'s UPDATE — are NOT, because a retried lost-ack could
 * double-apply. Retry can't paper over a multi-second outage (that's a DB-
 * capacity problem); it covers the sub-second blip.
 */

import { and, desc, eq, gte, inArray, isNotNull, isNull, lt, ne, sql } from "drizzle-orm";
import { clampToFloor } from "../catches/caughtAtBounds.js";
import { isLegendaryAirframe, isLegendaryCallsign } from "../catches/legendaryAirframes.js";
import {
  CURRENT_SCORING_VERSION,
  type GuessKind,
  firstOfTypeBonus,
  guessBonus,
  isGuessKind,
  multiCatchBonus,
  notableBonus,
  pointsForRarity,
} from "../catches/points.js";
import type { Database } from "../db/client.js";
import { isUniqueViolation } from "../db/errors.js";
import { withDbRetry } from "../db/retry.js";
import {
  alltimeToppers,
  catches,
  devices,
  monthlyChampions,
  registry,
  typecodes,
  weeklyChampions,
} from "../db/schema.js";
import { type Notable, isNotableKind, makeNotable } from "../notable/mapping.js";
import { entryAt } from "../registry/entries.js";
import {
  monthStart,
  nextMonthStart,
  nextWeekStart,
  periodKey,
  previousMonthStart,
  previousWeekStart,
  weekStart,
} from "./windows.js";

// ── Identity (devices + handles) ─────────────────────────────────────────────

/** A device as the auth/handle layer needs it. */
export interface DeviceIdentity {
  id: string;
  handle: string | null;
}

/** The outcome of a handle-claim attempt. */
export type HandleClaimResult = { ok: true; handle: string } | { ok: false; reason: "taken" };

export interface IdentityStore {
  /** Insert a new device with the given token hash; returns its generated id. */
  createDevice(tokenHash: string): Promise<{ id: string }>;
  /**
   * Find a device by its token hash (the auth point-lookup). Null if none —
   * and also null for a device an operator has DISABLED (`devices.disabled_at`
   * non-null), which is what makes the kill switch bite: callers can't tell a
   * revoked token from a bogus one, so a disabled device gets 401 on every
   * bearer route and "no me" on the leaderboard.
   */
  findByTokenHash(tokenHash: string): Promise<DeviceIdentity | null>;
  /**
   * Claim/replace `deviceId`'s handle. Case-insensitive uniqueness: returns
   * { ok:false, reason:"taken" } if another device holds the lowercased handle.
   * Re-claiming the same handle the device already holds succeeds (idempotent).
   */
  claimHandle(deviceId: string, handle: string): Promise<HandleClaimResult>;
  /**
   * Of the given handles, return the set of LOWERCASED handles already held by
   * some device (compared case-insensitively). Drives onboarding suggestion
   * filtering — the route offers only candidates NOT in this set. Empty input →
   * empty set (no query). A returned name is free at query time only; the claim
   * itself still races the 409 path, so this is freshness, not a reservation.
   */
  takenHandles(handles: string[]): Promise<Set<string>>;
  /**
   * Store this device's APNs token, replacing whatever it had.
   *
   * A token belongs to exactly ONE install, so registering it here CLEARS it
   * from any other device row that holds it. That case is real: restoring a
   * phone from a backup, or reinstalling and registering a fresh anonymous
   * device, can hand the same APNs token to a second `devices` row — and if
   * both kept it, one physical phone would receive another identity's
   * notifications. Last writer wins, which is also the truth (APNs gave the
   * token to whoever asked most recently).
   *
   * `build` is the registering app's build number (Int CFBundleVersion), or
   * null/omitted when the client didn't say. It is stored as `app_build` and
   * REPLACES the previous value, null included: a stale build left behind by an
   * older registration could let a gated broadcast reach a client that no
   * longer qualifies.
   */
  setPushToken(
    deviceId: string,
    token: string,
    environment: PushEnvironment,
    now: Date,
    build?: number | null,
  ): Promise<SetPushTokenResult>;
  /** Forget this device's push token (the client's opt-out / sign-off path). */
  clearPushToken(deviceId: string): Promise<void>;
}

/** Which APNs host a stored token is valid against. Mirrors push/apns.ts. */
export type PushEnvironment = "sandbox" | "production";

/**
 * The ONE way to strip a push token from a device row. Every path that gives a
 * token up — eviction when it moves to another install, the client's explicit
 * DELETE, and the sender's dead-token cleanup — uses this, so a row can never
 * end up half-cleared (no token but a stale `apns_environment`, or a
 * `apns_updated_at` or `app_build` that outlives the token it described).
 */
export const CLEARED_PUSH_TOKEN = {
  apnsToken: null,
  apnsEnvironment: null,
  apnsUpdatedAt: null,
  appBuild: null,
} as const;

/** What `setPushToken` did, so the route can report a token that MOVED. */
export interface SetPushTokenResult {
  /**
   * Device ids the token was taken away from. Normally empty. A non-empty list
   * is worth a look: the honest cause is a restore or reinstall, but it is also
   * what a replayed/leaked bearer token would look like — registration proves
   * possession of the bearer token and nothing more, so this is the only signal
   * we get. Never log the token itself.
   */
  movedFrom: string[];
}

export class DrizzleIdentityStore implements IdentityStore {
  constructor(private readonly db: Database) {}

  async createDevice(tokenHash: string): Promise<{ id: string }> {
    // NOT wrapped in withDbRetry: a plain INSERT is non-idempotent — a retry
    // after a lost ack could mint two devices for one token.
    const rows = await this.db.insert(devices).values({ tokenHash }).returning({ id: devices.id });
    return { id: rows[0].id };
  }

  async findByTokenHash(tokenHash: string): Promise<DeviceIdentity | null> {
    const rows = await withDbRetry(() =>
      this.db
        .select({ id: devices.id, handle: devices.handle })
        .from(devices)
        // The revocation lever (see `devices.disabled_at` in schema.ts). A
        // disabled device's token resolves to NOTHING rather than to a device
        // with a flag the routes might forget to check — one WHERE here turns
        // off every authenticated surface at once, present and future. The row
        // and all of its catches stay in the DB; only the credential stops
        // working, and clearing `disabled_at` turns it back on.
        .where(and(eq(devices.tokenHash, tokenHash), isNull(devices.disabledAt)))
        .limit(1),
    );
    return rows[0] ?? null;
  }

  async claimHandle(deviceId: string, handle: string): Promise<HandleClaimResult> {
    const lower = handle.toLowerCase();
    // The conflict check is an idempotent read → retryable.
    const conflict = await withDbRetry(() =>
      this.db
        .select({ id: devices.id })
        .from(devices)
        // Is the lowercased handle held by a DIFFERENT device? (Re-claiming your
        // own handle, even with different casing, is allowed.)
        .where(and(eq(sql`lower(${devices.handle})`, lower), sql`${devices.id} <> ${deviceId}`))
        .limit(1),
    );
    if (conflict.length > 0) {
      return { ok: false, reason: "taken" };
    }
    // The UPDATE is deliberately NOT retried here — a dropped connection would
    // reopen the taken-check race. Two devices racing for the same handle both
    // pass the read above; the lower(handle) unique index rejects the loser,
    // which is the same answer as the check — "taken", not a 500.
    try {
      await this.db.update(devices).set({ handle }).where(eq(devices.id, deviceId));
    } catch (err) {
      if (isUniqueViolation(err)) return { ok: false, reason: "taken" };
      throw err;
    }
    return { ok: true, handle };
  }

  async setPushToken(
    deviceId: string,
    token: string,
    environment: PushEnvironment,
    now: Date,
    build: number | null = null,
  ): Promise<SetPushTokenResult> {
    // Both writes in ONE transaction: between the clear and the set, a token
    // must never be on zero rows (a lost notification) or on two (a leak to
    // another identity).
    return this.db.transaction(async (tx) => {
      const moved = await tx
        .update(devices)
        .set(CLEARED_PUSH_TOKEN)
        .where(and(eq(devices.apnsToken, token), ne(devices.id, deviceId)))
        .returning({ id: devices.id });
      await tx
        .update(devices)
        .set({
          apnsToken: token,
          apnsEnvironment: environment,
          apnsUpdatedAt: now,
          appBuild: build,
        })
        .where(eq(devices.id, deviceId));
      return { movedFrom: moved.map((m) => m.id) };
    });
  }

  async clearPushToken(deviceId: string): Promise<void> {
    await this.db.update(devices).set(CLEARED_PUSH_TOKEN).where(eq(devices.id, deviceId));
  }

  async takenHandles(handles: string[]): Promise<Set<string>> {
    if (handles.length === 0) return new Set();
    const lowers = [...new Set(handles.map((h) => h.toLowerCase()))];
    const rows = await withDbRetry(() =>
      this.db
        .select({ handle: devices.handle })
        .from(devices)
        .where(and(isNotNull(devices.handle), inArray(sql`lower(${devices.handle})`, lowers))),
    );
    return new Set(rows.map((r) => (r.handle as string).toLowerCase()));
  }
}

// ── Catches + leaderboard ────────────────────────────────────────────────────

/** What a catch needs from the metadata layer to score itself. */
export interface RarityResolution {
  typecode: string | null;
  rarity: string | null;
}

/**
 * A server-verified guess VERDICT, handed to the scorer the same way
 * `firstOfType` is: the caller (upload path or re-score) establishes it, the
 * scorer only turns it into points. `correct` is the server's own verification
 * — the wire never carries a client verdict.
 */
export interface GuessVerdict {
  kind: GuessKind;
  correct: boolean;
}

/**
 * A fully-scored catch: resolved airframe identity, its rarity tier, the awarded
 * points, and the scoring regime that produced them. The output of the ONE
 * canonical scorer (`CatchStore.scoreCatch`) — the upload path and the re-score
 * job both consume this, so they can never drift.
 */
export interface ScoredCatch {
  typecode: string | null;
  rarity: string | null;
  points: number;
  scoringVersion: number;
  /**
   * Whether the first-of-type bonus is baked into `points` (echoes the flag
   * handed to the scorer). Persisted on the row and surfaced in the catch
   * response so the iOS client can show the bonus.
   */
  firstOfType: boolean;
  /**
   * The press size the multi-catch bonus in `points` was computed for (echoes
   * the value handed to the scorer; 1 = a lone catch, no bonus).
   */
  pressSize: number;
  /**
   * Whether a correct-guess bonus is baked into `points` (echoes the verdict
   * handed to the scorer; false when no guess was made). Persisted on the row
   * and surfaced in the catch response.
   */
  guessCorrect: boolean;
  /**
   * Whether the notable-plane bonus is baked into `points` (echoes the flag
   * handed to the scorer).
   */
  notable: boolean;
}

/**
 * The one-time guess re-credit (POST /v1/catches/:catchUuid/guess). From 1.1.0
 * through 1.2.2 the app uploaded each catch BEFORE its bonus-round guess
 * resolved, and a replayed POST keeps the original row, so the server never
 * saw those guesses. The phone still has each guess frozen at answer time; the
 * 1.2.3+ client sends them once through this path.
 */
export interface GuessRecredit {
  kind: GuessKind;
  /** Normalized (trimmed, uppercased) guess value, as on the upload path. */
  value: string;
  /** The phone's own verdict, frozen at answer time. Trusted for ROUTE guesses
   *  only (see `recreditGuess`); TYPE guesses are re-verified on the server. */
  localCorrect: boolean;
}

/** What `recreditGuess` did. `state` is the row as stored AFTER the call. */
export type GuessRecreditResult =
  | { status: "not_found" }
  | { status: "after_cutover" }
  | { status: "applied" | "already_has_guess"; state: GuessRecreditState };

export interface GuessRecreditState {
  points: number;
  guessKind: string | null;
  guessCorrect: boolean;
}

/** The fields the route hands the store to persist a new catch. */
export interface NewCatch {
  catchUuid: string;
  deviceId: string;
  icao24: string;
  callsign: string | null;
  typecode: string | null;
  rarity: string | null;
  points: number;
  /** The scoring regime that produced points/rarity (CURRENT_SCORING_VERSION at upload). */
  scoringVersion: number;
  /** Whether this is the device's first-ever catch of its typecode (drives the +50% bonus). */
  firstOfType: boolean;
  /** Bonus-round guess, frozen at upload: what was asked, what the user said,
   *  and the SERVER's verdict (see the schema column comments). Null/false when
   *  no guess was made. */
  guessKind: GuessKind | null;
  guessValue: string | null;
  guessCorrect: boolean;
  caughtAt: Date;
  observerLat: number;
  observerLon: number;
  headingDeg: number | null;
  elevationDeg: number | null;
  headingAccuracyDeg: number | null;
  /** Aircraft position is nullable — a backfilled pre-WP-1.7 catch sends none. */
  aircraftLat: number | null;
  aircraftLon: number | null;
  aircraftAltitudeMeters: number | null;
  aircraftPositionTimestamp: Date | null;
  validation: unknown;
  /**
   * The notable decision to FREEZE on the row: the directory's entry when the
   * app claimed this catch as notable and the directory confirmed it, null
   * otherwise (and when omitted). Must agree with the `notable` flag `points`
   * was scored with.
   */
  notable?: Notable | null;
}

/** What the route echoes back after a catch is stored (or replayed). */
export interface StoredCatchResult {
  catchId: string;
  points: number;
  rarity: string | null;
  typecode: string | null;
  /** Whether the first-of-type bonus was awarded (read back on a replay too). */
  firstOfType: boolean;
  /** Whether a correct-guess bonus was awarded (read back on a replay too). */
  guessCorrect: boolean;
  /** Distinct airframes in this catch's shutter press AS OF this call (1 = a
   *  lone catch). The first row of a press to arrive reports 1; its points and
   *  press size are raised when its siblings land. */
  pressSize: number;
  /** What the row stores about notability (read back on a replay too). */
  notable: Notable | null;
}

/**
 * One catch as GET /v1/catches serves it — the fields a reinstalled client
 * needs to reconstruct a Hangar row. Everything comes from what the server
 * actually stores: the catch row itself plus two cheap joins (registration
 * from `registry` by icao24; clean manufacturer/model names from `typecodes`
 * by the row's frozen typecode). No photo — photos are never uploaded, so
 * they are unrecoverable by design.
 */
export interface RestorableCatch {
  /** The client-generated idempotency uuid — doubles as the RESTORE key
   *  (a re-run skips uuids already present locally). */
  catchUuid: string;
  icao24: string;
  callsign: string | null;
  typecode: string | null;
  rarity: string | null;
  points: number;
  firstOfType: boolean;
  guessKind: string | null;
  guessValue: string | null;
  guessCorrect: boolean;
  /** Unix seconds (matching the POST wire format). */
  caughtAt: number;
  observerLat: number;
  observerLon: number;
  /** Null for nearly every row — the iOS uploader sends `aircraft: null`. */
  aircraftAltitudeMeters: number | null;
  /** The registration of the registry entry that covered the catch's
   *  `caughtAt` (a `registry_history` row, else the current `registry` row);
   *  null for unregistered airframes. */
  registration: string | null;
  /** Joined from `typecodes` by the row's typecode (clean DOC 8643 names). */
  manufacturer: string | null;
  model: string | null;
  /** What the row stores about notability; null for an ordinary catch and
   *  for every catch made before notable planes shipped. */
  notable: Notable | null;
  /** The stored `press_size` (distinct airframes in this catch's shutter
   *  press; 1 = a lone catch), the same value the upload reply reports, so
   *  the app can show the multi-catch bonus `points` already includes.
   *  Additive: older clients ignore it. */
  pressSize: number;
}

/**
 * The wire `notable` object for a row's stored `notable_kind`/`notable_name`.
 * Null when the row is not notable (or stores a kind this build no longer
 * knows, which keeps its bonus but shows no label).
 */
export function storedNotable(kind: string | null, name: string | null): Notable | null {
  return isNotableKind(kind) ? makeNotable(kind, name ?? undefined) : null;
}

/** One page of a device's catches, for the restore endpoint. */
export interface CatchPage {
  /** TOTAL catches this device holds (not the page size) — lets the client
   *  size the restore prompt ("we found N catches") and page to completion. */
  total: number;
  catches: RestorableCatch[];
}

/** One leaderboard row. */
export interface LeaderboardEntry {
  rank: number;
  handle: string;
  points: number;
  catches: number;
}

/** A public leaderboard page and its qualifying count before the limit. */
export interface LeaderboardPage {
  entries: LeaderboardEntry[];
  totalCatchers: number;
}

/**
 * The caller's own standing (present whenever a valid token is sent).
 * `rank` 0 = unranked (zero in-window points) — clients render it as "no
 * rank yet". The wire stays a plain number because shipped clients decode
 * `rank` as a non-optional Int (null/absent would fail their whole
 * leaderboard decode).
 */
export interface MyStanding {
  rank: number;
  points: number;
}

/**
 * One champion of a closed week, as the leaderboard response serves it.
 * `handle` is null for an anonymous champion (a handle-less device CAN win —
 * it occupies a real rank; the client renders "anonymous spotter").
 * `weekStart` is the won week's Monday as "YYYY-MM-DD".
 */
export interface ChampionEntry {
  handle: string | null;
  points: number;
  weekStart: string;
}

/** One champion of a closed calendar month. */
export interface MonthlyChampionEntry {
  handle: string | null;
  points: number;
  monthStart: string;
}

export interface CatchStore {
  /**
   * Resolve typecode + rarity for an icao24 from the metadata tables. Returns
   * { typecode:null, rarity:null } when unknown — the catch is still accepted
   * and scored at the common floor.
   *
   * `at` (scoring v15) is the catch's own moment: the registry ENTRY that
   * covered it is used (an ended entry in `registry_history` whose period
   * holds `at`, else the current `registry` row; see src/registry/entries.ts).
   * Omitted = now = the current row. Pass a catch's `caughtAt` whenever the
   * answer is "the type of THIS catch", so a hex that later moved to another
   * aircraft never re-types the catches made before the move.
   */
  resolveRarity(icao24: string, at?: Date): Promise<RarityResolution>;
  /**
   * The single canonical scorer: resolve an icao24's airframe and award points
   * under the CURRENT scoring regime. Both the catch-upload path AND the
   * re-score job call THIS (never `resolveRarity` + `pointsForRarity` inline),
   * so scoring lives in exactly one place and a re-score reproduces an upload's
   * result identically.
   *
   * `firstOfType` is supplied by the caller — the scorer NEVER queries history
   * itself. When true, the +50%-of-base first-of-type bonus is added on top of
   * the resolved base. Upload computes the flag with `isFirstOfType`; re-score
   * reads the frozen flag off the row.
   *
   * `guess` follows the same pattern: the caller supplies the server-verified
   * VERDICT (upload verifies the wire's guess value against registry/route
   * truth; re-score reads the frozen `guess_kind`/`guess_correct` off the row),
   * and a correct guess adds `guessBonus(base, kind, caughtAt)` on top.
   *
   * `caughtAt` is the catch's own moment (wire `caughtAt` on upload, the
   * stored column on re-score) — it picks the guess-bonus ERA (the 2026-08-13
   * route re-balance applies going forward only) and, since scoring v15, the
   * registry entry the airframe resolves through (`resolveRarity(icao24,
   * caughtAt)`). Omitting it means "now", which is only right for a catch
   * being made right now.
   *
   * `pressSize` is the row's stored `press_size` (how many distinct airframes
   * the device caught in the same shutter press); 2 or more adds
   * `multiCatchBonus(base, pressSize)`. Omitted means 1, a lone catch.
   *
   * `notable` follows the same pattern (scoring v11): the caller supplies the
   * flag and `notableBonus(base)` is added when it is true. Upload sets it
   * when the app claimed the catch as notable and the directory confirmed it;
   * everything else reads the frozen `notable_kind` off the row. The scorer
   * never asks the directory, so past catches and later list changes cannot
   * move anyone's points.
   *
   * `callsign` is the catch's own callsign (wire value on upload, the stored
   * column everywhere else). A Legendary callsign (`isLegendaryCallsign`, Air
   * Force One and Two; scoring v14) makes the catch Legendary whatever the
   * airframe's tier; the typecode is untouched. Omitted or null means no
   * callsign rule applies.
   */
  scoreCatch(
    icao24: string,
    opts?: {
      firstOfType?: boolean;
      guess?: GuessVerdict;
      caughtAt?: Date;
      pressSize?: number;
      notable?: boolean;
      callsign?: string | null;
    },
  ): Promise<ScoredCatch>;
  /**
   * Whether `deviceId` has NO existing catch of `typecode` — i.e. a new catch of
   * it would be the device's first-of-type. A null typecode (unresolved
   * airframe) is never first-of-type and returns false without a query. This is
   * the un-spoofable server-side determination the upload path feeds into
   * `scoreCatch`; it is NOT used by re-score (which reads the stored flag).
   */
  isFirstOfType(deviceId: string, typecode: string | null): Promise<boolean>;
  /**
   * Insert a catch, or — if THIS DEVICE already ingested `catchUuid` — return
   * the ORIGINAL stored result (idempotent replay). The boolean says which
   * happened. Idempotency is scoped per device: another device submitting the
   * same uuid is a normal, independent insert (security-review fix).
   */
  insertOrGet(c: NewCatch): Promise<{ result: StoredCatchResult; duplicate: boolean }>;
  /**
   * Attach a late bonus-round guess to `deviceId`'s own catch `catchUuid` and
   * re-score it with the canonical scorer. Applies ONLY when the stored row has
   * no guess yet (`guess_kind IS NULL`) and was inserted before `cutover`;
   * otherwise it changes nothing. Idempotent: a second call reports
   * `already_has_guess` with the current state. Another device's catch is
   * `not_found`. Crowns already decided stay frozen (nothing here touches the
   * champion tables).
   */
  recreditGuess(
    deviceId: string,
    catchUuid: string,
    guess: GuessRecredit,
    cutover: Date,
  ): Promise<GuessRecreditResult>;
  /**
   * One page of `deviceId`'s catches (oldest first, deterministic order:
   * caughtAt ASC then id ASC), with the airframe joins the client needs to
   * rebuild Hangar rows. `total` is the device's FULL catch count regardless
   * of the page bounds. Powers GET /v1/catches (Hangar restore, issue #58).
   */
  listCatches(deviceId: string, limit: number, offset: number): Promise<CatchPage>;
  /**
   * Delete `deviceId`'s catch `catchUuid` — the user deleted it in the Hangar,
   * so it must stop counting everywhere: leaderboard points, live challenge
   * scores, and Hangar restore all read this table. Scoped to the device
   * (another device's row with the same uuid is untouched). Returns whether a
   * row was removed. Frozen results (weekly/monthly crowns already decided,
   * finished challenges' frozen standings) are NOT recomputed.
   */
  deleteCatch(deviceId: string, catchUuid: string): Promise<boolean>;
  /**
   * Top-N enabled devices WITH a handle AND positive IN-WINDOW points, by total
   * in-window points. `since` scopes the window: only catches with
   * `caughtAt >= since` count (omit for the all-time board — the pre-windows
   * behavior, unchanged).
   */
  leaderboard(limit: number, since?: Date): Promise<LeaderboardPage>;
  /**
   * The given device's rank + total points — computed over ALL devices
   * (handle-less devices accrue points and occupy ranks invisibly). `since`
   * scopes both my points AND everyone's, so the rank is the in-window rank.
   * `until` (exclusive) closes the window, for a past week's final standing.
   * Null only for an unknown device id.
   */
  myStanding(deviceId: string, since?: Date, until?: Date): Promise<MyStanding | null>;
  /**
   * DECIDE-ON-READ: make sure every closed week (boundaries: `windows.ts`)
   * since the earliest catch has its champion(s) frozen in `weekly_champions`.
   * Called on every `window=week` request; the fast path (most recent closed
   * week already decided) is a single point-read. When it does decide, ties
   * share the crown (one row per tied device), a zero-catch week gets no rows,
   * and each week's insert is one atomic INSERT…SELECT with ON CONFLICT DO
   * NOTHING — concurrent requests double-deciding is harmless. Also records
   * the current all-time #1 into the topper ledger (a decide is a natural
   * observation point). Returns how many weeks were decided (0 on the fast
   * path; >1 only on the first request after a backfill-worthy gap).
   */
  ensureWeeksDecided(now: Date): Promise<number>;
  /** The champion(s) of the week starting `weekStart` ("YYYY-MM-DD"). Empty if none. */
  champions(weekStart: string): Promise<ChampionEntry[]>;
  /** Total weekly crowns this device has ever won (all weeks, shared crowns count). */
  weeklyWins(deviceId: string): Promise<number>;
  /** Freeze every closed calendar month's champion(s), backfilling history. */
  ensureMonthsDecided(now: Date): Promise<number>;
  /** The champion(s) of the month starting `monthStart` ("YYYY-MM-DD"). */
  monthlyChampions(monthStart: string): Promise<MonthlyChampionEntry[]>;
  /** Total monthly crowns this device has ever won (shared crowns count). */
  monthlyWins(deviceId: string): Promise<number>;
  /** Whether this device has EVER held all-time #1 (per the topper ledger). */
  everToppedAllTime(deviceId: string): Promise<boolean>;
  /**
   * Observe the CURRENT all-time #1 and upsert it into the topper ledger
   * (first observation wins; ON CONFLICT DO NOTHING). Called by every
   * `window=all` leaderboard request and by the week-decide pass. No-op while
   * no device has a catch.
   */
  recordAlltimeTopper(now: Date): Promise<void>;
  /**
   * The public "planes caught" total for the marketing site (GET /v1/stats):
   * catch cards, all devices. A card is one plane in one Hangar on one day,
   * so the same plane caught again on a later day counts again, and two
   * catches of it on one day count once. This is NOT the leaderboard's rule
   * (distinct planes per device). Discards after the reveal never reach the
   * server (there is no delete route), so this is kept catches only.
   */
  countCatches(): Promise<number>;
}

/** Options of the canonical scorer (`CatchStore.scoreCatch`). */
export interface ScoreOptions {
  firstOfType?: boolean;
  guess?: GuessVerdict;
  caughtAt?: Date;
  pressSize?: number;
  notable?: boolean;
  callsign?: string | null;
}

/**
 * The last step of `resolveRarity`, over values already read: the entry's
 * typecode and that typecode's DOC 8643 rarity (null when the typecode is not
 * in `typecodes`). Shared with the re-score's bulk resolver so both end the
 * same way.
 */
export function finishResolution(
  icao24: string,
  typecode: string | null,
  typeRarity: string | null,
): RarityResolution {
  // A few individual airframes are Legendary whatever their type (Air Force
  // One is an Epic 747-8 by typecode), and even when the registry has no
  // typecode for them.
  if (isLegendaryAirframe(icao24)) return { typecode, rarity: "legendary" };
  if (!typecode) return { typecode: null, rarity: null };
  return { typecode, rarity: typeRarity };
}

/**
 * The canonical scorer's arithmetic, over a resolution already made. Pure.
 * `scoreCatch` is `resolveRarity` then this; the re-score resolves in bulk and
 * calls this directly.
 */
export function scoreResolved(resolved: RarityResolution, opts: ScoreOptions = {}): ScoredCatch {
  const typecode = resolved.typecode;
  // Air Force Two is a callsign, not an airframe: the catch's own callsign
  // can lift it to Legendary whatever the plane's tier.
  const rarity = isLegendaryCallsign(opts.callsign) ? "legendary" : resolved.rarity;
  const firstOfType = opts.firstOfType ?? false;
  const guessCorrect = opts.guess?.correct ?? false;
  const pressSize = Math.max(1, opts.pressSize ?? 1);
  const base = pointsForRarity(rarity);
  const notable = opts.notable ?? false;
  const points =
    base +
    (firstOfType ? firstOfTypeBonus(base) : 0) +
    (opts.guess?.correct ? guessBonus(base, opts.guess.kind, opts.caughtAt ?? new Date()) : 0) +
    multiCatchBonus(base, pressSize) +
    (notable ? notableBonus(base) : 0);
  return {
    typecode,
    rarity,
    points,
    scoringVersion: CURRENT_SCORING_VERSION,
    firstOfType,
    pressSize,
    guessCorrect,
    notable,
  };
}

export class DrizzleCatchStore implements CatchStore {
  constructor(private readonly db: Database) {}

  async countCatches(): Promise<number> {
    const rows = await withDbRetry(() =>
      // One per catch card: device + plane + day. The server stores no local
      // day, so the day is the observer's solar day, `caught_at` shifted by
      // an hour per 15 degrees of longitude. A plain UTC date would cut the
      // day at 4 pm in California, in the middle of an afternoon's spotting.
      this.db
        .select({
          n: sql<number>`count(distinct (
            ${catches.deviceId},
            ${catches.icao24},
            ((${catches.caughtAt} at time zone 'UTC')
              + ${catches.observerLon} / 15.0 * interval '1 hour')::date
          ))::int`,
        })
        .from(catches),
    );
    return Number(rows[0]?.n ?? 0);
  }

  async resolveRarity(icao24: string, at?: Date): Promise<RarityResolution> {
    // Same chain as the metadata store: registry entry → typecode → DOC 8643
    // rarity, in ONE round trip. The entry is the one that covered `at`
    // (scoring v15): an ended entry in `registry_history` whose period holds
    // `at`, else the current `registry` row. Without `at` it is the current
    // row. Almost every hex has no history, so the history branch of the
    // union is an index probe that finds nothing.
    const entry = entryAt(this.db, icao24, at);
    const rows = await withDbRetry(() =>
      this.db
        .select({ typecode: entry.typecode, rarity: typecodes.rarity })
        .from(entry)
        .leftJoin(typecodes, eq(typecodes.typecode, entry.typecode))
        .orderBy(entry.prio, entry.validTo)
        .limit(1),
    );
    return finishResolution(icao24, rows[0]?.typecode ?? null, rows[0]?.rarity ?? null);
  }

  async scoreCatch(
    icao24: string,
    opts: {
      firstOfType?: boolean;
      guess?: GuessVerdict;
      caughtAt?: Date;
      pressSize?: number;
      notable?: boolean;
      callsign?: string | null;
    } = {},
  ): Promise<ScoredCatch> {
    return scoreResolved(await this.resolveRarity(icao24, opts.caughtAt), opts);
  }

  async isFirstOfType(deviceId: string, typecode: string | null): Promise<boolean> {
    // An unresolved airframe has no type identity — it can't be "first of type".
    if (typecode === null) return false;
    const existing = await withDbRetry(() =>
      this.db
        .select({ id: catches.id })
        .from(catches)
        .where(and(eq(catches.deviceId, deviceId), eq(catches.typecode, typecode)))
        .limit(1),
    );
    return existing.length === 0;
  }

  async insertOrGet(c: NewCatch): Promise<{ result: StoredCatchResult; duplicate: boolean }> {
    // Idempotency: the catch_uuid unique constraint makes ON CONFLICT DO NOTHING
    // a no-op for a replay; an empty `returning` then signals "already existed",
    // and we read the original row back. This is a single round-trip on the
    // happy path and one extra SELECT only on a replay. The ON CONFLICT DO
    // NOTHING makes the insert idempotent, so a dropped-connection retry is safe.
    const inserted = await withDbRetry(() =>
      this.db
        .insert(catches)
        .values({
          catchUuid: c.catchUuid,
          deviceId: c.deviceId,
          icao24: c.icao24,
          callsign: c.callsign,
          typecode: c.typecode,
          rarity: c.rarity,
          points: c.points,
          scoringVersion: c.scoringVersion,
          firstOfType: c.firstOfType,
          guessKind: c.guessKind,
          guessValue: c.guessValue,
          guessCorrect: c.guessCorrect,
          notableKind: c.notable?.kind ?? null,
          notableName: c.notable?.name ?? null,
          caughtAt: c.caughtAt,
          observerLat: c.observerLat,
          observerLon: c.observerLon,
          headingDeg: c.headingDeg,
          elevationDeg: c.elevationDeg,
          headingAccuracyDeg: c.headingAccuracyDeg,
          aircraftLat: c.aircraftLat,
          aircraftLon: c.aircraftLon,
          aircraftAltitudeMeters: c.aircraftAltitudeMeters,
          aircraftPositionTimestamp: c.aircraftPositionTimestamp,
          validation: c.validation,
        })
        .onConflictDoNothing({ target: [catches.deviceId, catches.catchUuid] })
        .returning({
          id: catches.id,
          points: catches.points,
          rarity: catches.rarity,
          typecode: catches.typecode,
          firstOfType: catches.firstOfType,
          guessCorrect: catches.guessCorrect,
          notableKind: catches.notableKind,
          notableName: catches.notableName,
        }),
    );

    if (inserted.length > 0) {
      const row = inserted[0];
      // Multi-catch (scoring v10): this row may complete a press. Re-count the
      // press and re-score every row in it, this one included. Best-effort: a
      // failure here must not fail an insert that already landed (the client
      // would retry into the replay path and never reconcile); the row keeps
      // its lone-catch score, and the next rescore --all does not repair it
      // (press_size is only ever counted here), so the miss is logged loudly.
      let points = row.points;
      let pressSize = 1;
      try {
        const press = await this.reconcilePress(c.deviceId, c.caughtAt);
        pressSize = press.size;
        points = press.pointsById.get(row.id) ?? row.points;
      } catch (err) {
        console.error("reconcilePress failed; catch kept at its lone-catch score", err);
      }
      return {
        result: {
          catchId: row.id,
          points,
          rarity: row.rarity,
          typecode: row.typecode,
          firstOfType: row.firstOfType,
          guessCorrect: row.guessCorrect,
          pressSize,
          notable: storedNotable(row.notableKind, row.notableName),
        },
        duplicate: false,
      };
    }

    // Replay: return the ORIGINAL stored result (its server-resolved points,
    // rarity, typecode — not anything from this retry).
    const existing = await withDbRetry(() =>
      this.db
        .select({
          id: catches.id,
          points: catches.points,
          rarity: catches.rarity,
          typecode: catches.typecode,
          firstOfType: catches.firstOfType,
          guessCorrect: catches.guessCorrect,
          pressSize: catches.pressSize,
          notableKind: catches.notableKind,
          notableName: catches.notableName,
        })
        .from(catches)
        .where(and(eq(catches.deviceId, c.deviceId), eq(catches.catchUuid, c.catchUuid)))
        .limit(1),
    );
    const row = existing[0];
    return {
      result: {
        catchId: row.id,
        points: row.points,
        rarity: row.rarity,
        typecode: row.typecode,
        firstOfType: row.firstOfType,
        guessCorrect: row.guessCorrect,
        pressSize: row.pressSize,
        notable: storedNotable(row.notableKind, row.notableName),
      },
      duplicate: true,
    };
  }

  /**
   * Bring one shutter press up to date after a row joins it (scoring v10).
   * A press is every catch of `deviceId` at exactly `caughtAt`; its size is the
   * number of DISTINCT airframes in it. Each row whose stored `press_size`
   * differs is re-scored through the ONE canonical scorer with its own frozen
   * flags and updated. Returns the size and each press row's current points.
   *
   * Runs after the insert, so two siblings uploaded at once each re-count
   * after their own row is visible: whichever counts last sees both and fixes
   * the other. Never lowers a size (a delete does not take the bonus back,
   * and a count can't shrink on insert).
   */
  private async reconcilePress(
    deviceId: string,
    caughtAt: Date,
  ): Promise<{ size: number; pointsById: Map<string, number> }> {
    const rows = await withDbRetry(() =>
      this.db
        .select({
          id: catches.id,
          icao24: catches.icao24,
          callsign: catches.callsign,
          points: catches.points,
          pressSize: catches.pressSize,
          firstOfType: catches.firstOfType,
          guessKind: catches.guessKind,
          guessCorrect: catches.guessCorrect,
          notableKind: catches.notableKind,
        })
        .from(catches)
        .where(and(eq(catches.deviceId, deviceId), eq(catches.caughtAt, caughtAt))),
    );
    const size = new Set(rows.map((r) => r.icao24)).size;
    const pointsById = new Map<string, number>();
    type PressRow = (typeof rows)[number];
    // Score one row for this press and write it, but only if the row is still
    // as it was read: a smaller press size (a concurrent reconcile that wrote
    // a larger press is never overwritten) and the same guess verdict (a
    // concurrent guess re-credit is never clobbered). Returns the written
    // points, or undefined when the row moved underneath us.
    const lift = async (row: PressRow): Promise<number | undefined> => {
      const scored = await this.scoreCatch(row.icao24, {
        firstOfType: row.firstOfType,
        guess: isGuessKind(row.guessKind)
          ? { kind: row.guessKind, correct: row.guessCorrect }
          : undefined,
        caughtAt,
        pressSize: size,
        notable: row.notableKind !== null,
        callsign: row.callsign,
      });
      const written = await withDbRetry(() =>
        this.db
          .update(catches)
          .set({
            typecode: scored.typecode,
            rarity: scored.rarity,
            points: scored.points,
            scoringVersion: scored.scoringVersion,
            pressSize: size,
          })
          .where(
            and(
              eq(catches.id, row.id),
              lt(catches.pressSize, size),
              row.guessKind === null
                ? isNull(catches.guessKind)
                : eq(catches.guessKind, row.guessKind),
              eq(catches.guessCorrect, row.guessCorrect),
            ),
          )
          .returning({ points: catches.points }),
      );
      return written[0]?.points;
    };
    const reread = async (id: string): Promise<PressRow | undefined> =>
      (
        await withDbRetry(() =>
          this.db
            .select({
              id: catches.id,
              icao24: catches.icao24,
              callsign: catches.callsign,
              points: catches.points,
              pressSize: catches.pressSize,
              firstOfType: catches.firstOfType,
              guessKind: catches.guessKind,
              guessCorrect: catches.guessCorrect,
              notableKind: catches.notableKind,
            })
            .from(catches)
            .where(eq(catches.id, id))
            .limit(1),
        )
      )[0];
    for (const row of rows) {
      if (size < 2 || row.pressSize >= size) {
        pointsById.set(row.id, row.points);
        continue;
      }
      let points = await lift(row);
      if (points === undefined) {
        // The row changed between the read and the write. Read it again and
        // try once more from what is stored now; report the stored points
        // either way, never a score that was not written.
        const current = await reread(row.id);
        if (current && current.pressSize < size) points = await lift(current);
        if (points === undefined) {
          points = (await reread(row.id))?.points ?? row.points;
        }
      }
      pointsById.set(row.id, points);
    }
    return { size, pointsById };
  }

  async recreditGuess(
    deviceId: string,
    catchUuid: string,
    guess: GuessRecredit,
    cutover: Date,
    retried = false,
  ): Promise<GuessRecreditResult> {
    const readRow = async () => {
      const rows = await withDbRetry(() =>
        this.db
          .select({
            id: catches.id,
            icao24: catches.icao24,
            callsign: catches.callsign,
            points: catches.points,
            firstOfType: catches.firstOfType,
            pressSize: catches.pressSize,
            guessKind: catches.guessKind,
            guessCorrect: catches.guessCorrect,
            notableKind: catches.notableKind,
            caughtAt: catches.caughtAt,
            createdAt: catches.createdAt,
          })
          .from(catches)
          .where(and(eq(catches.deviceId, deviceId), eq(catches.catchUuid, catchUuid)))
          .limit(1),
      );
      return rows[0];
    };
    const stateOf = (r: { points: number; guessKind: string | null; guessCorrect: boolean }) => ({
      points: r.points,
      guessKind: r.guessKind,
      guessCorrect: r.guessCorrect,
    });

    const row = await readRow();
    if (!row) return { status: "not_found" };
    // A row that already carries a guess (uploaded by a fixed client, or
    // re-credited before) is left alone: the call is a no-op that reports
    // the current state, so a retried sweep is harmless.
    if (row.guessKind !== null) return { status: "already_has_guess", state: stateOf(row) };
    // `created_at` is the server's insert time, not the client's `caughtAt`,
    // so a client can't move a catch to the trusted side of the cutover.
    if (row.createdAt >= cutover) return { status: "after_cutover" };

    // The verdict. TYPE: re-verified against the server's own resolved
    // typecode, the same rule as the upload route. ROUTE: the server stores
    // only the callsign, and checking today's route data for an old flight
    // number would wrongly reject guesses whose flight number has since been
    // reused, so the phone's frozen verdict is trusted. That trust is a
    // one-time backfill, bounded by the cutover: only catches inserted before
    // the fixed client shipped can take this path.
    const { typecode: resolvedTypecode } = await this.resolveRarity(row.icao24, row.caughtAt);
    const correct =
      guess.kind === "type"
        ? resolvedTypecode !== null && guess.value === resolvedTypecode.toUpperCase()
        : guess.localCorrect;

    // The ONE canonical scorer, fed the row's FROZEN first-of-type flag and its
    // own caughtAt (so a pre-2026-08-13 route guess keeps the legacy +10%).
    // Stamps CURRENT_SCORING_VERSION, like a rescore of the row would.
    const scored = await this.scoreCatch(row.icao24, {
      firstOfType: row.firstOfType,
      guess: { kind: guess.kind, correct },
      caughtAt: row.caughtAt,
      pressSize: row.pressSize,
      notable: row.notableKind !== null,
      callsign: row.callsign,
    });

    // Conditional on `guess_kind IS NULL`: two concurrent calls can both get
    // this far, but only one write lands.
    const updated = await withDbRetry(() =>
      this.db
        .update(catches)
        .set({
          guessKind: guess.kind,
          guessValue: guess.value,
          guessCorrect: correct,
          typecode: scored.typecode,
          rarity: scored.rarity,
          points: scored.points,
          scoringVersion: scored.scoringVersion,
        })
        .where(
          and(
            eq(catches.id, row.id),
            isNull(catches.guessKind),
            // The press size the points above were scored for. A sibling
            // upload can raise it in between (`reconcilePress`); writing
            // these points then would drop the multi-catch bonus.
            eq(catches.pressSize, row.pressSize),
          ),
        )
        .returning({
          points: catches.points,
          guessKind: catches.guessKind,
          guessCorrect: catches.guessCorrect,
        }),
    );
    if (updated.length > 0) return { status: "applied", state: stateOf(updated[0]) };
    const after = await readRow();
    if (!after) return { status: "not_found" };
    // Lost to a press-size change, not to another guess: score again from the
    // row as it stands (once; a second loss reports the current state).
    if (after.guessKind === null && after.pressSize !== row.pressSize && !retried) {
      return this.recreditGuess(deviceId, catchUuid, guess, cutover, true);
    }
    return { status: "already_has_guess", state: stateOf(after) };
  }

  async deleteCatch(deviceId: string, catchUuid: string): Promise<boolean> {
    const removed = await withDbRetry(() =>
      this.db
        .delete(catches)
        .where(and(eq(catches.deviceId, deviceId), eq(catches.catchUuid, catchUuid)))
        .returning({ id: catches.id }),
    );
    return removed.length > 0;
  }

  async listCatches(deviceId: string, limit: number, offset: number): Promise<CatchPage> {
    // Total first: the client sizes its restore prompt on this, and it must be
    // the device's FULL count even when the page window is smaller.
    const totalRows = await withDbRetry(() =>
      this.db
        .select({ n: sql<number>`count(*)` })
        .from(catches)
        .where(eq(catches.deviceId, deviceId)),
    );
    const total = Number(totalRows[0]?.n ?? 0);

    // A history row that covered the catch's own moment (src/registry/entries.ts).
    const coversCatch = sql`h.icao24 = ${catches.icao24} and h.valid_to > ${catches.caughtAt} and (h.valid_from is null or h.valid_from <= ${catches.caughtAt})`;

    // Page query with the two airframe joins. LEFT joins: a foreign airframe
    // has no registry row, and an unresolved catch has a null typecode — both
    // must still restore (the client's own backfill can heal names later).
    // Ordered oldest-first with the id as a total-order tiebreaker so pages
    // never overlap or skip rows even when timestamps collide.
    const rows = await withDbRetry(() =>
      this.db
        .select({
          catchUuid: catches.catchUuid,
          icao24: catches.icao24,
          callsign: catches.callsign,
          typecode: catches.typecode,
          rarity: catches.rarity,
          points: catches.points,
          firstOfType: catches.firstOfType,
          guessKind: catches.guessKind,
          guessValue: catches.guessValue,
          guessCorrect: catches.guessCorrect,
          caughtAt: catches.caughtAt,
          observerLat: catches.observerLat,
          observerLon: catches.observerLon,
          aircraftAltitudeMeters: catches.aircraftAltitudeMeters,
          pressSize: catches.pressSize,
          registration: registry.registration,
          // The registration of the entry that covered the catch (scoring
          // v15): a hex that later moved to another aircraft restores with
          // the tail it had when it was caught. Correlated subqueries on the
          // (icao24, valid_to) index; nearly always empty.
          pastEntry: sql<boolean>`exists (select 1 from registry_history h where ${coversCatch})`,
          pastRegistration: sql<
            string | null
          >`(select h.registration from registry_history h where ${coversCatch} order by h.valid_to limit 1)`,
          manufacturer: typecodes.manufacturer,
          model: typecodes.model,
          notableKind: catches.notableKind,
          notableName: catches.notableName,
        })
        .from(catches)
        .leftJoin(registry, eq(registry.icao24, catches.icao24))
        .leftJoin(typecodes, eq(typecodes.typecode, catches.typecode))
        .where(eq(catches.deviceId, deviceId))
        .orderBy(catches.caughtAt, catches.id)
        .limit(limit)
        .offset(offset),
    );

    return {
      total,
      catches: rows.map((r) => ({
        catchUuid: r.catchUuid,
        icao24: r.icao24,
        callsign: r.callsign,
        typecode: r.typecode,
        rarity: r.rarity,
        points: r.points,
        firstOfType: r.firstOfType,
        guessKind: r.guessKind,
        guessValue: r.guessValue,
        guessCorrect: r.guessCorrect,
        // Wire format matches POST /v1/catches: unix seconds.
        caughtAt: Math.floor(r.caughtAt.getTime() / 1000),
        observerLat: r.observerLat,
        observerLon: r.observerLon,
        aircraftAltitudeMeters: r.aircraftAltitudeMeters,
        registration: r.pastEntry ? r.pastRegistration : r.registration,
        manufacturer: r.manufacturer,
        model: r.model,
        notable: storedNotable(r.notableKind, r.notableName),
        pressSize: r.pressSize,
      })),
    };
  }

  async leaderboard(limit: number, since?: Date): Promise<LeaderboardPage> {
    // Aggregate points + catch count per device — only those WITH a handle
    // AND positive points in the selected window.
    // Windowing lives in the JOIN condition; HAVING applies the same positive
    // points requirement to both the entries and their total count.
    // Ordering: points DESC, then created_at ASC, then device id ASC. The id is
    // the FINAL tiebreaker so the order is TOTAL and DETERMINISTIC even in the
    // (rare) case where two devices share a createdAt timestamp — the same data
    // always yields the same order. Rank is the 1-based row position.
    const joinOn = since
      ? and(eq(catches.deviceId, devices.id), gte(catches.caughtAt, since))
      : eq(catches.deviceId, devices.id);
    const rows = await withDbRetry(() =>
      this.db
        .select({
          handle: devices.handle,
          points: sql<number>`coalesce(sum(${catches.points}), 0)`.as("points"),
          // Distinct planes in the window, not catch rows: a plane caught
          // twice is one catch. Points still sum
          // every row.
          catches: sql<number>`count(distinct ${catches.icao24})`.as("catches"),
          // Window functions run after HAVING and before LIMIT, so the total
          // counts qualifying devices, not catch rows or just this page.
          totalCatchers: sql<number>`count(*) over ()`,
          createdAt: devices.createdAt,
        })
        .from(devices)
        .leftJoin(catches, joinOn)
        // Disabled devices are dropped from the PUBLIC board entirely. The
        // usual reason to disable somebody is that they're cheating their way
        // up this very list, so leaving the row visible would defeat the point
        // of the switch. This is a DISPLAY filter only: their catches are still
        // in the DB, their frozen `weekly_champions` / `monthly_champions` rows
        // still stand (history is not rewritten — a past crown they actually
        // won stays won), and re-enabling them puts them straight back on the
        // board at their real standing. Ranks are 1-based row positions, so
        // removing an entry closes the gap rather than leaving a hole.
        .where(and(isNotNull(devices.handle), isNull(devices.disabledAt)))
        .groupBy(devices.id, devices.handle, devices.createdAt)
        // A claimed handle alone doesn't put you on the public board — onboarding
        // mints handles for drive-by installs (suggestion chips), and those
        // 0-point rows were padding the bottom of the leaderboard.
        .having(sql`coalesce(sum(${catches.points}), 0) > 0`)
        .orderBy(desc(sql`points`), devices.createdAt, devices.id)
        .limit(limit),
    );

    return {
      totalCatchers: Number(rows[0]?.totalCatchers ?? 0),
      entries: rows.map((r, i) => ({
        rank: i + 1,
        handle: r.handle as string,
        points: Number(r.points),
        catches: Number(r.catches),
      })),
    };
  }

  async myStanding(deviceId: string, since?: Date, until?: Date): Promise<MyStanding | null> {
    // Windowing mirrors `leaderboard`: the filter lives in the LEFT JOIN so a
    // device with no in-window catches still ranks (with 0 points) rather than
    // vanishing. `until` (exclusive) closes the window for a past week.
    const joinOn = and(
      eq(catches.deviceId, devices.id),
      since ? gte(catches.caughtAt, since) : undefined,
      until ? lt(catches.caughtAt, until) : undefined,
    );

    // The device's own total (in-window) points.
    const mine = await withDbRetry(() =>
      this.db
        .select({
          points: sql<number>`coalesce(sum(${catches.points}), 0)`,
        })
        .from(devices)
        .leftJoin(catches, joinOn)
        .where(eq(devices.id, deviceId))
        .groupBy(devices.id)
        .limit(1),
    );
    if (mine.length === 0) return null; // unknown device
    const myPoints = Number(mine[0].points);

    // Zero in-window points → UNRANKED (rank 0), not "last among everyone".
    // The createdAt tiebreak below would otherwise rank a brand-new device
    // behind every device row ever registered — overwhelmingly zero-catch
    // drive-by installs — so a first-time user whose catch hadn't synced yet
    // saw "458th" (the device-table census, 2026-08-24). Rank 0 is the wire
    // sentinel every shipped client already renders as "—"/no rank
    // (ProfileScreen treats rank < 1 as never-ranked), so this is additive-safe.
    if (myPoints === 0) return { rank: 0, points: 0 };

    // Rank = 1 + the number of devices that strictly outrank me under the SAME
    // total order the leaderboard uses (points DESC, createdAt ASC, id ASC). A
    // device outranks me if it has more points; OR equal points and an earlier
    // createdAt; OR equal points and the same createdAt but a smaller id (the id
    // tiebreaker keeps the order total even on identical timestamps). This counts
    // ALL devices (handle-less included), so the rank reflects true standing —
    // the leaderboard ENTRIES hide handle-less devices, but they still occupy ranks.
    //
    // KNOWN GAP (migration 0009): a DISABLED device also still occupies a rank
    // here, even though `leaderboard()` now hides it from the entries. So a
    // disabled cheater sitting on a big score still pushes everyone else's
    // `me.rank` down by one while being invisible on the board. Left as-is
    // deliberately: this method's contract is "true standing among every device
    // that has points", the same reason handle-less devices count, and changing
    // it shifts the rank of every user — a wider blast radius than the kill
    // switch needs. Revisit if a disabled device is ever ranked high enough for
    // the off-by-one to be visible to real players.
    //
    // Counted in SQL (one scalar back) rather than shipping every device row
    // ever registered to Node and looping — that grew with installs, not
    // players. INNER join: myPoints > 0 here, so a device with no (in-window)
    // catches can never outrank me — skipping the drive-by-install rows
    // changes no count. `me.created_at` is compared at full timestamp
    // precision via the subquery.
    const agg = this.db
      .select({
        deviceId: devices.id,
        createdAt: devices.createdAt,
        points: sql<number>`sum(${catches.points})`.as("p"),
      })
      .from(devices)
      .innerJoin(catches, joinOn)
      .groupBy(devices.id, devices.createdAt)
      .as("agg");
    const myCreated = sql`(select ${devices.createdAt} from ${devices} where ${devices.id} = ${deviceId})`;
    const counted = await withDbRetry(() =>
      this.db
        .select({ ahead: sql<number>`count(*)` })
        .from(agg)
        .where(
          sql`${agg.deviceId} <> ${deviceId}
            and (${agg.points} > ${myPoints}
              or (${agg.points} = ${myPoints} and ${agg.createdAt} < ${myCreated})
              or (${agg.points} = ${myPoints} and ${agg.createdAt} = ${myCreated} and ${agg.deviceId} < ${deviceId}))`,
        ),
    );
    const ahead = Number(counted[0]?.ahead ?? 0);
    return { rank: ahead + 1, points: myPoints };
  }

  async ensureWeeksDecided(now: Date): Promise<number> {
    // The most recent CLOSED week is the one before the week containing `now`.
    const lastClosed = previousWeekStart(now);
    const lastClosedIso = periodKey(lastClosed);

    // FAST PATH (the every-request cost): the last closed week already has
    // champion rows → the backfill invariant ("deciding always decides every
    // older undecided week too") guarantees nothing older is pending either.
    // (A zero-catch last week never gets rows, so it re-enters the slow path
    // each request — harmless: the loop below just finds nothing to insert.)
    const already = await withDbRetry(() =>
      this.db
        .select({ weekStart: weeklyChampions.weekStart })
        .from(weeklyChampions)
        .where(eq(weeklyChampions.weekStart, lastClosedIso))
        .limit(1),
    );
    if (already.length > 0) return 0;

    // Backfill bound: the week of the earliest catch ever. No catches → no
    // weeks to decide.
    const minRows = await withDbRetry(() =>
      this.db.select({ min: sql<Date | string | null>`min(${catches.caughtAt})` }).from(catches),
    );
    const earliest = minRows[0]?.min;
    if (earliest === null || earliest === undefined) return 0;

    // Which weeks are already decided (row presence == decided)?
    const decidedRows = await withDbRetry(() =>
      this.db.selectDistinct({ weekStart: weeklyChampions.weekStart }).from(weeklyChampions),
    );
    const decided = new Set(decidedRows.map((r) => r.weekStart));

    let decidedCount = 0;
    for (
      let ws = weekStart(clampToFloor(new Date(earliest)));
      ws.getTime() <= lastClosed.getTime();
      ws = nextWeekStart(ws)
    ) {
      const iso = periodKey(ws);
      if (decided.has(iso)) continue;
      const we = nextWeekStart(ws);

      // A zero-catch week has NO champion (the one champion-less case — there
      // is otherwise no winner floor). Checked explicitly so `decidedCount`
      // means "weeks that got champions".
      const anyCatch = await withDbRetry(() =>
        this.db
          .select({ id: catches.id })
          .from(catches)
          .where(and(gte(catches.caughtAt, ws), lt(catches.caughtAt, we)))
          .limit(1),
      );
      if (anyCatch.length === 0) continue;

      // Crown the week in ONE atomic INSERT…SELECT: every device whose
      // in-week sum equals the week's max gets a row (ties → shared crowns,
      // points only — no display tie-break here). ON CONFLICT DO NOTHING makes
      // a concurrent double-decide of the same week a no-op, so no explicit
      // transaction/locking is needed.
      //
      // Params are ISO STRINGS with explicit casts, not Date objects: in a
      // raw sql`` execute the postgres.js driver has no column type info and
      // chokes serializing a Date ("must be of type string or Buffer …
      // Received an instance of Date") — a prod-only crash the test harness's
      // driver doesn't reproduce. Drizzle's typed query-builder paths (the
      // gte/lt above, the toppers insert) serialize Dates fine; only raw
      // templates need strings.
      const wsIso = ws.toISOString();
      const weIso = we.toISOString();
      // Idempotent (ON CONFLICT DO NOTHING) → safe to retry past a dropped
      // connection.
      await withDbRetry(() =>
        this.db.execute(sql`
        insert into weekly_champions (week_start, device_id, points, catches, decided_at)
        select ${iso}::date, device_id, sum(points)::int, count(distinct icao24)::int, ${now.toISOString()}::timestamptz
        from catches
        where caught_at >= ${wsIso}::timestamptz and caught_at < ${weIso}::timestamptz
        group by device_id
        having sum(points) = (
          select max(total) from (
            select sum(points) as total
            from catches
            where caught_at >= ${wsIso}::timestamptz and caught_at < ${weIso}::timestamptz
            group by device_id
          ) as week_totals
        )
        on conflict (week_start, device_id) do nothing
      `),
      );
      decidedCount += 1;
    }

    // A decide is a natural observation point for the all-time board too —
    // record the current #1 so the topper ledger can't miss an era where
    // nobody ever requested `window=all`.
    if (decidedCount > 0) await this.recordAlltimeTopper(now);
    return decidedCount;
  }

  async champions(weekStart: string): Promise<ChampionEntry[]> {
    // All champions share the winning points total, so the order among them is
    // cosmetic — createdAt/id keeps it deterministic (same data, same order).
    const rows = await withDbRetry(() =>
      this.db
        .select({
          handle: devices.handle,
          points: weeklyChampions.points,
          weekStart: weeklyChampions.weekStart,
        })
        .from(weeklyChampions)
        .innerJoin(devices, eq(devices.id, weeklyChampions.deviceId))
        .where(eq(weeklyChampions.weekStart, weekStart))
        .orderBy(devices.createdAt, devices.id),
    );
    return rows.map((r) => ({ handle: r.handle, points: r.points, weekStart: r.weekStart }));
  }

  async weeklyWins(deviceId: string): Promise<number> {
    const rows = await withDbRetry(() =>
      this.db
        .select({ n: sql<number>`count(*)` })
        .from(weeklyChampions)
        .where(eq(weeklyChampions.deviceId, deviceId)),
    );
    return Number(rows[0]?.n ?? 0);
  }

  async ensureMonthsDecided(now: Date): Promise<number> {
    const lastClosed = previousMonthStart(now);
    const lastClosedIso = periodKey(lastClosed);

    const already = await withDbRetry(() =>
      this.db
        .select({ monthStart: monthlyChampions.monthStart })
        .from(monthlyChampions)
        .where(eq(monthlyChampions.monthStart, lastClosedIso))
        .limit(1),
    );
    if (already.length > 0) return 0;

    const minRows = await withDbRetry(() =>
      this.db.select({ min: sql<Date | string | null>`min(${catches.caughtAt})` }).from(catches),
    );
    const earliest = minRows[0]?.min;
    if (earliest === null || earliest === undefined) return 0;

    const decidedRows = await withDbRetry(() =>
      this.db.selectDistinct({ monthStart: monthlyChampions.monthStart }).from(monthlyChampions),
    );
    const decided = new Set(decidedRows.map((r) => r.monthStart));

    let decidedCount = 0;
    for (
      let ms = monthStart(clampToFloor(new Date(earliest)));
      ms.getTime() <= lastClosed.getTime();
      ms = nextMonthStart(ms)
    ) {
      const iso = periodKey(ms);
      if (decided.has(iso)) continue;
      const me = nextMonthStart(ms);

      const anyCatch = await withDbRetry(() =>
        this.db
          .select({ id: catches.id })
          .from(catches)
          .where(and(gte(catches.caughtAt, ms), lt(catches.caughtAt, me)))
          .limit(1),
      );
      if (anyCatch.length === 0) continue;

      const msIso = ms.toISOString();
      const meIso = me.toISOString();
      await withDbRetry(() =>
        this.db.execute(sql`
        insert into monthly_champions (month_start, device_id, points, catches, decided_at)
        select ${iso}::date, device_id, sum(points)::int, count(distinct icao24)::int, ${now.toISOString()}::timestamptz
        from catches
        where caught_at >= ${msIso}::timestamptz and caught_at < ${meIso}::timestamptz
        group by device_id
        having sum(points) = (
          select max(total) from (
            select sum(points) as total
            from catches
            where caught_at >= ${msIso}::timestamptz and caught_at < ${meIso}::timestamptz
            group by device_id
          ) as month_totals
        )
        on conflict (month_start, device_id) do nothing
      `),
      );
      decidedCount += 1;
    }

    return decidedCount;
  }

  async monthlyChampions(monthStart: string): Promise<MonthlyChampionEntry[]> {
    const rows = await withDbRetry(() =>
      this.db
        .select({
          handle: devices.handle,
          points: monthlyChampions.points,
          monthStart: monthlyChampions.monthStart,
        })
        .from(monthlyChampions)
        .innerJoin(devices, eq(devices.id, monthlyChampions.deviceId))
        .where(eq(monthlyChampions.monthStart, monthStart))
        .orderBy(devices.createdAt, devices.id),
    );
    return rows.map((r) => ({
      handle: r.handle,
      points: r.points,
      monthStart: r.monthStart,
    }));
  }

  async monthlyWins(deviceId: string): Promise<number> {
    const rows = await withDbRetry(() =>
      this.db
        .select({ n: sql<number>`count(*)` })
        .from(monthlyChampions)
        .where(eq(monthlyChampions.deviceId, deviceId)),
    );
    return Number(rows[0]?.n ?? 0);
  }

  async everToppedAllTime(deviceId: string): Promise<boolean> {
    const rows = await withDbRetry(() =>
      this.db
        .select({ deviceId: alltimeToppers.deviceId })
        .from(alltimeToppers)
        .where(eq(alltimeToppers.deviceId, deviceId))
        .limit(1),
    );
    return rows.length > 0;
  }

  async recordAlltimeTopper(now: Date): Promise<void> {
    // The current all-time #1 under the board's total order (points DESC,
    // createdAt ASC, id ASC), over ALL devices — an anonymous device can top.
    // INNER join = at least one catch; with zero catches anywhere there is no
    // #1 to record.
    const rows = await withDbRetry(() =>
      this.db
        .select({
          deviceId: devices.id,
          points: sql<number>`sum(${catches.points})`.as("points"),
        })
        .from(devices)
        .innerJoin(catches, eq(catches.deviceId, devices.id))
        .groupBy(devices.id, devices.createdAt)
        .orderBy(desc(sql`points`), devices.createdAt, devices.id)
        .limit(1),
    );
    const top = rows[0];
    if (!top) return;
    // First observation wins: the ledger answers "ever topped", so a repeat
    // sighting must not move `firstToppedAt`. ON CONFLICT DO NOTHING → idempotent,
    // so a dropped-connection retry is safe.
    await withDbRetry(() =>
      this.db
        .insert(alltimeToppers)
        .values({ deviceId: top.deviceId, firstToppedAt: now })
        .onConflictDoNothing(),
    );
  }
}
