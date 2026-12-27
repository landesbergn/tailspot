/**
 * Catch re-scoring (the lever behind the "points are a re-derivable projection"
 * pattern).
 *
 * `points`/`rarity`/`typecode` on a catch are NOT immutable facts — they're a
 * projection of (icao24 → registry/typecodes reference tables → scoring ladder).
 * That projection goes stale two ways:
 *
 *   1. Reference DATA grows. The registry learns an airframe it didn't know at
 *      upload time (e.g. a foreign widebody added after the US-only seed), so a
 *      catch frozen at the unknown floor (10) can now resolve to its real tier.
 *      These rows are found by their still-null `rarity`.
 *   2. Scoring LOGIC changes. The rarity→points ladder or the resolution chain
 *      is reworked and `CURRENT_SCORING_VERSION` is bumped. Older-regime rows are
 *      found by `scoringVersion < CURRENT_SCORING_VERSION`.
 *
 * `rescoreCatches` re-runs the ONE canonical scorer (`scoreResolved`, the
 * arithmetic behind the upload path's `CatchStore.scoreCatch`) over the affected rows and rewrites their
 * projection, stamping the current regime. It is:
 *   - IDEMPOTENT — a second run over settled data changes nothing.
 *   - DRY-RUNNABLE — `{ dryRun: true }` computes the full delta and writes nothing,
 *     so a public-leaderboard re-score's blast radius is reviewable before it lands.
 *   - BATCHED — resolves each (icao24, first-of-type, guess, guess-era,
 *     press-size) variant once, writes once per variant (the first-of-type and
 *     correct-guess bonuses float with the re-derived base, so two catches of
 *     one airframe can land on different points; the guess ERA — the row's
 *     caughtAt vs. the 2026-08-13 route re-balance cutover — keeps
 *     pre-cutover route guesses at their legacy +10% forever).
 *
 * NOTABLE PLANES (scoring v11). Read like the other flags: a row whose
 * `notable_kind` was frozen at upload keeps its bonus, every other row gets
 * none. The script never consults the notable directory, so a rescore
 * cannot hand the bonus to a past catch or take one back.
 *
 * DATED REGISTRY ENTRIES (scoring v15). Each row resolves through the
 * registry entry that covered its own `caught_at` (src/registry/entries.ts),
 * so a hex that moved to another aircraft never re-types the catches made
 * before the move, and the memo key carries the covering entry.
 *
 * Run as a script:  npm run rescore -- [--all] [--dry-run]
 *   (default targets only stale rows: unresolved OR older-regime.)
 * After a registry CORRECTION:
 *   npm run rescore -- --icao24 a,b,c [--icao24-file hexes.txt] [--refreeze-first-of-type] [--dry-run]
 *   (every catch of those hexes, whatever its staleness; the refreeze puts the
 *   first-of-type flags right for the (device, type) pairs those catches
 *   touch — see `refreezeFirstOfType`.)
 */

import { readFileSync } from "node:fs";
import { eq, inArray, isNull, lt, or, sql } from "drizzle-orm";
import { type Database, closeDb, getDb } from "../db/client.js";
import { catches, registry, type registryHistory, typecodes } from "../db/schema.js";
import {
  type GuessVerdict,
  type RarityResolution,
  type ScoredCatch,
  finishResolution,
  scoreResolved,
} from "../identity/store.js";
import { type Tx, coveringHistory, loadHistory } from "../registry/entries.js";
import { isLegendaryCallsign } from "./legendaryAirframes.js";
import { CURRENT_SCORING_VERSION, ROUTE_GUESS_REBALANCE_CUTOVER, isGuessKind } from "./points.js";

export interface RescoreOptions {
  /** Re-score EVERY catch, not just the stale set. Default false. */
  all?: boolean;
  /** Compute the delta and report it, but write NOTHING. Default false. */
  dryRun?: boolean;
  /**
   * Re-score every catch of these hexes (lowercase icao24), whatever their
   * staleness: the follow-up to a registry CORRECTION (src/registry/entries.ts).
   * Not combinable with `all`.
   */
  icao24s?: readonly string[];
  /**
   * Corrections only (requires `icao24s`): after re-deriving typecodes, put
   * the frozen `first_of_type` flags right for every (device, typecode) pair
   * the targeted catches touch (stored or re-derived type), and re-score the
   * rows whose flag moved. See `refreezeFirstOfType` below for the rule. The
   * default rescore and `all` never recompute a flag.
   */
  refreezeFirstOfType?: boolean;
  /**
   * Re-score exactly these catches (by id) and no others. `registry:undo`
   * uses it for the catches it could not put back from the log. Not
   * combinable with `all`, `icao24s` or `refreezeFirstOfType`.
   */
  catchIds?: readonly string[];
  /**
   * Record every catch this run writes in `registry_catch_log` under this
   * run id, with its projection before and after, in the same transaction as
   * the write. The registry importer passes its run id so `registry:undo` can
   * put the catches back exactly. Nothing is logged on a dry run.
   */
  logWritesAs?: string;
}

