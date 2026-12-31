/**
 * FAA Releasable Aircraft Database import (WP 1.4).
 *
 * Source: https://registry.faa.gov/database/ReleasableAircraft.zip (~73 MB
 * zipped, ~250 MB unzipped). Two comma-separated files with a header row:
 *
 *   ACFTREF.txt — one row per aircraft-reference "MFR MDL CODE":
 *     CODE, MFR, MODEL, TYPE-ACFT, TYPE-ENG, …  (manufacturer/model lookup)
 *   MASTER.txt  — one row per US registration:
 *     N-NUMBER, …, MFR MDL CODE, …, MODE S CODE HEX, …
 *     ("MODE S CODE HEX" is the icao24; "MFR MDL CODE" joins to ACFTREF.CODE)
 *
 * Both files have a quirk the iOS-side generator handles: a trailing comma on
 * every data row (the FAA appends an empty field), and latin-1 encoding. The
 * column LAYOUT is positional-by-header — we map header name → index from the
 * first row, exactly like `tools/generate-faa-registry.py`.
 *
 * MEMORY: the files are large, so we STREAM-parse — read line by line, never
 * load a whole file into memory. ACFTREF is small enough to hold as a Map
 * (~90k rows of make/model); MASTER is streamed straight into batched upserts.
 *
 * IDEMPOTENT: upserts on the `icao24` PK (ON CONFLICT DO UPDATE), so re-runs
 * over a fresh download cleanly overwrite. A `--limit N` flag caps the number
 * of MASTER rows processed (fast smoke tests against the real file).
 *
 * TYPECODE ENRICHMENT (WP 1.4b): each MASTER row's "MFR MDL CODE" is looked up
 * in the committed `backend/data/faa-typecode-map.json` (built offline by
 * `backend/tools/build-typecode-map.py`) to attach an ICAO type designator. A code with
 * no mapping leaves `typecode` null (registration-only, source="faa"). The
 * lookup is a flat Map read — deterministic, no fuzzy matching on the hot path.
 *
 * Run as a script:  npm run ingest:faa -- <path-to-extracted-dir> [--limit N]
 * where the dir contains MASTER.txt and ACFTREF.txt. Download + unzip is a
 * manual / cron step — see the README. NOTE: the FAA's Akamai front 403s curl's
 * default User-Agent; pass a browser UA ("Mozilla/5.0 ...") for the GET to
 * succeed. This task ships only the parser + a fixture-backed test, never the
 * real download.
 */

import { createReadStream } from "node:fs";
import { join } from "node:path";
import { createInterface } from "node:readline";
import type { Database } from "../db/client.js";
import { closeDb, getDb } from "../db/client.js";
import { type RegistryInsert, registry } from "../db/schema.js";
import { upsertRegistry } from "./registryUpsert.js";
import { type TypecodeMap, loadTypecodeMap } from "./typecodeMap.js";

/** One ACFTREF row's contribution: manufacturer + model + FAA type codes. */
export interface AcftRef {
  manufacturer: string;
  model: string;
  typeAircraft: string;
  typeEngine: string;
}

/**
 * Split one FAA CSV line into trimmed fields. FAA files are plain
 * comma-separated with no embedded commas/quotes in the columns we use, so a
 * simple split is correct (the iOS generator uses Python's csv.reader, but the
 * relevant columns — hex code, mfr-mdl code, names — never contain commas).
 * Each field is whitespace-trimmed.
 */
export function splitFaaLine(line: string): string[] {
  return line.split(",").map((f) => f.trim());
}

/** Map a header line's column names → indices (names normalized, BOM stripped). */
export function headerIndex(headerLine: string): Record<string, number> {
  const cols = splitFaaLine(headerLine);
  const ix: Record<string, number> = {};
  cols.forEach((name, i) => {
    const clean = name.replace(/﻿/g, "").replace(/ï»¿/g, "").trim();
    ix[clean] = i;
  });
  return ix;
}

/**
 * Parse the full ACFTREF text into a Map keyed by CODE (the "MFR MDL CODE").
 * Pure (string in → Map out) for unit testing; the streaming file path uses the
 * line-by-line variant below for the large download.
 */
export function parseAcftRef(text: string): Map<string, AcftRef> {
  const lines = text.split(/\r?\n/);
  const map = new Map<string, AcftRef>();
  if (lines.length === 0) return map;
  const ix = headerIndex(lines[0]);
  for (let i = 1; i < lines.length; i++) {
    const line = lines[i];
    if (line.trim() === "") continue;
    const f = splitFaaLine(line);
    const code = f[ix.CODE];
    if (!code) continue;
    map.set(code, {
      manufacturer: f[ix.MFR] ?? "",
      model: f[ix.MODEL] ?? "",
      typeAircraft: f[ix["TYPE-ACFT"]] ?? "",
      typeEngine: f[ix["TYPE-ENG"]] ?? "",
    });
  }
  return map;
}

