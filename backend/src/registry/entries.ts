/**
 * Dated registry entries (migration 0015, scoring v15).
 *
 * `registry` holds ONE row per hex (icao24): the CURRENT entry. Two different
 * things can happen to that row, and they get opposite treatment:
 *
 *   - CORRECTION (`correctEntry`): same aircraft, we had its data wrong (e.g.
 *     N901DM was always a Piper Meridian `P46T`, stored as a piston `PA46`).
 *     The row is edited in place and NO history is written, so every past
 *     catch of the hex re-scores to the corrected type on the next
 *     `rescoreCatches(db, { icao24s })`. Points can go up or down.
 *   - CHANGE (`changeEntry`): the hex / registration now belongs to a
 *     DIFFERENT aircraft (e.g. c013c3, C-FHMO: a Bell 206 `B06`, later an Air
 *     Canada A220 `BCS3`). The old entry is copied into `registry_history`
 *     with `valid_to` = the moment of the change, and the current row is
 *     overwritten with the new aircraft and `valid_from` = that moment.
 *
 * A catch is scored by the entry that covered its own `caught_at`
 * (`entryAt` below, used by `DrizzleCatchStore.resolveRarity`): a history row
 * with `valid_to > at` and (`valid_from` null or `<= at`), the one with the
 * smallest `valid_to` if several, else the current row. So a change never
 * re-types catches made before it, however often the catches are re-scored.
 *
 * Neither operation re-scores anything: the caller (the importer) runs
 * `rescoreCatches(db, { icao24s, refreezeFirstOfType })` afterwards, for
 * corrections and for changes dated in the past. A change dated now needs no
 * rescore (catches before it already resolve to the old entry; catches after
 * it were scored by the new one).
 */

import { and, asc, desc, eq, gt, inArray, isNull, lt, lte, or, sql } from "drizzle-orm";
import type { Database } from "../db/client.js";
import { type RegistryHistoryRow, registry, registryHistory } from "../db/schema.js";

/** A transaction handle, as `db.transaction` passes it. */
export type Tx = Parameters<Parameters<Database["transaction"]>[0]>[0];

/** The fields of one registry entry that describe the aircraft. */
export interface RegistryEntryFields {
  registration: string | null;
  serial: string | null;
  manufacturerRaw: string | null;
  modelRaw: string | null;
  typecode: string | null;
  /** Provenance tag, e.g. "faa", "mictronics", "manual". */
  source: string;
}

/** The current entry for a hex, as `correctEntry` / `changeEntry` return it. */
export interface RegistryEntry extends RegistryEntryFields {
  icao24: string;
  validFrom: Date | null;
}

/** Why a write was refused. `code` is stable; `message` is for people. */
export class RegistryEntryError extends Error {
  constructor(
    readonly code: "no_current_entry" | "overlaps_current" | "overlaps_history" | "in_future",
    message: string,
  ) {
    super(message);
    this.name = "RegistryEntryError";
  }
}

const entryColumns = {
  icao24: registry.icao24,
  registration: registry.registration,
  serial: registry.serial,
  manufacturerRaw: registry.manufacturerRaw,
  modelRaw: registry.modelRaw,
  typecode: registry.typecode,
  source: registry.source,
  validFrom: registry.validFrom,
};

/**
 * CORRECTION: edit the current entry for `icao24` in place. Only the fields
 * present in `fields` change; `valid_from` never does, and no history row is
 * written, so past catches re-type on the next rescore of the hex.
 * Throws `RegistryEntryError("no_current_entry")` when the hex has no row
 * (insert new airframes with the normal upserts instead).
 */
export async function correctEntry(
  db: Database | Tx,
  icao24: string,
  fields: Partial<RegistryEntryFields>,
): Promise<RegistryEntry> {
  const set: Partial<typeof registry.$inferInsert> = {};
  if (fields.registration !== undefined) set.registration = fields.registration;
  if (fields.serial !== undefined) set.serial = fields.serial;
  if (fields.manufacturerRaw !== undefined) set.manufacturerRaw = fields.manufacturerRaw;
  if (fields.modelRaw !== undefined) set.modelRaw = fields.modelRaw;
  if (fields.typecode !== undefined) set.typecode = fields.typecode;
  if (fields.source !== undefined) set.source = fields.source;
  const rows = await db
    .update(registry)
    .set({ ...set, updatedAt: sql`now()` })
    .where(eq(registry.icao24, icao24))
    .returning(entryColumns);
  const row = rows[0];
  if (!row) {
    throw new RegistryEntryError("no_current_entry", `no registry entry for ${icao24}`);
  }
  return row;
}