/** One plane whose catches change tier (targeted runs only), for the import's report. */
export interface PlaneTierMove {
  icao24: string;
  /** Stored type and tier before ("unknown" tier when null). */
  typecodeFrom: string | null;
  from: string;
  typecodeTo: string | null;
  to: string;
  catches: number;
  devices: number;
  pointsDelta: number;
}

/** One rarity movement, aggregated across the catches that made it. */
export interface RarityTransition {
  /** As-stored tier before re-scoring ("unknown" when null). */
  from: string;
  /** Re-resolved tier ("unknown" when still null). */
  to: string;
  /** How many catches made this exact move. */
  catches: number;
  /** Total points delta across those catches (can be negative on a downward rebalance). */
  pointsDelta: number;
}

/** One first-of-type flag the refreeze moved. */
export interface FlagMove {
  catchId: string;
  deviceId: string;
  icao24: string;
  /** The row's typecode after this run (the type the flag is first of). */
  typecode: string | null;
  from: boolean;
  to: boolean;
  /** What the flag alone is worth on this row now: + when granted, - when cleared. */
  pointsDelta: number;
}

/** A catch whose stored typecode the refreeze rewrote as a side effect. */
export interface TypeChange {
  catchId: string;
  icao24: string;
  from: string | null;
  to: string | null;
}

export interface RescoreReport {
  /** Catches considered (the stale set, all, or the targeted hexes; plus any
   *  other catch whose first-of-type flag the refreeze moved). */
  scanned: number;
  /** Distinct airframes (icao24s) among the scanned catches. */
  distinctIcaos: number;
  /** Catches whose typecode/rarity/points actually changed. */
  changed: number;
  /** Catches written (changed projection OR a version-only restamp). */
  written: number;
  /** Summed `points` over `scanned`, before and after. */
  pointsBefore: number;
  pointsAfter: number;
  /** Rarity movements, most catches first. Excludes no-op (from === to) moves. */
  transitions: RarityTransition[];
  /**
   * Per plane, the catches that change TIER, largest loss first. Filled on a
   * targeted run (`icao24s`) only; empty for the default run and `all`.
   */
  tierMoves: PlaneTierMove[];
  /** First-of-type flags moved by `refreezeFirstOfType` (empty otherwise). */
  flagMoves: FlagMove[];
  /**
   * Catches of hexes OUTSIDE `icao24s` that the refreeze wrote (their flag
   * moved) and whose stored type was stale: they land with the re-derived
   * type, which is also the type the flag decision used.
   */
  outOfScopeTypeChanges: TypeChange[];
  /** False on a dry run — the report reflects what WOULD change. */
  applied: boolean;
}

const tierLabel = (r: string | null): string => r ?? "unknown";

/**
 * Re-derive catch scoring for the target set and (unless dry-run) persist it.
 * Pure-ish: all DB access goes through `db`; the only "logic" is the canonical
 * scorer, shared with upload.
 */
/** Hexes, devices or typecodes per `IN (...)` list of a bulk read. */
const IN_CHUNK = 1000;
/** Catch rows per UPDATE of the apply. */
const WRITE_BATCH = 500;

