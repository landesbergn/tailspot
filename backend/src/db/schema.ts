/**
 * Drizzle schema for the metadata service (WP 1.4).
 *
 * Two tables, both keyed by a natural primary key (no surrogate ids — the
 * domain keys are stable and we look up by them):
 *
 *   `registry`  — one row per known airframe, keyed by `icao24` (the Mode-S
 *                 24-bit address, lowercase hex). US tails come from the FAA
 *                 Releasable Aircraft Database; the rest of the world from
 *                 the mictronics and tar1090 databases and the live feed.
 *                 The make/model strings are the FAA's raw ALL-CAPS values —
 *                 we keep them raw and let the merge layer prefer DOC 8643's
 *                 canonical names when the typecode is known there.
 *
 *   `typecodes` — one row per ICAO DOC 8643 type designator (e.g. "B738",
 *                 "A320"), keyed by `typecode`. Sourced from the repo's
 *                 `AircraftTypes.json` (the same table the iOS client bundles).
 *                 Carries the clean manufacturer/model names plus the app's
 *                 derived `type` bucket and `rarity` tier.
 *
 * Why Postgres + Drizzle (vs. the iOS client's bundled binary blobs): the
 * backend is the strategic home for this data (see the FAA-registry script's
 * header comment) — it can refresh daily without shipping a new app build, and
 * a relational store lets the merge query join registry→typecode in one place.
 */

import { sql } from "drizzle-orm";
import {
  boolean,
  date,
  doublePrecision,
  index,
  integer,
  jsonb,
  pgTable,
  primaryKey,
  text,
  timestamp,
  uniqueIndex,
  uuid,
} from "drizzle-orm/pg-core";

/**
 * Per-airframe registry rows (FAA Releasable Aircraft DB → one row per US tail).
 * `manufacturerRaw` / `modelRaw` are the FAA's messy ALL-CAPS strings, kept
 * verbatim; the merge layer cleans them via DOC 8643 when the typecode is known.
 */
export const registry = pgTable("registry", {
  /** Lowercase hex Mode-S 24-bit address (the icao24). Natural PK. */
  icao24: text("icao24").primaryKey(),
  /** Tail number / registration (e.g. "N12345"). */
  registration: text("registration"),
  /** Raw FAA manufacturer string (ALL-CAPS, messy). */
  manufacturerRaw: text("manufacturer_raw"),
  /** Raw FAA model string (ALL-CAPS, messy). */
  modelRaw: text("model_raw"),
  /** ICAO type designator if the FAA row carries one (joins to `typecodes`). */
  typecode: text("typecode"),
  /** Provenance tag for the row: "faa", "mictronics", "tar1090", or the live
   *  feed that first reported the airframe (e.g. "adsbfi"). */
  source: text("source").notNull().default("faa"),
  /** Last upsert time — lets a refresh job reason about staleness. */
  updatedAt: timestamp("updated_at", { withTimezone: true }).notNull().default(sql`now()`),
  /**
   * Manufacturer serial number (migration 0015). Filled by the registry
   * importer from the FAA file (null for other sources). Lets an importer tell "same airframe, new
   * data" (a correction) from "this hex now belongs to another airframe" (a
   * change): the serial stays with the airframe, the hex and the
   * registration do not.
   */
  serial: text("serial"),
  /**
   * When THIS entry started covering the hex (migration 0015). Null = unknown,
   * i.e. since before we tracked dates (every row that predates 0015). Set by
   * `changeEntry` (src/registry/entries.ts) when the hex moves to a new
   * aircraft; the entry it replaced moves to `registry_history`.
   */
  validFrom: timestamp("valid_from", { withTimezone: true }),
});

/**
 * Ended registry entries (migration 0015). `registry` keeps the CURRENT entry
 * for each hex (so every reader that only wants "this plane today" is
 * unchanged); when a hex or registration moves to a different aircraft,
 * `changeEntry` copies the old entry here with `valid_to` = the moment of the
 * change. A catch is scored by the entry that covered its own `caught_at`
 * (`DrizzleCatchStore.resolveRarity(icao24, at)`), so a change never re-types
 * catches made before it. A CORRECTION (we had the same airframe's type
 * wrong) edits `registry` in place and writes nothing here, so it does
 * re-type past catches.
 *
 * Periods never overlap for one hex: `changeEntry` refuses a `valid_to`
 * earlier than an existing one. `valid_from` null = the entry started before
 * we tracked dates.
 */