/**
 * CHANGE: the hex now belongs to a different aircraft from `at` on. In one
 * transaction: the current entry is copied into `registry_history` with
 * `valid_to = at` (and its own `valid_from`), then overwritten with
 * `newFields` (omitted fields become null) and `valid_from = at`.
 *
 * `at` may be in the past (a reviewer back-dating a change that happened
 * before we tracked dates): catches caught before `at` then resolve to the
 * old entry. Refused, so periods never overlap:
 *   - `at` at or before the current entry's `valid_from`
 *     (`overlaps_current`; equal would leave a zero-length entry);
 *   - `at` before the `valid_to` of an existing history row for the hex
 *     (`overlaps_history`).
 * Throws `no_current_entry` when the hex has no row to end, and `in_future`
 * when `at` is later than `now` (the clock, injectable for tests).
 */
export async function changeEntry(
  db: Database | Tx,
  icao24: string,
  newFields: Partial<RegistryEntryFields> & { source: string },
  at: Date,
  endedReason = "reregistered",
  now: Date = new Date(),
): Promise<RegistryEntry> {
  // A change is recorded once it has happened. A future `at` would leave the
  // current row describing an aircraft that does not hold the hex yet.
  if (at.getTime() > now.getTime()) {
    throw new RegistryEntryError(
      "in_future",
      `change at ${at.toISOString()} is later than now (${now.toISOString()})`,
    );
  }
  return db.transaction(async (tx) => {
    const current = (
      await tx
        .select(entryColumns)
        .from(registry)
        .where(eq(registry.icao24, icao24))
        .for("update")
        .limit(1)
    )[0];
    if (!current) {
      throw new RegistryEntryError("no_current_entry", `no registry entry for ${icao24}`);
    }
    if (current.validFrom !== null && at.getTime() <= current.validFrom.getTime()) {
      throw new RegistryEntryError(
        "overlaps_current",
        `change at ${at.toISOString()} is not after the current entry's start ${current.validFrom.toISOString()}`,
      );
    }
    const latest = (
      await tx
        .select({ validTo: registryHistory.validTo })
        .from(registryHistory)
        .where(eq(registryHistory.icao24, icao24))
        .orderBy(desc(registryHistory.validTo))
        .limit(1)
    )[0];
    if (latest && at.getTime() < latest.validTo.getTime()) {
      throw new RegistryEntryError(
        "overlaps_history",
        `change at ${at.toISOString()} is before an earlier entry's end ${latest.validTo.toISOString()}`,
      );
    }
    await tx.insert(registryHistory).values({
      icao24,
      registration: current.registration,
      serial: current.serial,
      manufacturerRaw: current.manufacturerRaw,
      modelRaw: current.modelRaw,
      typecode: current.typecode,
      source: current.source,
      validFrom: current.validFrom,
      validTo: at,
      endedReason,
    });
    const rows = await tx
      .update(registry)
      .set({
        registration: newFields.registration ?? null,
        serial: newFields.serial ?? null,
        manufacturerRaw: newFields.manufacturerRaw ?? null,
        modelRaw: newFields.modelRaw ?? null,
        typecode: newFields.typecode ?? null,
        source: newFields.source,
        validFrom: at,
        updatedAt: sql`now()`,
      })
      .where(eq(registry.icao24, icao24))
      .returning(entryColumns);
    return rows[0];
  });
}

/**
 * BACK-DATE a change that is already recorded: move the boundary between the
 * current entry and the history row that ended when it started, from the
 * current `valid_from` to the earlier `at`. For a change the daily importer
 * dated "the day it first saw it", when a reviewer knows the real date
 * (catches between `at` and the old boundary then resolve to the new
 * aircraft on the next rescore of the hex). Refused unless the current entry
 * has a `valid_from`, a history row ends exactly there, and `at` is earlier
 * than that boundary and later than the ended entry's own start (and not
 * before an older history row's end). Returns the id of the history row it
 * moved and the boundary it replaced.
 */
