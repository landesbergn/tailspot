/**
 * A small registry with a few catches, for running the registry import end
 * to end against the fixture sources in test/fixtures/registry-import/
 * (the pull-request job in .github/workflows/registry-import.yml, and
 * test/registryImport.test.ts). Never run it against production: it inserts
 * devices and catches.
 *
 *   DATABASE_URL=postgres://...throwaway... node dist/tools/seed-registry-import-fixture.js
 *
 * The planes are the audit's real cases, cut down:
 *   ac733a N901DM  stored PA46, the FAA model maps to P46T: correction, caught (up)
 *   a01820 N105JS  a 737 MAX 8 stored B738: correction, caught (same tier)
 *   a00005 N5TS    a stored serial the FAA no longer has: change dated today
 *   a00006 N6TS    in the FAA file only: insert
 *   a00007 N7TS    no type stored: fill
 *   a00008 N8TS    182S; tar1090 says C82S, covered by the drift accepted file: quiet
 *   a0000a N10TS   Meridian; tar1090 says PA46, caught: 3f review line
 *   c013c3 C-FHMO  stored Bell 206, tar1090 says A220, caught twice: 4b review line
 *   400001 G-ABCD  tar1090 has G-WXYZ now, caught: change + information line
 *   400002 G-NEWW  in tar1090 only: insert
 */

import { CURRENT_SCORING_VERSION } from "../catches/points.js";
import { rescoreCatches } from "../catches/rescore.js";
import { type Database, closeDb, getDb } from "../db/client.js";
import { catches, devices, registry, typecodes } from "../db/schema.js";

export const FIXTURE_TYPECODES = [
  {
    typecode: "PA46",
    manufacturer: "Piper",
    model: "PA-46-350P M350",
    type: "ga",
    rarity: "common",
  },
  {
    typecode: "P46T",
    manufacturer: "Piper",
    model: "PA-46-500TP Meridian",
    type: "ga",
    rarity: "uncommon",
  },
  { typecode: "B738", manufacturer: "Boeing", model: "737-800", type: "narrow", rarity: "common" },
  {
    typecode: "B38M",
    manufacturer: "Boeing",
    model: "737 MAX 8",
    type: "narrow",
    rarity: "common",
  },
  { typecode: "C172", manufacturer: "Cessna", model: "172", type: "ga", rarity: "common" },
  { typecode: "C182", manufacturer: "Cessna", model: "182 Skylane", type: "ga", rarity: "common" },
  { typecode: "C82S", manufacturer: "Cessna", model: "T182", type: "ga", rarity: "uncommon" },
  { typecode: "B06", manufacturer: "Bell", model: "206", type: "ga", rarity: "uncommon" },
  {
    typecode: "BCS3",
    manufacturer: "Airbus",
    model: "A220-300",
    type: "narrow",
    rarity: "uncommon",
  },
  { typecode: "P28A", manufacturer: "Piper", model: "PA-28", type: "ga", rarity: "common" },
];

const faa = (
  icao24: string,
  registration: string,
  manufacturerRaw: string,
  modelRaw: string,
  typecode: string | null,
  serial: string | null = null,
) => ({ icao24, registration, manufacturerRaw, modelRaw, typecode, serial, source: "faa" });

export const FIXTURE_REGISTRY = [
  faa("ac733a", "N901DM", "PIPER", "PA46-500TP", "PA46"),
  faa("a01820", "N105JS", "BOEING", "737-8", "B738"),
  faa("a00005", "N5TS", "CESSNA", "172R", "C172", "OLD999"),
  faa("a00007", "N7TS", "CESSNA", "172R", null),
  faa("a00008", "N8TS", "CESSNA", "182S", "C182"),
  faa("a0000a", "N10TS", "PIPER", "PA46-500TP", "P46T"),
  { icao24: "c013c3", registration: "C-FHMO", typecode: "B06", source: "mictronics" },
  { icao24: "400001", registration: "G-ABCD", typecode: "C172", source: "mictronics" },
];

/** Seed the fixture into an empty database. Returns the two device ids. */
export async function seedRegistryImportFixture(
  db: Database,
): Promise<{ dev1: string; dev2: string }> {
  await db.insert(typecodes).values(FIXTURE_TYPECODES);
  await db.insert(registry).values(FIXTURE_REGISTRY);
  const ids = await db
    .insert(devices)
    .values([{ tokenHash: "fixture-device-1" }, { tokenHash: "fixture-device-2" }])
    .returning({ id: devices.id });
  const [dev1, dev2] = [ids[0].id, ids[1].id];
  let seq = 0;
  const caught = (
    deviceId: string,
    icao24: string,
    typecode: string,
    at: string,
    callsign?: string,
  ) => {
    seq += 1;
    const caughtAt = new Date(at);
    return {
      catchUuid: `00000000-0000-4000-8000-${String(seq).padStart(12, "0")}`,
      deviceId,
      icao24,
      callsign: callsign ?? null,
      typecode,
      rarity: null,
      points: 0,
      scoringVersion: CURRENT_SCORING_VERSION,
      firstOfType: true,
      caughtAt,
      createdAt: new Date(caughtAt.getTime() + 60_000),
      observerLat: 37.8,
      observerLon: -122.3,
    };
  };
  await db
    .insert(catches)
    .values([
      caught(dev2, "c013c3", "B06", "2026-03-01T18:00:00Z"),
      caught(dev1, "c013c3", "B06", "2026-05-24T17:30:00Z", "ACA573"),
      caught(dev1, "400001", "C172", "2026-10-01T12:00:00Z"),
      caught(dev1, "ac733a", "PA46", "2026-11-27T20:00:00Z"),
      caught(dev1, "a01820", "B738", "2026-12-07T15:00:00Z", "SWA1289"),
      caught(dev2, "a00008", "C182", "2026-12-08T16:00:00Z"),
      caught(dev2, "a0000a", "P46T", "2026-12-09T16:00:00Z"),
    ]);
  // Points and tiers from the one scorer, as an upload would have set them.
  await rescoreCatches(db, { all: true });
  return { dev1, dev2 };
}

async function main(): Promise<void> {
  const db = getDb();
  try {
    await seedRegistryImportFixture(db);
    console.log(`seeded ${FIXTURE_REGISTRY.length} registry rows and 7 catches`);
  } finally {
    await closeDb();
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