export const registryHistory = pgTable(
  "registry_history",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    icao24: text("icao24").notNull(),
    registration: text("registration"),
    serial: text("serial"),
    manufacturerRaw: text("manufacturer_raw"),
    modelRaw: text("model_raw"),
    typecode: text("typecode"),
    source: text("source").notNull(),
    /** Start of the entry's period; null = since before we tracked dates. */
    validFrom: timestamp("valid_from", { withTimezone: true }),
    /** End of the period (exclusive): a catch at or after this is not covered. */
    validTo: timestamp("valid_to", { withTimezone: true }).notNull(),
    /** Why the entry ended, e.g. "reregistered" or "manual". Plain text. */
    endedReason: text("ended_reason").notNull(),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().default(sql`now()`),
  },
  (t) => ({
    byIcao: index("registry_history_icao_idx").on(t.icao24, t.validTo),
  }),
);

/**
 * Audit trail of the daily registry import (migration 0016,
 * `src/registry/import*.ts`). Every registry row the importer writes logs one
 * line here, in the same transaction as the write: which run, which plane,
 * what kind of write, the rule that made it, and the row's fields before and
 * after. `npm run registry:undo -- --run <id>` reads these lines to put a run
 * back. Append-only; nothing in the request path reads or writes it.
 */
export const registryChangeLog = pgTable(
  "registry_change_log",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    /** One id per importer (or undo) run; groups the run's lines. */
    runId: text("run_id").notNull(),
    at: timestamp("at", { withTimezone: true }).notNull().default(sql`now()`),
    icao24: text("icao24").notNull(),
    /** "insert" | "fill" | "correction" | "change" | "decision". */
    kind: text("kind").notNull(),
    /** The rule that made the write, e.g. "3a", "4b", "decision:take_theirs". */
    rule: text("rule").notNull(),
    /** The row's fields before the write (null for an insert). */
    before: jsonb("before"),
    /** The row's fields after the write. */
    after: jsonb("after").notNull(),
  },
  (t) => ({
    byRun: index("registry_change_log_run_idx").on(t.runId),
    byIcao: index("registry_change_log_icao_idx").on(t.icao24, t.at),
  }),
);

/**
 * What an import run's re-score did to each catch it wrote: the catch's
 * projection before and after. `registry:undo` puts `before` back, so an
 * undone run leaves every catch exactly as it found it (re-deriving instead
 * moved first-of-type flags that had been frozen differently at upload).
 * Both objects hold typecode, rarity, points, scoringVersion, pressSize and
 * firstOfType. No foreign key: a catch deleted since is simply skipped.
 *
 * Every run that reaches its re-score also writes one marker row
 * (`REGISTRY_CATCH_LOG_MARKER` as the catch id, empty objects), so undo can
 * tell a run that wrote no catch from a run made before this table existed.
 */
export const REGISTRY_CATCH_LOG_MARKER = "00000000-0000-0000-0000-000000000000";

export const registryCatchLog = pgTable(
  "registry_catch_log",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    /** The import run (`registry_change_log.run_id`). */
    runId: text("run_id").notNull(),
    catchId: uuid("catch_id").notNull(),
    before: jsonb("before").notNull(),
    after: jsonb("after").notNull(),
  },
  (t) => ({
    byRun: index("registry_catch_log_run_idx").on(t.runId),
  }),
);

/**
 * What each daily import run left for review (`src/registry/reviewRun.ts`
 * builds `body`, `GET /v1/admin/registry-review` serves the newest). One row
 * per run that looked at production: its counts, the review list with the
 * evidence a reviewer needs, and what happened to each answer. A derived
 * snapshot: nothing reads it to decide a write, undo ignores it, and old rows
 * are deleted as new ones arrive. `body` holds plane and catch detail (never
 * a device id or a location), so it is served only behind the review token.
 */
export const registryReviewRuns = pgTable(
  "registry_review_runs",
  {
    /** The import run (`registry_change_log.run_id`). */
    runId: text("run_id").primaryKey(),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().default(sql`now()`),
    /** "applied" | "refused" (the brake) | "failed" (the run threw). */
    status: text("status").notNull(),
    reviewLines: integer("review_lines").notNull(),
    /** `ReviewRunBody` (src/registry/reviewRunTypes.ts). */
    body: jsonb("body").notNull(),
  },
  (t) => ({
    byCreated: index("registry_review_runs_created_idx").on(t.createdAt),
  }),
);