export async function backdateChange(
  db: Database | Tx,
  icao24: string,
  at: Date,
): Promise<{ historyId: string; previousBoundary: Date }> {
  return db.transaction(async (tx) => {
    const current = (
      await tx
        .select(entryColumns)
        .from(registry)
        .where(eq(registry.icao24, icao24))
        .for("update")
        .limit(1)
    )[0];
    if (!current) {
      throw new RegistryEntryError("no_current_entry", `no registry entry for ${icao24}`);
    }
    if (current.validFrom === null) {
      throw new RegistryEntryError(
        "overlaps_current",
        `${icao24}: the current entry has no start date, so there is no change to back-date`,
      );
    }
    const boundary = current.validFrom;
    const ended = (
      await tx
        .select()
        .from(registryHistory)
        .where(and(eq(registryHistory.icao24, icao24), eq(registryHistory.validTo, boundary)))
        .limit(1)
    )[0];
    if (!ended) {
      throw new RegistryEntryError(
        "overlaps_history",
        `${icao24}: no ended entry meets the current one at ${boundary.toISOString()}`,
      );
    }
    if (at.getTime() >= boundary.getTime()) {
      throw new RegistryEntryError(
        "overlaps_current",
        `${icao24}: ${at.toISOString()} is not earlier than the recorded change ${boundary.toISOString()}`,
      );
    }
    if (ended.validFrom !== null && at.getTime() <= ended.validFrom.getTime()) {
      throw new RegistryEntryError(
        "overlaps_history",
        `${icao24}: ${at.toISOString()} is not after the ended entry's start ${ended.validFrom.toISOString()}`,
      );
    }
    const older = (
      await tx
        .select({ validTo: registryHistory.validTo })
        .from(registryHistory)
        .where(and(eq(registryHistory.icao24, icao24), lt(registryHistory.validTo, boundary)))
        .orderBy(desc(registryHistory.validTo))
        .limit(1)
    )[0];
    if (older && at.getTime() < older.validTo.getTime()) {
      throw new RegistryEntryError(
        "overlaps_history",
        `${icao24}: ${at.toISOString()} is before an earlier entry's end ${older.validTo.toISOString()}`,
      );
    }
    await tx.update(registryHistory).set({ validTo: at }).where(eq(registryHistory.id, ended.id));
    await tx
      .update(registry)
      .set({ validFrom: at, updatedAt: sql`now()` })
      .where(eq(registry.icao24, icao24));
    return { historyId: ended.id, previousBoundary: boundary };
  });
}

/**
 * The entry that covered `icao24` at `at`, as a one-row-at-most subquery for
 * the scorer: the covering history row (prio 0) unioned with the current row
 * (prio 1). Order by `prio, valid_to` and take the first. Without `at` it is
 * the current row alone. `at` only ever reaches SQL through typed column
 * comparisons (`gt`/`lte`), never a raw template, so postgres.js can bind it.
 */
export function entryAt(db: Database, icao24: string, at?: Date) {
  const current = db
    .select({
      typecode: sql<string | null>`${registry.typecode}`.as("entry_typecode"),
      registration: sql<string | null>`${registry.registration}`.as("entry_registration"),
      prio: sql<number>`1`.as("entry_prio"),
      validTo: sql<Date | null>`null::timestamptz`.as("entry_valid_to"),
    })
    .from(registry)
    .where(eq(registry.icao24, icao24));
  if (!at) return current.as("entry");
  const past = db
    .select({
      typecode: sql<string | null>`${registryHistory.typecode}`.as("entry_typecode"),
      registration: sql<string | null>`${registryHistory.registration}`.as("entry_registration"),
      prio: sql<number>`0`.as("entry_prio"),
      validTo: sql<Date | null>`${registryHistory.validTo}`.as("entry_valid_to"),
    })
    .from(registryHistory)
    .where(
      and(
        eq(registryHistory.icao24, icao24),
        gt(registryHistory.validTo, at),
        or(isNull(registryHistory.validFrom), lte(registryHistory.validFrom, at)),
      ),
    );
  return past.unionAll(current).as("entry");
}

/**
 * The same rule over preloaded history rows (the rescore path): the covering
 * row for `at` with the smallest `valid_to`, or undefined = the current entry.
 */
export function coveringHistory<T extends Pick<RegistryHistoryRow, "validFrom" | "validTo">>(
  history: readonly T[] | undefined,
  at: Date,
): T | undefined {
  let best: T | undefined;
  for (const h of history ?? []) {
    if (h.validTo.getTime() <= at.getTime()) continue;
    if (h.validFrom !== null && h.validFrom.getTime() > at.getTime()) continue;
    if (!best || h.validTo.getTime() < best.validTo.getTime()) best = h;
  }
  return best;
}

/** Every history row for the given hexes (all of them when omitted), oldest end first. */
export async function loadHistory(
  db: Database | Tx,
  icao24s?: readonly string[],
): Promise<Map<string, RegistryHistoryRow[]>> {
  const base = db.select().from(registryHistory);
  const rows = await (icao24s
    ? icao24s.length === 0
      ? Promise.resolve([] as RegistryHistoryRow[])
      : base
          .where(inArray(registryHistory.icao24, [...icao24s]))
          .orderBy(asc(registryHistory.validTo))
    : base.orderBy(asc(registryHistory.validTo)));
  const byIcao = new Map<string, RegistryHistoryRow[]>();
  for (const r of rows) {
    const list = byIcao.get(r.icao24) ?? [];
    list.push(r);
    byIcao.set(r.icao24, list);
  }
  return byIcao;
}