export async function rescoreCatches(
  handle: Database | Tx,
  opts: RescoreOptions = {},
): Promise<RescoreReport> {
  // A transaction handle is accepted so a caller (the registry importer) can
  // run the re-score inside its own transaction: the apply below then nests
  // as a SAVEPOINT (Drizzle does that on postgres-js and PGlite alike), and a
  // rollback of the caller's transaction takes the re-score with it. That is
  // how the importer's dry run reports the exact effect without a second path.
  const db = handle as Database;
  if (opts.all && opts.icao24s) throw new Error("rescore: `all` and `icao24s` are exclusive");
  if (opts.refreezeFirstOfType && !opts.icao24s) {
    throw new Error("rescore: `refreezeFirstOfType` needs `icao24s` (it is for corrections)");
  }
  if (opts.catchIds && (opts.all || opts.icao24s || opts.refreezeFirstOfType)) {
    throw new Error("rescore: `catchIds` cannot be combined with another target or the refreeze");
  }
  const targetIcaos = opts.icao24s
    ? [...new Set(opts.icao24s.map((h) => h.trim().toLowerCase()).filter((h) => h !== ""))]
    : undefined;

  // Target rows. Default = stale: unresolved (`rarity IS NULL`, may now resolve)
  // OR scored under an older regime (`scoringVersion < CURRENT`). `--all` forces
  // the whole table (e.g. to verify a no-op, or a belt-and-suspenders sweep).
  // `icao24s` takes every catch of those hexes (after a registry correction).
  const columns = {
    id: catches.id,
    deviceId: catches.deviceId,
    icao24: catches.icao24,
    callsign: catches.callsign,
    typecode: catches.typecode,
    rarity: catches.rarity,
    points: catches.points,
    scoringVersion: catches.scoringVersion,
    firstOfType: catches.firstOfType,
    pressSize: catches.pressSize,
    guessKind: catches.guessKind,
    guessCorrect: catches.guessCorrect,
    notableKind: catches.notableKind,
    caughtAt: catches.caughtAt,
    createdAt: catches.createdAt,
  };
  const baseSelect = db.select(columns).from(catches);
  const targeted = async () => {
    // Chunked: one bound parameter per hex, and postgres.js allows 65,535.
    const out: Awaited<typeof baseSelect> = [];
    for (let i = 0; i < (targetIcaos?.length ?? 0); i += IN_CHUNK) {
      const chunk = (targetIcaos ?? []).slice(i, i + IN_CHUNK);
      out.push(...(await db.select(columns).from(catches).where(inArray(catches.icao24, chunk))));
    }
    return out;
  };
  const byId = async () => {
    const ids = [...new Set(opts.catchIds ?? [])];
    const out: Awaited<typeof baseSelect> = [];
    for (let i = 0; i < ids.length; i += IN_CHUNK) {
      const chunk = ids.slice(i, i + IN_CHUNK);
      out.push(...(await db.select(columns).from(catches).where(inArray(catches.id, chunk))));
    }
    return out;
  };
  const rows = opts.catchIds
    ? await byId()
    : targetIcaos
      ? await targeted()
      : opts.all
        ? await baseSelect
        : await baseSelect.where(
            or(isNull(catches.rarity), lt(catches.scoringVersion, CURRENT_SCORING_VERSION)),
          );

  const report: RescoreReport = {
    scanned: rows.length,
    distinctIcaos: 0,
    changed: 0,
    written: 0,
    pointsBefore: 0,
    pointsAfter: 0,
    transitions: [],
    tierMoves: [],
    flagMoves: [],
    outOfScopeTypeChanges: [],
    applied: !opts.dryRun,
  };
  if (rows.length === 0) return report;
  type RescoreRow = (typeof rows)[number];

  // Press sizes are normally frozen (counted at insert, backfilled by
  // migration 0013), but two kinds of row miss that count: a press uploaded
  // between the migration and the deploy of the v10 server, and one whose
  // insert-time `reconcilePress` failed. Re-count every press here and RAISE a
  // stale size (never lower: a deleted sibling keeps the survivor's bonus), so
  // the dry-run shows the delta and the apply writes the size with the points.
  // A targeted run only needs the presses of its rows' devices (the refreeze
  // adds rows of the same devices, never of others).
  // (`catchIds` is scoped the same way: only its rows' devices and hexes.)
  const scoped = targetIcaos !== undefined || opts.catchIds !== undefined;
  const rowDevices = scoped ? [...new Set(rows.map((r) => r.deviceId))] : [];
  const pressCount = db
    .select({
      deviceId: catches.deviceId,
      caughtAt: catches.caughtAt,
      n: sql<number>`count(distinct ${catches.icao24})::integer`,
    })
    .from(catches);
  const counted = await (scoped && rowDevices.length <= IN_CHUNK
    ? pressCount.where(inArray(catches.deviceId, rowDevices))
    : pressCount
  )
    .groupBy(catches.deviceId, catches.caughtAt)
    .having(sql`count(distinct ${catches.icao24}) >= 2`);
  const pressKey = (deviceId: string, caughtAt: Date) => `${deviceId}:${caughtAt.getTime()}`;
  const countedSize = new Map(counted.map((p) => [pressKey(p.deviceId, p.caughtAt), p.n]));
  const raisePress = (row: RescoreRow) => {
    const n = countedSize.get(pressKey(row.deviceId, row.caughtAt));
    if (n !== undefined && n > row.pressSize) row.pressSize = n;
  };
  for (const row of rows) raisePress(row);

  // Dated registry entries (scoring v15): a row resolves through the entry
  // that covered its own `caught_at`. Preload the history once (only the
  // targeted hexes when there are any; the table is small otherwise) and key
  // the memo by the covering entry, so two catches of one hex on either side
  // of a change never share a score.
  //
  // Resolution is done in memory, from three bulk reads (the history rows,
  // the current `registry` typecode of each hex, the rarity of each typecode),
  // each in chunks of IN_CHUNK. The number of queries depends on the number
  // of chunks, never on the number of catches: one query per catch made a
  // first import hold its row locks for minutes over a proxied connection.
  // `resolveRow` applies the same rule as `DrizzleCatchStore.resolveRarity`
  // (covering history row with the smallest `valid_to`, else the current
  // row; then `finishResolution`).
  type HistoryRow = typeof registryHistory.$inferSelect;
  const history = new Map<string, HistoryRow[]>();
  if (!scoped) for (const [hex, list] of await loadHistory(db)) history.set(hex, list);
  const currentType = new Map<string, string | null>();
  const typeRarity = new Map<string, string | null>();
  const loadedHexes = new Set<string>();
  const ensureHexes = async (hexes: Iterable<string>) => {
    const fresh = [...new Set(hexes)].filter((h) => !loadedHexes.has(h));
    for (const h of fresh) loadedHexes.add(h);
    const wanted = new Set<string>();
    for (let i = 0; i < fresh.length; i += IN_CHUNK) {
      const chunk = fresh.slice(i, i + IN_CHUNK);
      if (scoped) {
        for (const [hex, list] of await loadHistory(db, chunk)) history.set(hex, list);
      }
      const current = await db
        .select({ icao24: registry.icao24, typecode: registry.typecode })
        .from(registry)
        .where(inArray(registry.icao24, chunk));
      for (const r of current) currentType.set(r.icao24, r.typecode);
      for (const hex of chunk) {
        const tc = currentType.get(hex);
        if (tc) wanted.add(tc);
        for (const h of history.get(hex) ?? []) if (h.typecode) wanted.add(h.typecode);
      }
    }
    const missing = [...wanted].filter((tc) => !typeRarity.has(tc));
    for (let i = 0; i < missing.length; i += IN_CHUNK) {
      const chunk = missing.slice(i, i + IN_CHUNK);
      const found = await db
        .select({ typecode: typecodes.typecode, rarity: typecodes.rarity })
        .from(typecodes)
        .where(inArray(typecodes.typecode, chunk));
      for (const tc of chunk) typeRarity.set(tc, null);
      for (const r of found) typeRarity.set(r.typecode, r.rarity);
    }
  };
  await ensureHexes(rows.map((r) => r.icao24));
  const resolveRow = (row: RescoreRow): RarityResolution => {
    const past = coveringHistory(history.get(row.icao24), row.caughtAt);
    const typecode = (past ? past.typecode : currentType.get(row.icao24)) ?? null;
    return finishResolution(
      row.icao24,
      typecode,
      typecode === null ? null : (typeRarity.get(typecode) ?? null),
    );
  };
  const entryKey = (row: RescoreRow) =>
    coveringHistory(history.get(row.icao24), row.caughtAt)?.id ?? "current";

  // Resolve+score each distinct (airframe, entry, first-of-type, guess, era) variant ONCE.
  // The resolution (hex → typecode → rarity) depends only on the icao24 and
  // its covering entry, but the FINAL points also depend on the row's FROZEN `firstOfType`
  // flag and its FROZEN guess verdict (`guess_kind`/`guess_correct`) — both
  // bonuses float with the re-derived base while the VERDICTS stay frozen
  // (re-score reads the flags, it never recomputes them: a deleted earlier
  // catch must not shift first-of-type, and drifted route standing data must
  // not flip an honestly-earned guess). Keying by the variant keeps scorer
  // calls bounded per airframe while still feeding the STORED flags through
  // the ONE canonical scorer.
  // The frozen guess verdict off a row; undefined when the row has no guess.
  // (A non-guess-kind string in guess_kind can't score — treat it as no guess.)
  const rowGuess = (row: RescoreRow): GuessVerdict | undefined =>
    isGuessKind(row.guessKind) ? { kind: row.guessKind, correct: row.guessCorrect } : undefined;
  // The row's guess-bonus era: which side of the 2026-08-13 route re-balance
  // cutover it was caught on. Part of the memo key — two rows of the SAME
  // airframe with the SAME correct route guess score differently across the
  // cutover, and a shared cache entry would silently lift (or clip) one era.
  const guessEra = (row: RescoreRow) =>
    row.caughtAt < ROUTE_GUESS_REBALANCE_CUTOVER ? "pre" : "post";
  const scoreKey = (row: RescoreRow, firstOfType = row.firstOfType) => {
    const guess = rowGuess(row);
    const guessPart = guess ? `${guess.kind}:${guess.correct ? 1 : 0}:${guessEra(row)}` : "-";
    // `press_size` is read like the flags (counted at insert, backfilled by
    // migration 0013, raised above when a press was missed): two rows of one airframe score differently when one
    // was a lone catch and the other half of a double.
    // `notable_kind` is frozen at upload and read the same way.
    // The row's own callsign can make it Legendary (Air Force Two, v14), so
    // two rows of one airframe score differently when only one flew as AF2.
    return `${row.icao24}:${entryKey(row)}:${firstOfType ? 1 : 0}:${guessPart}:${row.pressSize}:${row.notableKind === null ? 0 : 1}:${isLegendaryCallsign(row.callsign) ? 1 : 0}`;
  };
  const scoredByKey = new Map<string, ScoredCatch>();
  const scoreRow = (row: RescoreRow, firstOfType = row.firstOfType) => {
    const key = scoreKey(row, firstOfType);
    let scored = scoredByKey.get(key);
    if (!scored) {
      scored = scoreResolved(resolveRow(row), {
        firstOfType,
        guess: rowGuess(row),
        caughtAt: row.caughtAt,
        pressSize: row.pressSize,
        notable: row.notableKind !== null,
        callsign: row.callsign,
      });
      scoredByKey.set(key, scored);
    }
    return scored;
  };
  for (const row of rows) scoreRow(row);

  // First-of-type refreeze (corrections only). Moves flags on the in-scope
  // rows and on other catches of the affected (device, type) pairs; every
  // moved row is (re)scored with its new flag below.
  const flagMoved = new Map<string, boolean>(); // id → the flag's ORIGINAL value
  if (opts.refreezeFirstOfType) {
    // Catches of other hexes join the decision, so their history is loaded
    // too: each is grouped by its RE-DERIVED type (the type it is written
    // with if its flag moves), never its stored one.
    const rederive = (row: RescoreRow): string | null => resolveRow(row).typecode;
    const moves = await refreezeFirstOfType(db, rows, rederive, async (deviceIds) => {
      const loaded: RescoreRow[] = [];
      for (let i = 0; i < deviceIds.length; i += IN_CHUNK) {
        loaded.push(
          ...(await db
            .select(columns)
            .from(catches)
            .where(inArray(catches.deviceId, deviceIds.slice(i, i + IN_CHUNK)))),
        );
      }
      // Loaded before `rederive` sees any of these rows.
      await ensureHexes(loaded.map((r) => r.icao24));
      return loaded;
    });
    const inScope = new Set(rows.map((r) => r.id));
    for (const { row, to } of moves) {
      const outOfScope = !inScope.has(row.id);
      if (outOfScope) {
        raisePress(row);
        rows.push(row);
        inScope.add(row.id);
      }
      const before = scoreRow(row, row.firstOfType);
      const after = scoreRow(row, to);
      flagMoved.set(row.id, row.firstOfType);
      report.flagMoves.push({
        catchId: row.id,
        deviceId: row.deviceId,
        icao24: row.icao24,
        typecode: after.typecode,
        from: row.firstOfType,
        to,
        pointsDelta: after.points - before.points,
      });
      // A catch of another hex, written because its flag moved, lands with
      // its re-derived type. That is a correct heal, but never a silent one.
      if (outOfScope && after.typecode !== row.typecode) {
        report.outOfScopeTypeChanges.push({
          catchId: row.id,
          icao24: row.icao24,
          from: row.typecode,
          to: after.typecode,
        });
      }
      row.firstOfType = to;
    }
    report.scanned = rows.length;
  }

  report.distinctIcaos = new Set(rows.map((r) => r.icao24)).size;

  // Tally deltas + bucket the ids that need a write, grouped by the score
  // variant: rows sharing it get the same new projection → one UPDATE per
  // group. (`firstOfType` and the guess columns are frozen — read above,
  // never written below, except a flag the refreeze moved.)
  const transitions = new Map<string, RarityTransition>();
  const tierMoves = new Map<string, { move: PlaneTierMove; devices: Set<string> }>();
  const writes = new Map<string, { score: ScoredCatch; ids: string[] }>();
  for (const row of rows) {
    const scored = scoredByKey.get(scoreKey(row));
    if (!scored) continue; // unreachable — every variant was resolved above
    report.pointsBefore += row.points;
    report.pointsAfter += scored.points;

    const projectionChanged =
      scored.points !== row.points ||
      scored.rarity !== row.rarity ||
      scored.typecode !== row.typecode;
    const needsRestamp = row.scoringVersion !== scored.scoringVersion;

    if (projectionChanged) {
      report.changed += 1;
      const key = `${tierLabel(row.rarity)}→${tierLabel(scored.rarity)}`;
      const t = transitions.get(key) ?? {
        from: tierLabel(row.rarity),
        to: tierLabel(scored.rarity),
        catches: 0,
        pointsDelta: 0,
      };
      t.catches += 1;
      t.pointsDelta += scored.points - row.points;
      transitions.set(key, t);
      if (targetIcaos && t.from !== t.to) {
        const moveKey = `${row.icao24}:${row.typecode}:${key}`;
        const m = tierMoves.get(moveKey) ?? {
          move: {
            icao24: row.icao24,
            typecodeFrom: row.typecode,
            from: t.from,
            typecodeTo: scored.typecode,
            to: t.to,
            catches: 0,
            devices: 0,
            pointsDelta: 0,
          },
          devices: new Set<string>(),
        };
        m.move.catches += 1;
        m.move.pointsDelta += scored.points - row.points;
        m.devices.add(row.deviceId);
        m.move.devices = m.devices.size;
        tierMoves.set(moveKey, m);
      }
    }

    if (projectionChanged || needsRestamp || flagMoved.has(row.id)) {
      const writeKey = scoreKey(row);
      const bucket = writes.get(writeKey) ?? { score: scored, ids: [] };
      bucket.ids.push(row.id);
      writes.set(writeKey, bucket);
    }
  }
  report.written = [...writes.values()].reduce((n, b) => n + b.ids.length, 0);
  report.transitions = [...transitions.values()].sort((a, b) => b.catches - a.catches);
  report.tierMoves = [...tierMoves.values()]
    .map((m) => m.move)
    .sort((a, b) => a.pointsDelta - b.pointsDelta || (a.icao24 < b.icao24 ? -1 : 1));

  if (opts.dryRun) return report;

  // Apply: UPDATE ... FROM (VALUES ...) in batches of WRITE_BATCH rows, all
  // within a single transaction so a re-score is all-or-nothing. The number
  // of statements depends on the number of rows written, not on how many
  // score variants they fall into.
  const flat = [...writes.values()].flatMap(({ score, ids }) => ids.map((id) => ({ id, score })));
  // Only the refreeze ever writes the flag (the variant's flag IS the row's
  // new flag); every other mode leaves the column alone.
  const flagSet = opts.refreezeFirstOfType ? sql`, first_of_type = v.first_of_type` : sql``;
  await db.transaction(async (tx) => {
    for (let i = 0; i < flat.length; i += WRITE_BATCH) {
      const values = sql.join(
        flat
          .slice(i, i + WRITE_BATCH)
          .map(
            ({ id, score }) =>
              sql`(${id}::uuid, ${score.typecode}::text, ${score.rarity}::text, ${score.points}::integer, ${score.scoringVersion}::integer, ${score.pressSize}::integer, ${score.firstOfType}::boolean)`,
          ),
        sql`, `,
      );
      if (opts.logWritesAs) {
        // Before the write, so `c` still holds what the run found.
        const newFlag = opts.refreezeFirstOfType ? sql`v.first_of_type` : sql`c.first_of_type`;
        await tx.execute(sql`
          insert into registry_catch_log (run_id, catch_id, before, after)
          select ${opts.logWritesAs}, c.id,
            jsonb_build_object('typecode', c.typecode, 'rarity', c.rarity, 'points', c.points,
              'scoringVersion', c.scoring_version, 'pressSize', c.press_size,
              'firstOfType', c.first_of_type),
            jsonb_build_object('typecode', v.typecode, 'rarity', v.rarity, 'points', v.points,
              'scoringVersion', v.scoring_version, 'pressSize', v.press_size,
              'firstOfType', ${newFlag})
          from catches c
          join (values ${values}) as v(id, typecode, rarity, points, scoring_version, press_size, first_of_type)
            on c.id = v.id`);
      }
      await tx.execute(sql`
        update catches as c set
          typecode = v.typecode,
          rarity = v.rarity,
          points = v.points,
          scoring_version = v.scoring_version,
          press_size = v.press_size${flagSet}
        from (values ${values}) as v(id, typecode, rarity, points, scoring_version, press_size, first_of_type)
        where c.id = v.id`);
    }
  });

  return report;
}