/**
 * ICAO DOC 8643 type designators (loaded from `AircraftTypes.json`).
 * Authoritative for clean manufacturer/model names + the app's type/rarity.
 */
export const typecodes = pgTable("typecodes", {
  /** ICAO type designator, uppercase (e.g. "B738"). Natural PK. */
  typecode: text("typecode").primaryKey(),
  /** Canonical manufacturer name (e.g. "Boeing"). */
  manufacturer: text("manufacturer"),
  /** Canonical model name (e.g. "737-800"). */
  model: text("model"),
  /** App type bucket ("narrow" | "wide" | "regional" | "biz" | "ga" | "mil" | …). */
  type: text("type"),
  /** App rarity tier ("common" | "uncommon" | "rare" | "epic" | "legendary"). */
  rarity: text("rarity"),
});

export type RegistryInsert = typeof registry.$inferInsert;
export type RegistryHistoryRow = typeof registryHistory.$inferSelect;
export type RegistryChangeLogRow = typeof registryChangeLog.$inferSelect;
export type TypecodeInsert = typeof typecodes.$inferInsert;

/**
 * Identity + catches (WP 1.5).
 *
 * `devices` — one row per anonymous install. There is NO username/password and
 *   no PII: a device registers, gets a random 256-bit token shown ONCE, and we
 *   store only the token's SHA-256 hash. A device can optionally claim a public
 *   `handle` (the only thing that ever appears on the leaderboard). The
 *   case-insensitive uniqueness of handles is enforced by a unique index on
 *   `lower(handle)`, NOT on the raw column, so "Maverick" and "maverick" collide
 *   while we still preserve the user's preferred casing for display.
 *
 * `catches` — one row per ingested catch. `catchUuid` is a CLIENT-generated
 *   idempotency key (unique): a retried upload with the same uuid returns the
 *   original result instead of creating a duplicate. Server-resolved facts
 *   (typecode, rarity, points) are stored — never the client's claims (the wire
 *   contract carries none). The anti-cheat `validation` verdict + reasons are
 *   stored as jsonb for later analysis but NEVER gate the response.
 */