/**
 * Parse the full MASTER text into registry rows, joining each against the
 * ACFTREF map. Pure variant for unit tests. icao24 is normalized to lowercase
 * hex; rows with no valid hex code are dropped. A row whose MFR-MDL code isn't
 * in ACFTREF is kept, registration-only (no manufacturer/model to attach).
 *
 * `typecode` (WP 1.4b): the MFR-MDL code is looked up in the optional
 * `typecodeMap` (committed `faa-typecode-map.json`). A hit attaches the ICAO
 * designator so the merge layer can reach DOC 8643's clean names + rarity; a
 * miss leaves `typecode` null (source="faa", raw FAA names — the documented
 * behaviour for a US tail of unknown type). Pass an empty map (or omit) to
 * reproduce the pre-enrichment behaviour.
 */
export function parseMaster(
  text: string,
  acftRef: Map<string, AcftRef>,
  limit?: number,
  typecodeMap?: TypecodeMap,
): RegistryInsert[] {
  const lines = text.split(/\r?\n/);
  const rows: RegistryInsert[] = [];
  if (lines.length === 0) return rows;
  const ix = headerIndex(lines[0]);
  const hexCol = ix["MODE S CODE HEX"];
  const mdlCol = ix["MFR MDL CODE"];
  const nCol = ix["N-NUMBER"];
  const serialCol = ix["SERIAL NUMBER"];
  for (let i = 1; i < lines.length; i++) {
    if (limit !== undefined && rows.length >= limit) break;
    const line = lines[i];
    if (line.trim() === "") continue;
    const f = splitFaaLine(line);
    const row = masterRowToRegistry(f, hexCol, mdlCol, nCol, serialCol, acftRef, typecodeMap);
    if (row) rows.push(row);
  }
  return rows;
}

/**
 * First Challenger 350 serial number. Bombardier certified the 350 (and the
 * 3500 after it) as the same model as the 300, "BD-100-1A10", so the FAA files
 * all three under one model code and the code map can only say CL30. The serial
 * number is what tells them apart: 20001-20500 are Challenger 300s, 20501 and
 * up are 350/3500s, which share the designator CL35.
 */
const CHALLENGER_350_FIRST_SERIAL = 20501;

/**
 * Refine a mapped designator with the row's serial number, for the one model
 * the FAA model code cannot split. Anything else passes through untouched, and
 * so does a BD-100 whose serial is not a plain number.
 */
export function refineTypecodeBySerial(
  typecode: string | null,
  modelRaw: string | undefined,
  serial: string | undefined,
): string | null {
  if (typecode !== "CL30" || modelRaw !== "BD-100-1A10") return typecode;
  const s = (serial ?? "").trim();
  if (!/^\d+$/.test(s)) return typecode;
  return Number(s) >= CHALLENGER_350_FIRST_SERIAL ? "CL35" : typecode;
}

/**
 * The ICAO designator the ingest stores for one MASTER row: the model-code map
 * plus the serial-number rule. The registry drift check (`src/registry/`) calls
 * this too, so it measures exactly what the ingest would write.
 */
export function ingestTypecode(
  code: string,
  typecodeMap: TypecodeMap | undefined,
  modelRaw: string | undefined,
  serial: string | undefined,
): string | null {
  return refineTypecodeBySerial((code && typecodeMap?.get(code)) || null, modelRaw, serial);
}

/** Build one registry row from a split MASTER line, or null to drop it. */
function masterRowToRegistry(
  f: string[],
  hexCol: number,
  mdlCol: number,
  nCol: number,
  serialCol: number | undefined,
  acftRef: Map<string, AcftRef>,
  typecodeMap?: TypecodeMap,
): RegistryInsert | null {
  const hex = (f[hexCol] ?? "").trim().toLowerCase();
  if (!/^[0-9a-f]{6}$/.test(hex)) return null; // no/invalid Mode-S → drop
  const code = (f[mdlCol] ?? "").trim();
  const ref = acftRef.get(code);
  // A registration the FAA knows but with no ACFTREF match still gets a row,
  // carrying the tail number — manufacturer/model are then null (source="faa",
  // registration-only). That's more useful than dropping a known US tail.
  const nNumber = nCol !== undefined ? (f[nCol] ?? "").trim() : "";
  const registration = nNumber ? `N${nNumber}` : null;
  // WP 1.4b: attach the ICAO designator if the model code is in the map.
  // The serial number then splits the one model the code can't (see above).
  const serial = serialCol !== undefined ? (f[serialCol] ?? "").trim() : "";
  const typecode = ingestTypecode(code, typecodeMap, ref?.model, serial || undefined);
  return {
    icao24: hex,
    registration,
    // The manufacturer serial (migration 0015) tells the daily import
    // (src/registry/importPlan.ts) "same aircraft" from "another aircraft".
    serial: serial || null,
    manufacturerRaw: ref?.manufacturer || null,
    modelRaw: ref?.model || null,
    typecode,
    source: "faa",
  };
}

/**
 * Stream MASTER.txt line-by-line, joining against an in-memory ACFTREF map,
 * batching registry upserts. The large file never fully loads into memory.
 * Returns the count of rows upserted.
 */