/**
 * The first-of-type refreeze (corrections only). `first_of_type` is frozen at
 * upload per (device, server typecode). A correction that moves a hex's
 * catches from type A to type B leaves the flags wrong on both sides: the
 * device's first real B may have no flag, and the flag may sit on a catch
 * that left A.
 *
 * The pairs in scope: for EVERY catch of the targeted hexes, (device, stored
 * type) and (device, re-derived type), whether or not they differ. So the
 * refreeze still finds the pairs when something already wrote the corrected
 * type (a plain `--icao24` rescore, `reconcilePress`, a guess re-credit), and
 * a second run changes nothing.
 *
 * For each pair, over ALL the device's catches whose RE-DERIVED type is that
 * type (any hex), ordered by created_at, caught_at, id: the flag belongs on
 * the earliest catch whose created_at is not earlier than the floor (the
 * earliest created_at of any flagged catch in the whole table, since
 * first-of-type started going forward); every other catch of the pair is
 * unflagged. If no catch qualifies, or no catch in the table is flagged,
 * nobody is flagged.
 *
 * A catch whose re-derived type is null is never first of anything: it loses
 * its flag when it is in scope or its stored type is one of the pairs.
 * Returns the rows whose flag changes, with the new value; rows outside
 * `rows` come from `loadDevices` (every catch of the given devices).
 */