/** Anonymous device identities. The token is never stored — only its SHA-256 hash. */
export const devices = pgTable(
  "devices",
  {
    /** Server-generated surrogate id (the public deviceId in the wire contract). */
    id: uuid("id").primaryKey().defaultRandom(),
    /**
     * SHA-256 (hex) of the bearer token. The token itself is shown once at
     * registration and never persisted: a leaked DB row can't be replayed as a
     * credential. Unique so the auth lookup is a single point-read.
     */
    tokenHash: text("token_hash").notNull().unique(),
    /**
     * Optional public handle. Stored with the user's chosen casing; uniqueness
     * is case-insensitive via the `lower(handle)` index below.
     */
    handle: text("handle"),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().default(sql`now()`),
    /**
     * Operator kill switch: when non-null, this device is REVOKED (the value is
     * when it happened, kept as an audit trail). Null = normal, active device.
     *
     * WHY THIS COLUMN EXISTS. Identity here is anonymous by design — no email,
     * no password, no account recovery — so there is no "reset the password" or
     * "ban the account" lever. Without this column the only way to stop one
     * abusive device (a leaked token being replayed, a handle-squatter, a
     * cheater sitting on top of the public board) would be to DELETE its rows —
     * and the catches table references `devices.id`, so that either cascades
     * away real catch history or fails on the FK. Deleting also silently
     * rewrites the leaderboard past: frozen `weekly_champions` /
     * `monthly_champions` / `alltime_toppers` rows point at the device id, and a
     * crown that vanishes makes history inconsistent for everyone else.
     *
     * So: disable, don't delete. Setting `disabled_at` makes the device's token
     * resolve to nothing (see `DrizzleIdentityStore.findByTokenHash`) — every
     * bearer route answers 401, the leaderboard answers "no me" — and hides it
     * from live leaderboard entries, while every row it ever wrote stays exactly
     * where it is. It is fully REVERSIBLE (set back to null) precisely because
     * an anonymous user has no way to appeal a mistake.
     *
     * Set/cleared by the operator script `src/tools/disable-device.ts`
     * (`npm run device:disable`). Nothing in the request path ever writes it.
     */
    disabledAt: timestamp("disabled_at", { withTimezone: true }),
    /**
     * Growth attribution (Challenges v1, migration 0010, spec D19): the
     * challenge whose invite brought this device into the app. Stamped ONCE by
     * the join path when a device that registered within the last 7 days joins
     * its first challenge; never overwritten, never cleared. A plain uuid (no
     * FK) so the two tables have no declaration-order dependency and a
     * challenge row can never be blocked from deletion by an attribution.
     */
    referredByChallengeId: uuid("referred_by_challenge_id"),
    /**
     * APNs device token (hex) for push, plus which APNs environment minted it
     * (migration 0011). Nullable and unowned by the rest of the system: push is
     * strictly additive — a device with no token simply never gets a
     * notification, and clearing the token is always a safe fallback.
     *
     * A token belongs to ONE install: the same token arriving from a different
     * device row (an app restore onto a new anonymous identity) CLEARS it from
     * the previous row, so we can never fan one physical phone's notifications
     * out of two identities. `apns_environment` matters because a sandbox
     * (Xcode/TestFlight-dev) token is rejected by the production APNs host and
     * vice versa — the host is chosen per-token, not per-deploy.
     *
     * Written only by POST/DELETE /v1/devices/push-token and by the sender's
     * invalid-token cleanup (410 / BadDeviceToken / Unregistered).
     */
    apnsToken: text("apns_token"),
    /** "sandbox" | "production" — which APNs host this token is valid against. */
    apnsEnvironment: text("apns_environment"),
    /** Last time the token was (re)registered; audit + staleness triage. */
    apnsUpdatedAt: timestamp("apns_updated_at", { withTimezone: true }),
    /**
     * The app build (Int CFBundleVersion) that registered the current push
     * token (migration 0012). Null = unknown: the token was registered before
     * this column existed, or the client could not read its own build.
     *
     * It exists for BROADCAST pushes that are only true for new enough clients
     * — the streak-forgiveness announcement (`src/tools/forgive-streak-day.ts`)
     * must not tell an old build "your streak is safe" when that build ignores
     * forgiveness. A null build is therefore always EXCLUDED from a gated
     * broadcast. Written with the token and cleared with it (it describes the
     * registration, not the device).
     */
    appBuild: integer("app_build"),
  },
  (t) => ({
    /**
     * Case-insensitive handle uniqueness. A partial index (WHERE handle IS NOT
     * NULL) so the many handle-less devices don't all collide on NULL — and
     * Postgres treats NULLs as distinct anyway, but the predicate documents
     * intent and keeps the index small.
     */
    handleLowerUnique: uniqueIndex("devices_handle_lower_unique")
      .on(sql`lower(${t.handle})`)
      .where(sql`${t.handle} is not null`),
  }),
);