export async function importFaa(
  db: Database,
  dir: string,
  opts: { limit?: number; typecodeMap?: TypecodeMap } = {},
): Promise<number> {
  // ACFTREF is small enough to hold; read it whole, then stream MASTER.
  const acftRef = await streamAcftRef(join(dir, "ACFTREF.txt"));
  // WP 1.4b: load the committed code -> designator map once (default path), or
  // accept an injected one for tests. Misses leave typecode null.
  const typecodeMap = opts.typecodeMap ?? loadTypecodeMap();

  const rl = createInterface({
    input: createReadStream(join(dir, "MASTER.txt"), { encoding: "latin1" }),
    crlfDelay: Number.POSITIVE_INFINITY,
  });

  let ix: Record<string, number> | undefined;
  let hexCol = -1;
  let mdlCol = -1;
  let nCol = -1;
  let serialCol: number | undefined;
  let batch: RegistryInsert[] = [];
  let total = 0;
  const BATCH = 1000;

  for await (const line of rl) {
    if (ix === undefined) {
      ix = headerIndex(line);
      hexCol = ix["MODE S CODE HEX"];
      mdlCol = ix["MFR MDL CODE"];
      nCol = ix["N-NUMBER"];
      serialCol = ix["SERIAL NUMBER"];
      continue;
    }
    if (line.trim() === "") continue;
    if (opts.limit !== undefined && total + batch.length >= opts.limit) break;
    const row = masterRowToRegistry(
      splitFaaLine(line),
      hexCol,
      mdlCol,
      nCol,
      serialCol,
      acftRef,
      typecodeMap,
    );
    if (!row) continue;
    batch.push(row);
    if (batch.length >= BATCH) {
      total += await upsertRegistry(db, batch);
      batch = [];
    }
  }
  if (batch.length > 0) total += await upsertRegistry(db, batch);
  return total;
}

/** Stream ACFTREF.txt into a Map without holding the file text in memory. */
async function streamAcftRef(path: string): Promise<Map<string, AcftRef>> {
  const map = new Map<string, AcftRef>();
  const rl = createInterface({
    input: createReadStream(path, { encoding: "latin1" }),
    crlfDelay: Number.POSITIVE_INFINITY,
  });
  let ix: Record<string, number> | undefined;
  for await (const line of rl) {
    if (ix === undefined) {
      ix = headerIndex(line);
      continue;
    }
    if (line.trim() === "") continue;
    const f = splitFaaLine(line);
    const code = f[ix.CODE];
    if (!code) continue;
    map.set(code, {
      manufacturer: f[ix.MFR] ?? "",
      model: f[ix.MODEL] ?? "",
      typeAircraft: f[ix["TYPE-ACFT"]] ?? "",
      typeEngine: f[ix["TYPE-ENG"]] ?? "",
    });
  }
  return map;
}

/**
 * The full overwrite above is for SEEDING an empty registry. On a registry
 * that already has rows it would blank types other sources filled in (it
 * writes the FAA's null for every unmapped model code, hundreds of them on
 * caught planes) and turn every "this registration is now another aircraft"
 * into a correction of past catches. Day-to-day updates go through
 * `npm run registry:import`, which writes only what differs, by rule.
 */
export async function refuseNonEmptyRegistry(db: Database, force: boolean): Promise<void> {
  if (force) return;
  const any = await db.select({ icao24: registry.icao24 }).from(registry).limit(1);
  if (any.length > 0) {
    throw new Error(
      "ingest:faa overwrites every US row and the registry already has rows. Use `npm run registry:import` " +
        "(the daily import: corrections, changes and a review list; see backend/README.md, Daily registry import). " +
        "Pass --force only to re-seed on purpose.",
    );
  }
}

/** Script entrypoint:  node dist/ingest/faa.js <extracted-dir> [--limit N] [--force] */
async function main(): Promise<void> {
  const args = process.argv.slice(2);
  const dir = args.find((a) => !a.startsWith("--") && !/^\d+$/.test(a));
  if (!dir) {
    console.error(
      "usage: ingest:faa <extracted-dir> [--limit N] [--force]\n" +
        "  <extracted-dir> contains MASTER.txt and ACFTREF.txt (unzip ReleasableAircraft.zip first).\n" +
        "  Seeds an EMPTY registry. For an existing one use `npm run registry:import`.",
    );
    process.exit(2);
  }
  const limitIx = args.indexOf("--limit");
  const limit = limitIx >= 0 ? Number(args[limitIx + 1]) : undefined;
  const db = getDb();
  await refuseNonEmptyRegistry(db, args.includes("--force"));
  const n = await importFaa(db, dir, { limit });
  console.log(`faa: upserted ${n} registry rows from ${dir}`);
}

if (import.meta.url === `file://${process.argv[1]}`) {
  // closeDb: an open pool keeps the process alive after the work is done.
  main()
    .finally(closeDb)
    .catch((err) => {
      console.error(err);
      process.exit(1);
    });
}