async function refreezeFirstOfType<
  R extends {
    id: string;
    deviceId: string;
    typecode: string | null;
    firstOfType: boolean;
    createdAt: Date;
    caughtAt: Date;
  },
>(
  db: Database,
  rows: R[],
  rederive: (row: R) => string | null,
  loadDevices: (deviceIds: string[]) => Promise<R[]>,
): Promise<{ row: R; to: boolean }[]> {
  const pairKey = (deviceId: string, tc: string) => `${deviceId}\u0000${tc}`;
  const pairs = new Set<string>();
  const moves: { row: R; to: boolean }[] = [];
  for (const row of rows) {
    const tc = rederive(row);
    if (row.typecode !== null) pairs.add(pairKey(row.deviceId, row.typecode));
    if (tc !== null) pairs.add(pairKey(row.deviceId, tc));
    else if (row.firstOfType) moves.push({ row, to: false });
  }
  if (pairs.size === 0) return moves;

  const floorRows = await db
    .select({ min: sql<Date | string | null>`min(${catches.createdAt})` })
    .from(catches)
    .where(eq(catches.firstOfType, true));
  const floorRaw = floorRows[0]?.min ?? null;
  const floor = floorRaw === null ? null : new Date(floorRaw);

  const deviceIds = [...new Set([...pairs].map((p) => p.split("\u0000")[0]))];
  const loaded = await loadDevices(deviceIds);
  const inScope = new Map(rows.map((r) => [r.id, r]));
  const groups = new Map<string, R[]>();
  for (const fresh of loaded) {
    const row = inScope.get(fresh.id) ?? fresh;
    const tc = rederive(row);
    if (tc === null) {
      const storedInPair = row.typecode !== null && pairs.has(pairKey(row.deviceId, row.typecode));
      if (row.firstOfType && !inScope.has(row.id) && storedInPair) {
        moves.push({ row, to: false });
      }
      continue;
    }
    const key = pairKey(row.deviceId, tc);
    if (!pairs.has(key)) continue;
    const g = groups.get(key) ?? [];
    g.push(row);
    groups.set(key, g);
  }
  for (const group of groups.values()) {
    group.sort(
      (a, b) =>
        a.createdAt.getTime() - b.createdAt.getTime() ||
        a.caughtAt.getTime() - b.caughtAt.getTime() ||
        (a.id < b.id ? -1 : a.id > b.id ? 1 : 0),
    );
    const owner =
      floor === null ? undefined : group.find((r) => r.createdAt.getTime() >= floor.getTime());
    for (const r of group) {
      const want = r === owner;
      if (r.firstOfType !== want) moves.push({ row: r, to: want });
    }
  }
  return moves;
}