/** Ingested catches. One row per (server-accepted) catch; idempotent on catchUuid. */
export const catches = pgTable(
  "catches",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    /** Client idempotency key — a retried upload with this uuid is a no-op
     *  replay. Uniqueness is PER DEVICE (composite index below), not global:
     *  idempotency is a contract between one client and the server, and a
     *  global key would let one device's submission interact with another's
     *  (replay-leaking the original row, or squatting a uuid another device
     *  legitimately generated). Security-review fix, 2026-06-10. */
    catchUuid: uuid("catch_uuid").notNull(),
    /** Owning device. */
    deviceId: uuid("device_id")
      .notNull()
      .references(() => devices.id),
    /** Lowercase hex Mode-S 24-bit address of the caught aircraft. */
    icao24: text("icao24").notNull(),
    /** Callsign as the client observed it (trimmed); null if none. */
    callsign: text("callsign"),
    /** Server-resolved ICAO type designator (from metadata); null if unresolved. */
    typecode: text("typecode"),
    /** Server-resolved rarity tier; null when the airframe/type is unknown. */
    rarity: text("rarity"),
    /** Server-computed points (rarity→points; default 10 for unknown). NEVER client-supplied. */
    points: integer("points").notNull(),
    /**
     * Which scoring REGIME produced the current `typecode`/`rarity`/`points`.
     * `points` is a re-derivable PROJECTION of (icao24 → reference tables →
     * scoring ladder), not an immutable fact — so we stamp the regime that
     * scored it. Bump `CURRENT_SCORING_VERSION` (catches/points.ts) whenever the
     * scoring LOGIC changes (the rarity→points ladder, the resolution chain, the
     * unknown floor); a `rescore` then finds every row scored under an older
     * regime and re-derives it. Reference-DATA growth (the registry learning a
     * new airframe) does NOT bump the version — those rows are found by their
     * still-null `rarity` instead. Existing rows default to 1 (the launch regime).
     */
    scoringVersion: integer("scoring_version").notNull().default(1),
    /**
     * Whether this was the OWNING DEVICE's first-ever catch of its resolved
     * typecode — earns a +50%-of-base bonus (applied by the ONE canonical
     * scorer). Computed SERVER-SIDE at upload (the ingest path checks "does this
     * device already hold a catch of this typecode?" before inserting), so it's
     * un-spoofable. FROZEN once written: a later re-score re-derives the base
     * (so the bonus floats with a re-tiering) but READS this flag rather than
     * recomputing it from history — deleting an earlier catch must NOT
     * retroactively promote a later one to "first". Existing rows default false:
     * the bonus is going-forward only (no historical first-of-type). A null
     * typecode (unresolved airframe) is never first-of-type — there's no type
     * identity to be first of.
     */
    firstOfType: boolean("first_of_type").notNull().default(false),
    /**
     * Pre-reveal bonus-round guess (game-layer PR1, migration 0006). The wire
     * carries the guess VALUE only — never a client verdict — and the server
     * verifies it against its own truth (registry typecode for "type", the
     * adsb.lol RouteResolver for "route") before freezing the outcome here.
     *
     * `guessKind` — "route" | "type" (plain text, not an enum: a future kind
     *   like "airline" must not need a migration). Null = no guess offered/made.
     * `guessValue` — the guessed ICAO airport ident or typecode, normalized
     *   uppercase (audit trail + per-device accuracy telemetry).
     * `guessCorrect` — the server's verdict, FROZEN like `first_of_type`: route
     *   truth is standing data and can drift after the fact, and re-verifying at
     *   rescore time could flip an honestly-earned bonus. Rescore READS this
     *   flag (the bonus AMOUNT floats with the re-derived base); it never
     *   re-verifies. Existing rows default false (no historical guesses).
     */
    guessKind: text("guess_kind"),
    guessValue: text("guess_value"),
    guessCorrect: boolean("guess_correct").notNull().default(false),
    /**
     * How many distinct airframes this device caught in the SAME shutter press
     * as this row, itself included (migration 0013, scoring v10). 1 = a lone
     * catch. Rows of one press share `caught_at` exactly (the app stamps one
     * instant on every row of a press), so the server derives this itself; the
     * wire carries no press size. Drives the multi-catch bonus in the ONE
     * canonical scorer. Kept current on INSERT (`reconcilePress` re-counts
     * the press and re-scores its rows when a sibling arrives). A rescore
     * re-counts too and RAISES a stale size (a press uploaded between the
     * migration and the v10 deploy, or one whose reconcile failed), but never
     * lowers one: a later delete of a sibling does not take the bonus back.
     */
    pressSize: integer("press_size").notNull().default(1),
    /**
     * Notable planes (migration 0014, scoring v11). Set at INSERT, and only
     * when the uploading app claimed the catch as notable (`notableClaim`,
     * which only 1.2.7+ sends, and only for a catch it showed as notable) AND
     * the airframe was in the notable directory (src/notable/) at that moment.
     * FROZEN like `first_of_type`: the scorer pays the bonus when
     * `notable_kind` is non-null and never asks the directory again, so a
     * later change to the list neither grants nor takes back a bonus, and
     * every catch made before 1.2.7 stays as it was (both columns null).
     * `notable_kind` is one of the six kinds in src/notable/mapping.ts (plain
     * text, like `guess_kind`); `notable_name` is the operator or owner, when
     * the list named one.
     */
    notableKind: text("notable_kind"),
    notableName: text("notable_name"),
    /** When the client says it was caught. */
    caughtAt: timestamp("caught_at", { withTimezone: true }).notNull(),
    observerLat: doublePrecision("observer_lat").notNull(),
    observerLon: doublePrecision("observer_lon").notNull(),
    /** Compass heading the user was facing (deg true), null if unknown. */
    headingDeg: doublePrecision("heading_deg"),
    /** Camera elevation above horizon (deg), null if unknown. */
    elevationDeg: doublePrecision("elevation_deg"),
    /** Reported heading accuracy (deg), widens the anti-cheat tolerance; null if unknown. */
    headingAccuracyDeg: doublePrecision("heading_accuracy_deg"),
    /**
     * Aircraft position is NULLABLE (made so in migration 0003): iOS `Catch`
     * rows recorded before WP 1.7 never stored the aircraft's position, and they
     * must still be backfillable to the leaderboard. A catch with a null aircraft
     * position skips angular validation → verdict "unverifiable" but is accepted
     * and scored normally (rarity comes from the icao24, not the position).
     */
    aircraftLat: doublePrecision("aircraft_lat"),
    aircraftLon: doublePrecision("aircraft_lon"),
    aircraftAltitudeMeters: doublePrecision("aircraft_altitude_meters"),
    /** Upstream position timestamp of the aircraft fix; null if unknown. */
    aircraftPositionTimestamp: timestamp("aircraft_position_timestamp", { withTimezone: true }),
    /** Instrumented anti-cheat verdict + reasons. Stored, never enforced. */
    validation: jsonb("validation"),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().default(sql`now()`),
  },
  (t) => ({
    byDevice: index("catches_device_idx").on(t.deviceId),
    byIcao: index("catches_icao_idx").on(t.icao24),
    /**
     * (device, caught_at) — the shape of every windowed per-device read: a
     * challenge's standings and catch logs (migration 0010), and the
     * leaderboard's week/month windows, which previously walked the device
     * index and filtered on caught_at.
     */
    byDeviceCaughtAt: index("catches_device_caught_idx").on(t.deviceId, t.caughtAt),
    /** Idempotency scope: one catchUuid per device (see column comment). */
    deviceCatchUuidUnique: uniqueIndex("catches_device_catch_uuid_unique").on(
      t.deviceId,
      t.catchUuid,
    ),
  }),
);

