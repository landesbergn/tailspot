/**
 * Dated registry entries (migration 0015, scoring v15): time-based resolution,
 * the two write operations (correction vs change), the upload and restore
 * paths reading the entry that covered the catch, the upserts leaving the new
 * columns alone, and the migration on top of a populated 0014 database.
 */

import { readFileSync, readdirSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { PGlite } from "@electric-sql/pglite";
import { eq } from "drizzle-orm";
import { drizzle } from "drizzle-orm/pglite";
import type { FastifyInstance } from "fastify";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import { buildApp } from "../src/app.js";
import type { Database } from "../src/db/client.js";
import * as schema from "../src/db/schema.js";
import { registry, registryHistory, typecodes } from "../src/db/schema.js";
import { DrizzleCatchStore, DrizzleIdentityStore } from "../src/identity/store.js";
import { upsertRegistry, upsertRegistryFillMissing } from "../src/ingest/registryUpsert.js";
import {
  RegistryEntryError,
  changeEntry,
  correctEntry,
  coveringHistory,
} from "../src/registry/entries.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

// c013c3 / C-FHMO: a Bell 206 that later became an Air Canada A220.
const HMO = "c013c3";
// N901DM: always a Piper Meridian, stored as a piston PA46.
const MERIDIAN = "a00001";

const T1 = new Date("2026-06-01T00:00:00Z");
const T2 = new Date("2026-07-01T00:00:00Z");
const justBefore = (t: Date, s = 1) => new Date(t.getTime() - s * 1000);

async function seed(db: Database) {
  await db.insert(typecodes).values([
    { typecode: "B06", manufacturer: "Bell", model: "206", type: "heli", rarity: "uncommon" },
    {
      typecode: "BCS3",
      manufacturer: "Airbus",
      model: "A220-300",
      type: "narrow",
      rarity: "common",
    },
    { typecode: "PA46", manufacturer: "Piper", model: "PA-46", type: "ga", rarity: "common" },
    { typecode: "P46T", manufacturer: "Piper", model: "Meridian", type: "ga", rarity: "rare" },
    {
      typecode: "E75L",
      manufacturer: "Embraer",
      model: "E175",
      type: "regional",
      rarity: "common",
    },
  ]);
  await db.insert(registry).values([
    { icao24: HMO, registration: "C-FHMO", typecode: "B06", modelRaw: "206B", source: "faa" },
    { icao24: MERIDIAN, registration: "N901DM", typecode: "PA46", source: "faa" },
  ]);
}

const toA220 = { registration: "C-FHMO", typecode: "BCS3", modelRaw: "BD-500", source: "manual" };

describe("dated registry entries", () => {
  let db: Database;
  let store: DrizzleCatchStore;

  beforeEach(async () => {
    db = await makeTestDb();
    store = new DrizzleCatchStore(db);
    await seed(db);
  });

  describe("resolveRarity(icao24, at)", () => {
    it("uses the current row when there is no history, with or without `at`", async () => {
      expect(await store.resolveRarity(MERIDIAN)).toEqual({ typecode: "PA46", rarity: "common" });
      expect(await store.resolveRarity(MERIDIAN, T1)).toEqual({
        typecode: "PA46",
        rarity: "common",
      });
      expect(await store.resolveRarity("ffffff", T1)).toEqual({ typecode: null, rarity: null });
    });

    it("picks the ended entry before a change and the current one from it on", async () => {
      await changeEntry(db, HMO, toA220, T1);
      expect(await store.resolveRarity(HMO, justBefore(T1))).toEqual({
        typecode: "B06",
        rarity: "uncommon",
      });
      // valid_to is exclusive: the change instant belongs to the new entry.
      expect(await store.resolveRarity(HMO, T1)).toEqual({ typecode: "BCS3", rarity: "common" });
      expect(await store.resolveRarity(HMO)).toEqual({ typecode: "BCS3", rarity: "common" });
    });

    it("walks three periods across two changes (a null valid_from on the oldest)", async () => {
      await changeEntry(db, HMO, toA220, T1);
      await changeEntry(db, HMO, { typecode: "E75L", source: "manual" }, T2);
      const hist = await db
        .select()
        .from(registryHistory)
        .where(eq(registryHistory.icao24, HMO))
        .orderBy(registryHistory.validTo);
      expect(hist.map((h) => [h.typecode, h.validFrom, h.validTo])).toEqual([
        ["B06", null, T1],
        ["BCS3", T1, T2],
      ]);
      expect((await store.resolveRarity(HMO, new Date("2020-01-01Z"))).typecode).toBe("B06");
      expect((await store.resolveRarity(HMO, justBefore(T2))).typecode).toBe("BCS3");
      expect((await store.resolveRarity(HMO, T2)).typecode).toBe("E75L");
    });

    it("prefers the smallest valid_to when several history rows cover `at`", async () => {
      // Two legacy rows with unknown starts both cover any time before T1; the
      // earlier end wins.
      await db.insert(registryHistory).values([
        { icao24: HMO, typecode: "BCS3", source: "x", validTo: T2, endedReason: "manual" },
        { icao24: HMO, typecode: "E75L", source: "x", validTo: T1, endedReason: "manual" },
      ]);
      expect((await store.resolveRarity(HMO, justBefore(T1))).typecode).toBe("E75L");
      expect((await store.resolveRarity(HMO, T1)).typecode).toBe("BCS3");
      expect((await store.resolveRarity(HMO, T2)).typecode).toBe("B06");
      // The in-memory rule the rescore uses agrees.
      const rows = await db.select().from(registryHistory);
      expect(coveringHistory(rows, justBefore(T1))?.typecode).toBe("E75L");
      expect(coveringHistory(rows, T2)).toBeUndefined();
    });

    it("uses a covering history row even when its typecode is null", async () => {
      await db.update(registry).set({ typecode: null }).where(eq(registry.icao24, HMO));
      await changeEntry(db, HMO, toA220, T1);
      expect(await store.resolveRarity(HMO, justBefore(T1))).toEqual({
        typecode: null,
        rarity: null,
      });
    });

    it("issues one query per resolution", async () => {
      const queries: string[] = [];
      const params: unknown[] = [];
      const counted = await makeTestDb({
        onQuery: (q, p) => {
          queries.push(q);
          params.push(...p);
        },
      });
      await seed(counted);
      const s = new DrizzleCatchStore(counted);
      queries.length = 0;
      await s.resolveRarity(MERIDIAN, T1);
      await s.resolveRarity(MERIDIAN);
      expect(queries).toHaveLength(2);
      // postgres.js cannot bind a bare Date outside a typed column comparison.
      expect(params.some((p) => p instanceof Date)).toBe(false);
    });
  });

  describe("changeEntry", () => {
    it("moves the current entry to history and starts the new one at `at`", async () => {
      await db.update(registry).set({ serial: "52-0001" }).where(eq(registry.icao24, HMO));
      const entry = await changeEntry(db, HMO, toA220, T1);
      expect(entry).toMatchObject({
        icao24: HMO,
        registration: "C-FHMO",
        typecode: "BCS3",
        modelRaw: "BD-500",
        manufacturerRaw: null,
        serial: null,
        source: "manual",
        validFrom: T1,
      });
      const hist = await db.select().from(registryHistory);
      expect(hist).toHaveLength(1);
      expect(hist[0]).toMatchObject({
        icao24: HMO,
        registration: "C-FHMO",
        serial: "52-0001",
        modelRaw: "206B",
        typecode: "B06",
        source: "faa",
        validFrom: null,
        validTo: T1,
        endedReason: "reregistered",
      });
    });

    it("refuses overlapping periods and writes nothing when it does", async () => {
      await changeEntry(db, HMO, toA220, T2);
      // At or before the current entry's start.
      await expect(changeEntry(db, HMO, toA220, T2)).rejects.toMatchObject({
        code: "overlaps_current",
      });
      await expect(changeEntry(db, HMO, toA220, T1)).rejects.toMatchObject({
        code: "overlaps_current",
      });
      // Before an existing history row's end (current start unknown).
      await db.insert(registryHistory).values({
        icao24: MERIDIAN,
        source: "x",
        validTo: T2,
        endedReason: "manual",
      });
      await expect(changeEntry(db, MERIDIAN, toA220, T1)).rejects.toBeInstanceOf(
        RegistryEntryError,
      );
      await expect(changeEntry(db, MERIDIAN, toA220, T1)).rejects.toMatchObject({
        code: "overlaps_history",
      });
      await expect(changeEntry(db, "ffffff", toA220, T1)).rejects.toMatchObject({
        code: "no_current_entry",
      });
      expect(await db.select().from(registryHistory)).toHaveLength(2);
      const meridian = await db.select().from(registry).where(eq(registry.icao24, MERIDIAN));
      expect(meridian[0].typecode).toBe("PA46");
    });

    it("refuses a change dated after now", async () => {
      const now = new Date("2026-08-01T00:00:00Z");
      await expect(
        changeEntry(db, HMO, toA220, new Date(now.getTime() + 1000), "reregistered", now),
      ).rejects.toMatchObject({ code: "in_future" });
      expect(await db.select().from(registryHistory)).toHaveLength(0);
      // `now` itself is fine.
      await changeEntry(db, HMO, toA220, now, "reregistered", now);
      expect(await db.select().from(registryHistory)).toHaveLength(1);
    });

    it("accepts a back-dated change: earlier catches resolve to the old entry", async () => {
      const longAgo = new Date("2026-01-15T00:00:00Z");
      await changeEntry(db, HMO, toA220, longAgo, "manual");
      expect((await store.resolveRarity(HMO, justBefore(longAgo))).typecode).toBe("B06");
      expect((await store.resolveRarity(HMO, T1)).typecode).toBe("BCS3");
    });
  });

  describe("correctEntry", () => {
    it("edits only the given fields in place and writes no history", async () => {
      const entry = await correctEntry(db, MERIDIAN, { typecode: "P46T", serial: "4636001" });
      expect(entry).toMatchObject({
        registration: "N901DM",
        typecode: "P46T",
        serial: "4636001",
        source: "faa",
        validFrom: null,
      });
      expect(await db.select().from(registryHistory)).toHaveLength(0);
      // A correction re-types every catch time, past ones included.
      expect((await store.resolveRarity(MERIDIAN, new Date("2026-02-01Z"))).typecode).toBe("P46T");
    });

    it("refuses a hex with no current entry", async () => {
      await expect(correctEntry(db, "ffffff", { typecode: "P46T" })).rejects.toMatchObject({
        code: "no_current_entry",
      });
    });
  });

  describe("registry upserts leave serial and valid_from alone", () => {
    beforeEach(async () => {
      await changeEntry(db, HMO, { ...toA220, serial: "55001" }, T1);
    });

    it("upsertRegistry (FAA overwrite) without a serial keeps both", async () => {
      await upsertRegistry(db, [
        { icao24: HMO, registration: "C-GNEW", typecode: "BCS3", source: "faa" },
      ]);
      const row = (await db.select().from(registry).where(eq(registry.icao24, HMO)))[0];
      expect(row).toMatchObject({ registration: "C-GNEW", serial: "55001", validFrom: T1 });
      // A supplied serial is written.
      await upsertRegistry(db, [{ icao24: HMO, serial: "55002", source: "faa" }]);
      const again = (await db.select().from(registry).where(eq(registry.icao24, HMO)))[0];
      expect(again).toMatchObject({ serial: "55002", validFrom: T1 });
    });

    it("upsertRegistryFillMissing keeps both and fills a missing serial", async () => {
      await upsertRegistryFillMissing(db, [{ icao24: HMO, typecode: "XXXX", source: "adsblol" }]);
      const row = (await db.select().from(registry).where(eq(registry.icao24, HMO)))[0];
      expect(row).toMatchObject({ typecode: "BCS3", serial: "55001", validFrom: T1 });
      await upsertRegistryFillMissing(db, [{ icao24: MERIDIAN, serial: "4636001", source: "x" }]);
      const m = (await db.select().from(registry).where(eq(registry.icao24, MERIDIAN)))[0];
      expect(m).toMatchObject({ serial: "4636001", validFrom: null, source: "faa" });
    });
  });
});

// ── Upload + restore through the real routes ──────────────────────────────────

const NOW = Math.floor(T2.getTime() / 1000);
const CHANGE_AT = new Date((NOW - 3600) * 1000);

function catchBody(icao24: string, n: number, caughtAt: number, guess?: object) {
  return {
    catchUuid: `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`,
    icao24,
    callsign: null,
    caughtAt,
    observer: {
      lat: 37.8,
      lon: -122.27,
      headingDeg: null,
      elevationDeg: null,
      headingAccuracyDeg: null,
    },
    aircraft: null,
    ...(guess ? { guess } : {}),
  };
}

describe("upload and restore read the entry that covered the catch", () => {
  let app: FastifyInstance;
  let db: Database;
  let token: string;

  beforeEach(async () => {
    db = await makeTestDb();
    await seed(db);
    await changeEntry(db, HMO, { ...toA220, registration: "C-GXYZ" }, CHANGE_AT);
    app = await buildApp({
      identityStore: new DrizzleIdentityStore(db),
      catchStore: new DrizzleCatchStore(db),
      nowSeconds: () => NOW,
      rateLimitNow: () => 0,
    });
    token = (await app.inject({ method: "POST", url: "/v1/devices" })).json().deviceToken;
  });

  afterEach(async () => {
    await app.close();
  });

  const post = (body: object) =>
    app.inject({
      method: "POST",
      url: "/v1/catches",
      headers: { authorization: `Bearer ${token}` },
      payload: body,
    });

  it("scores a catch made before a change against the old aircraft", async () => {
    // Uploaded late (offline), caught while the hex was still the Bell 206.
    const old = await post(catchBody(HMO, 1, NOW - 7200, { kind: "type", value: "B06" }));
    expect(old.statusCode).toBe(201);
    // uncommon 20 + first-of-type 10 + correct type guess 5.
    expect(old.json()).toMatchObject({
      typecode: "B06",
      rarity: "uncommon",
      firstOfType: true,
      guessCorrect: true,
      points: 35,
    });

    const fresh = await post(catchBody(HMO, 2, NOW - 60, { kind: "type", value: "B06" }));
    expect(fresh.json()).toMatchObject({
      typecode: "BCS3",
      rarity: "common",
      firstOfType: true,
      guessCorrect: false,
      points: 15,
    });

    const list = await app.inject({
      method: "GET",
      url: "/v1/catches",
      headers: { authorization: `Bearer ${token}` },
    });
    const restored = list.json().catches;
    expect(
      restored.map((c: { typecode: string; registration: string }) => [c.typecode, c.registration]),
    ).toEqual([
      ["B06", "C-FHMO"],
      ["BCS3", "C-GXYZ"],
    ]);
  });
});

// ── Migration ─────────────────────────────────────────────────────────────────

describe("0015 registry history migration", () => {
  it("applies on top of a populated 0014 database and keeps every row", async () => {
    const here = dirname(fileURLToPath(import.meta.url));
    const dir = join(here, "../drizzle");
    const apply = async (client: PGlite, file: string) => {
      for (const stmt of readFileSync(join(dir, file), "utf8").split("--> statement-breakpoint")) {
        if (stmt.trim() !== "") await client.exec(stmt.trim());
      }
    };
    const client = new PGlite();
    for (const f of readdirSync(dir)
      .filter((f) => f.endsWith(".sql") && f < "0015_")
      .sort()) {
      await apply(client, f);
    }
    await client.exec(`
      insert into registry (icao24, registration, typecode, source)
      values ('c013c3', 'C-FHMO', 'B06', 'faa'), ('a00001', 'N901DM', 'PA46', 'faa');
      insert into devices (id, token_hash) values ('00000000-0000-4000-8000-000000000001', 'h');
      insert into catches (catch_uuid, device_id, icao24, typecode, points, caught_at, observer_lat, observer_lon)
      values ('20000000-0000-4000-8000-000000000001', '00000000-0000-4000-8000-000000000001',
              'c013c3', 'B06', 20, '2026-06-01T00:00:00Z', 37.8, -122.2);
    `);

    const migrations = readdirSync(dir).filter((f) => f.startsWith("0015_"));
    expect(migrations).toHaveLength(1);
    await apply(client, migrations[0]);

    const reg = await client.query(
      "select icao24, registration, typecode, serial, valid_from from registry order by icao24",
    );
    expect(reg.rows).toEqual([
      {
        icao24: "a00001",
        registration: "N901DM",
        typecode: "PA46",
        serial: null,
        valid_from: null,
      },
      { icao24: "c013c3", registration: "C-FHMO", typecode: "B06", serial: null, valid_from: null },
    ]);
    const hist = await client.query("select count(*)::int as n from registry_history");
    expect(hist.rows[0]).toEqual({ n: 0 });
    const c = await client.query("select points, typecode from catches");
    expect(c.rows).toEqual([{ points: 20, typecode: "B06" }]);
    // The old server's writes (no serial / valid_from) still work.
    await client.exec(
      "insert into registry (icao24, typecode, source) values ('b00002', 'C172', 'faa') on conflict (icao24) do update set typecode = excluded.typecode",
    );
    // And the new server reads it.
    const migrated = drizzle(client, { schema });
    const s = new DrizzleCatchStore(migrated as unknown as Database);
    expect((await s.resolveRarity("c013c3", new Date("2026-06-01Z"))).typecode).toBe("B06");
  });
});