/** Pretty-print a report for the CLI. */
export function formatReport(report: RescoreReport, opts: RescoreOptions): string {
  const mode = opts.icao24s
    ? `icao24 ×${opts.icao24s.length}${opts.refreezeFirstOfType ? " + refreeze first-of-type" : ""}`
    : opts.catchIds
      ? "selected catches"
      : opts.all
        ? "all"
        : "stale";
  const delta = report.pointsAfter - report.pointsBefore;
  const sign = delta >= 0 ? "+" : "";
  const restamp =
    report.written > report.changed
      ? `  (+${report.written - report.changed} version restamp)`
      : "";
  const lines = [
    `rescore: scanned ${report.scanned} catch(es) across ${report.distinctIcaos} airframe(s) [mode: ${mode}, ${report.applied ? "APPLY" : "DRY RUN"}]`,
    `  changed: ${report.changed} catch(es)${restamp}`,
    `  points:  ${report.pointsBefore} → ${report.pointsAfter}  (Δ ${sign}${delta})`,
  ];
  if (report.transitions.length > 0) {
    lines.push("  transitions:");
    for (const t of report.transitions) {
      const d = t.pointsDelta >= 0 ? `+${t.pointsDelta}` : `${t.pointsDelta}`;
      lines.push(
        `    ${t.from.padEnd(10)} → ${t.to.padEnd(10)} ${String(t.catches).padStart(5)} catch(es)  ${d.padStart(7)}`,
      );
    }
  }
  if (opts.refreezeFirstOfType) {
    const flagDelta = report.flagMoves.reduce((n, m) => n + m.pointsDelta, 0);
    const granted = report.flagMoves.filter((m) => m.to).length;
    lines.push(
      `  first-of-type: ${granted} granted, ${report.flagMoves.length - granted} cleared  (flag Δ ${flagDelta >= 0 ? "+" : ""}${flagDelta}, included above)`,
    );
    for (const m of report.flagMoves) {
      const d = m.pointsDelta >= 0 ? `+${m.pointsDelta}` : `${m.pointsDelta}`;
      lines.push(
        `    ${m.to ? "grant" : "clear"} ${m.catchId}  device ${m.deviceId}  ${m.icao24} ${m.typecode ?? "-"}  ${d}`,
      );
    }
    lines.push(
      `  out-of-scope type changes: ${report.outOfScopeTypeChanges.length} catch(es) of other hexes rewritten with their re-derived type`,
    );
    for (const c of report.outOfScopeTypeChanges) {
      lines.push(`    ${c.catchId}  ${c.icao24}  ${c.from ?? "-"} → ${c.to ?? "-"}`);
    }
  }
  lines.push(
    report.applied ? `  applied: wrote ${report.written} row(s)` : "  DRY RUN — no rows written",
  );
  return lines.join("\n");
}