/**
 * Weekly champions (dynamic leaderboards PR1, migration 0007).
 *
 * One row per (closed week, champion device). Weeks are CALENDAR weeks that
 * start Monday 00:00 US Eastern (00:00 UTC up to the week of 2026-12-14, see
 * `identity/windows.ts`); `week_start` is that Monday's date. Rows are
 * written by the DECIDE-ON-READ path (`CatchStore.ensureWeeksDecided`): the
 * first `window=week` leaderboard request after a week closes computes that
 * week's top in-window points and freezes the champion(s) here. Design calls
 * (Noah, 2026-07-09, all locked):
 *
 *   - NO winner floor — whoever is #1 when the week closes is champion, even
 *     with a single 10-point catch. A week with ZERO catches has no champion
 *     (no rows), which is the only champion-less case.
 *   - SHARED crowns — if N devices tie on points, ALL N get a row (the
 *     composite PK is what makes that representable), and each row counts
 *     toward that device's weekly-win total (the PR3 trophy).
 *   - Champions are decided by POINTS ONLY. The display leaderboard's
 *     registration-time tie-break orders rows on screen; it does NOT break
 *     champion ties.
 *
 * `points`/`catches` are frozen AT DECIDE TIME (they're the record of the win,
 * not a live projection — a later rescore does not rewrite history), and
 * `decided_at` records when the lazy decide actually ran (audit: it can be
 * days after the boundary if nobody opened the board).
 */
export const weeklyChampions = pgTable(
  "weekly_champions",
  {
    /** The Monday the won week STARTED on. */
    weekStart: date("week_start").notNull(),
    deviceId: uuid("device_id")
      .notNull()
      .references(() => devices.id),
    /** The device's total in-week points at decide time. */
    points: integer("points").notNull(),
    /** The device's in-week catch count at decide time. */
    catches: integer("catches").notNull(),
    /** When the decide-on-read pass froze this row. */
    decidedAt: timestamp("decided_at", { withTimezone: true }).notNull(),
  },
  (t) => ({
    /** Composite PK: one crown per device per week; N rows on a shared crown. */
    pk: primaryKey({ columns: [t.weekStart, t.deviceId] }),
  }),
);

/**
 * Monthly champions.
 *
 * Mirrors `weekly_champions`, using calendar-month boundaries (the first day
 * of the month at 00:00 US Eastern; 00:00 UTC up to December 2026). The first
 * leaderboard read after a month closes
 * freezes every points-tied winner, so later rescoring cannot rewrite a crown
 * somebody has already seen.
 */
export const monthlyChampions = pgTable(
  "monthly_champions",
  {
    /** The first day of the won month. */
    monthStart: date("month_start").notNull(),
    deviceId: uuid("device_id")
      .notNull()
      .references(() => devices.id),
    points: integer("points").notNull(),
    catches: integer("catches").notNull(),
    decidedAt: timestamp("decided_at", { withTimezone: true }).notNull(),
  },
  (t) => ({
    /** Shared crowns are one row per tied device. */
    pk: primaryKey({ columns: [t.monthStart, t.deviceId] }),
  }),
);

/**
 * All-time-topper ledger (dynamic leaderboards PR1, migration 0007).
 *
 * One row per device that has EVER held all-time #1 — the data behind the
 * "topped the all-time board" trophy (PR3). Append-only by construction:
 * every code path that computes the all-time #1 (a `window=all` leaderboard
 * request, and the week-decide pass) upserts the current #1 with
 * ON CONFLICT DO NOTHING, so `first_topped_at` keeps the FIRST sighting and a
 * device can never lose the flag. #1 here means the same total order the
 * board uses (points DESC, created_at ASC, id ASC) over ALL devices —
 * handle-less devices occupy real ranks and CAN top the board.
 */
export const alltimeToppers = pgTable("alltime_toppers", {
  deviceId: uuid("device_id")
    .primaryKey()
    .references(() => devices.id),
  /** When this device was FIRST observed at all-time #1. */
  firstToppedAt: timestamp("first_topped_at", { withTimezone: true }).notNull(),
});

/**
 * Challenges (Challenges v1, migration 0010 — spec docs/reviews/2026-09-15-challenges-v1-spec.html).
 *
 * A challenge is a WINDOW plus a SCORER. `kind` is the quest seam (spec D18):
 * v1 writes only `'private'` (an invite-code race scored by summed standard
 * points); a later public quest carries `kind = 'quest'`, a null `code`, and an
 * objective. Status is never stored — it is derived from the timestamps
 * (`cancelledAt` → cancelled; before `startsAt` → upcoming; before `endsAt` →
 * live; after → finished) so a clock is the only input.
 *
 * `finalizedAt`/`outcome` are written by the DECIDE-ON-READ path (the first
 * read after `endsAt`), the same pattern as weekly champions: results are
 * frozen into `challenge_results` in one transaction so a later rescore never
 * rewrites a placement somebody has already seen.
 */
export const challenges = pgTable(
  "challenges",
  {
    id: uuid("id").primaryKey().defaultRandom(),
    /** 'private' (v1) | 'quest' (future). Plain text, not an enum — no migration per kind. */
    kind: text("kind").notNull().default("private"),
    /** Invite code: 6 chars (8 on older ones) from an unambiguous alphabet.
     *  Null for a future public quest. */
    code: text("code").unique(),
    /** Creator-chosen display name (3–24 chars, profanity-checked). */
    name: text("name").notNull(),
    creatorDeviceId: uuid("creator_device_id")
      .notNull()
      .references(() => devices.id),
    startsAt: timestamp("starts_at", { withTimezone: true }).notNull(),
    endsAt: timestamp("ends_at", { withTimezone: true }).notNull(),
    /** '1h' | '24h' | '3d' | '7d' — the preset that produced endsAt, for display. */
    durationPreset: text("duration_preset").notNull(),
    maxParticipants: integer("max_participants").notNull().default(10),
    /** Creator cancellation (allowed only before startsAt). Null = not cancelled. */
    cancelledAt: timestamp("cancelled_at", { withTimezone: true }),
    /** When the decide-on-read pass froze the results. Null = not yet finalized. */
    finalizedAt: timestamp("finalized_at", { withTimezone: true }),
    /** null | 'decided' | 'no_contest' — set together with finalizedAt. */
    outcome: text("outcome"),
    createdAt: timestamp("created_at", { withTimezone: true }).notNull().default(sql`now()`),
  },
  (t) => ({
    byCreator: index("challenges_creator_idx").on(t.creatorDeviceId),
    /**
     * "Ended but not yet frozen". There is NO sweep job — finalization is
     * lazy (the first read after `endsAt` freezes the results); this index
     * serves the predicate that read uses, notably `listForDevice`'s
     * due-but-unfinalized lookup.
     */
    pendingFinalize: index("challenges_pending_finalize_idx")
      .on(t.endsAt)
      .where(sql`${t.finalizedAt} is null`),
  }),
);