/** Parse the CLI flags into options (exported for tests). */
export function parseRescoreArgs(
  args: readonly string[],
  readFile: (path: string) => string = (path) => readFileSync(path, "utf8"),
): RescoreOptions {
  const flagValue = (flag: string): string | undefined => {
    const i = args.findIndex((a) => a === flag || a.startsWith(`${flag}=`));
    if (i < 0) return undefined;
    const a = args[i];
    const v = a.includes("=") ? a.slice(a.indexOf("=") + 1) : args[i + 1];
    if (v === undefined || v.startsWith("--")) throw new Error(`${flag} needs a value`);
    return v;
  };
  const hexes: string[] = [];
  const list = flagValue("--icao24");
  if (list !== undefined) hexes.push(...list.split(","));
  const file = flagValue("--icao24-file");
  if (file !== undefined) {
    for (const line of readFile(file).split(/\r?\n/)) {
      const hex = line.replace(/#.*/, "").trim();
      if (hex !== "") hexes.push(hex);
    }
  }
  const targeted = list !== undefined || file !== undefined;
  const opts: RescoreOptions = {
    all: args.includes("--all"),
    dryRun: args.includes("--dry-run"),
    ...(targeted ? { icao24s: hexes.map((h) => h.trim().toLowerCase()).filter((h) => h) } : {}),
    refreezeFirstOfType: args.includes("--refreeze-first-of-type"),
  };
  if (opts.all && opts.icao24s) throw new Error("--all and --icao24/--icao24-file are exclusive");
  if (opts.refreezeFirstOfType && !opts.icao24s) {
    throw new Error("--refreeze-first-of-type needs --icao24 or --icao24-file");
  }
  for (const hex of opts.icao24s ?? []) {
    if (!/^[0-9a-f]{6}$/.test(hex)) throw new Error(`not an icao24 hex: ${hex}`);
  }
  return opts;
}

/**
 * Script entrypoint:
 *   node dist/catches/rescore.js [--all] [--dry-run]
 *   node dist/catches/rescore.js --icao24 a,b,c [--icao24-file f] [--refreeze-first-of-type] [--dry-run]
 */
async function main(): Promise<void> {
  const opts = parseRescoreArgs(process.argv.slice(2));
  const db = getDb();
  try {
    const report = await rescoreCatches(db, opts);
    console.log(formatReport(report, opts));
  } finally {
    // Close the pool so the process exits on its own (no dangling event loop).
    await closeDb();
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