/**
 * "I'm in." One row per (challenge, device). `leftAt` non-null = left (the
 * row is kept so a rejoin is an UPDATE back to null and history stays
 * auditable). `joinedAsNewDevice` is the growth attribution flag (spec D19):
 * true when the device registered within 7 days of joining and had never
 * joined a challenge before.
 */
export const challengeParticipants = pgTable(
  "challenge_participants",
  {
    challengeId: uuid("challenge_id")
      .notNull()
      .references(() => challenges.id),
    deviceId: uuid("device_id")
      .notNull()
      .references(() => devices.id),
    joinedAt: timestamp("joined_at", { withTimezone: true }).notNull(),
    leftAt: timestamp("left_at", { withTimezone: true }),
    joinedAsNewDevice: boolean("joined_as_new_device").notNull().default(false),
    /**
     * The placement this participant held the LAST time standings were
     * evaluated (migration 0011). This is the memory the "someone passed you"
     * push is derived from: a catch upload re-evaluates the live standings and
     * anyone whose new placement is numerically WORSE than this value was
     * overtaken. Seeded at join (and at create, for the creator) from the
     * standings at that moment — 1 when alone — so the first evaluation after
     * joining compares against something real rather than firing on null.
     *
     * Null means "never evaluated": never a notification, only a seed.
     */
    lastPlacement: integer("last_placement"),
    /**
     * When this participant was last told they'd been passed, in THIS
     * challenge. The 30-minute cooldown is read off this column, so a
     * back-and-forth race can't turn into a notification storm. Null = never
     * notified.
     */
    overtakenNotifiedAt: timestamp("overtaken_notified_at", { withTimezone: true }),
  },
  (t) => ({
    pk: primaryKey({ columns: [t.challengeId, t.deviceId] }),
    /** "Which challenges am I in?" — the hub's list read. */
    byDeviceActive: index("challenge_participants_device_active_idx")
      .on(t.deviceId)
      .where(sql`${t.leftAt} is null`),
  }),
);

/**
 * Frozen results, written once at finalization. `placement` is competition
 * ranking (1, 1, 3 — ties share, the next placement is skipped); everyone at
 * placement 1 is a winner. `rarityBreakdown` is `{ "<tier>": count }`.
 */
export const challengeResults = pgTable(
  "challenge_results",
  {
    challengeId: uuid("challenge_id")
      .notNull()
      .references(() => challenges.id),
    deviceId: uuid("device_id")
      .notNull()
      .references(() => devices.id),
    placement: integer("placement").notNull(),
    points: integer("points").notNull(),
    catches: integer("catches").notNull(),
    rarityBreakdown: jsonb("rarity_breakdown").notNull(),
  },
  (t) => ({
    pk: primaryKey({ columns: [t.challengeId, t.deviceId] }),
  }),
);

/**
 * Operator-declared "forgiven days" for catch streaks (migration 0012).
 *
 * Streaks are computed entirely on the phone; the server has no streak concept.
 * This table is only a public list the app fetches (GET /v1/streak-forgiveness)
 * and applies locally: a missed catch on a forgiven day does not break a
 * streak. `day` is a ZONE-FREE "yyyy-MM-dd" label that each phone reads as its
 * own local calendar day — which is why it is text and not a `date` or a
 * timestamp: there is no instant to store, and a driver that helpfully turned
 * it into a Date would invent one.
 *
 * Written only by `src/tools/forgive-streak-day.ts` (`npm run streak:forgive`).
 * Nothing in the request path writes it.
 */
export const streakForgiveness = pgTable("streak_forgiveness", {
  /** "yyyy-MM-dd", zone-free. Natural PK: one row per forgiven day. */
  day: text("day").primaryKey(),
  /** Short user-facing phrase shown by the app, e.g. "FAA ground stop". */
  reason: text("reason").notNull(),
  createdAt: timestamp("created_at", { withTimezone: true }).notNull().default(sql`now()`),
});
