/**
 * Inputs for the daily registry import: the two source files, streamed, and
 * the registry, catches and decision context, read from the database with
 * only the columns the planner needs.
 */

import { createReadStream, existsSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { createGunzip } from "node:zlib";
import { and, asc, eq, gt, inArray, sql } from "drizzle-orm";
import type { Database } from "../db/client.js";
import { catches, registry, registryHistory, typecodes } from "../db/schema.js";
import { headerIndex, ingestTypecode, parseAcftRef, splitFaaLine } from "../ingest/faa.js";
import { MIN_FAA_ROWS } from "../ingest/faaDownload.js";
import type { TypecodeMap } from "../ingest/typecodeMap.js";
import { parseAcceptedDrift } from "./drift.js";
import { MIN_TAR1090_ROWS, TAR1090_CSV_URL } from "./driftInput.js";
import type { Tx } from "./entries.js";
import {
  type CaughtInfo,
  type DriftCoverage,
  type EntryDates,
  type FaaPlane,
  type OurEntry,
  type TarPlane,
  clean,
  normType,
} from "./importPlan.js";

// ── Source files ─────────────────────────────────────────────────────────────

/**
 * Stream MASTER.txt into one FaaPlane per Mode S hex, with our type for it
 * (`ingestTypecode`, the function the ingest and the drift check call).
 * A hex on more than one row is left out and returned in `ambiguous`.
 * Refuses a file with fewer than `minRows` data rows (a truncated download).
 */
export async function readFaaPlanes(
  faaDir: string,
  typecodeMap: TypecodeMap,
  minRows = MIN_FAA_ROWS,
): Promise<{ planes: Map<string, FaaPlane>; rows: number; ambiguous: Set<string> }> {
  const acftRef = parseAcftRef(readFileSync(join(faaDir, "ACFTREF.txt"), "latin1"));
  const planes = new Map<string, FaaPlane>();
  let rows = 0;
  const ambiguous = new Set<string>();
  let ix: Record<string, number> | undefined;
  const lines = createInterface({
    input: createReadStream(join(faaDir, "MASTER.txt"), { encoding: "latin1" }),
    crlfDelay: Number.POSITIVE_INFINITY,
  });
  for await (const line of lines) {
    if (!ix) {
      ix = headerIndex(line);
      for (const col of ["N-NUMBER", "SERIAL NUMBER", "MFR MDL CODE", "MODE S CODE HEX"]) {
        if (ix[col] === undefined) throw new Error(`MASTER.txt has no "${col}" column`);
      }
      continue;
    }
    if (line.trim() === "") continue;
    rows++;
    const f = splitFaaLine(line);
    const icao24 = (f[ix["MODE S CODE HEX"]] ?? "").toLowerCase();
    if (!/^[0-9a-f]{6}$/.test(icao24)) continue;
    if (ambiguous.has(icao24)) continue;
    if (planes.has(icao24)) {
      // Two rows for one hex: which is the plane is not knowable here.
      planes.delete(icao24);
      ambiguous.add(icao24);
      continue;
    }
    const code = f[ix["MFR MDL CODE"]] ?? "";
    const ref = acftRef.get(code);
    const nNumber = clean(f[ix["N-NUMBER"]]);
    const serial = clean(f[ix["SERIAL NUMBER"]]);
    planes.set(icao24, {
      icao24,
      registration: nNumber ? `N${nNumber}` : null,
      serial,
      code,
      manufacturerRaw: clean(ref?.manufacturer),
      modelRaw: clean(ref?.model),
      typecode: ingestTypecode(code, typecodeMap, ref?.model, serial ?? undefined),
      typecodeWithoutSerial: ingestTypecode(code, typecodeMap, ref?.model, undefined),
    });
  }
  if (rows < minRows) {
    throw new Error(`MASTER.txt has only ${rows} rows: the FAA download looks truncated`);
  }
  return { planes, rows, ambiguous };
}

/**
 * Stream tar1090-db's aircraft.csv (or .csv.gz): semicolon-separated, no
 * header, `icao24;registration;typecode;flags;description;...`. Keeps rows
 * with a registration or a type. Refuses fewer than `minRows` rows.
 */
export async function readTar1090Planes(
  path: string,
  minRows = MIN_TAR1090_ROWS,
): Promise<{ planes: Map<string, TarPlane>; rows: number }> {
  const file = createReadStream(path);
  const input = path.endsWith(".gz") ? file.pipe(createGunzip()) : file;
  const lines = createInterface({ input, crlfDelay: Number.POSITIVE_INFINITY });
  const planes = new Map<string, TarPlane>();
  let rows = 0;
  for await (const line of lines) {
    if (line === "") continue;
    rows++;
    const f = line.split(";");
    const icao24 = (f[0] ?? "").trim().toLowerCase();
    if (!/^[0-9a-f]{6}$/.test(icao24)) continue;
    const registration = clean(f[1]);
    const typecode = normType(f[2]);
    if (registration === null && typecode === null) continue;
    planes.set(icao24, {
      icao24,
      registration,
      typecode,
      military: (f[3] ?? "").trim().startsWith("1"),
    });
  }
  if (rows < minRows) {
    throw new Error(`tar1090-db has only ${rows} rows: the download looks truncated`);
  }
  return { planes, rows };
}

/** Download tar1090-db's aircraft.csv.gz to a fresh temp file. A failed download throws. */
export async function downloadTar1090File(): Promise<string> {
  const res = await fetch(TAR1090_CSV_URL, { signal: AbortSignal.timeout(5 * 60_000) });
  if (!res.ok) throw new Error(`tar1090-db download failed: HTTP ${res.status}`);
  const dir = mkdtempSync(join(tmpdir(), "tar1090-db-"));
  const path = join(dir, "aircraft.csv.gz");
  writeFileSync(path, Buffer.from(await res.arrayBuffer()));
  return path;
}

// ── Drift files (rule 3f) ────────────────────────────────────────────────────

/**
 * Model-code disagreements already reviewed at code level: every line of
 * `registry-drift-accepted.json`, and of `registry-drift-baseline.json` when
 * that file exists. The baseline is read defensively (its format is still
 * being settled): an object keyed by model code, or an array of objects with
 * a `code`; a line with `ours`/`theirs` covers only those types, a line
 * without them covers the whole code. Comment keys ("_...") are skipped.
 */
export function loadDriftCoverage(acceptedPath: string, baselinePath: string): DriftCoverage {
  const lines = new Map<string, { ours?: string | null; theirs?: string }[]>();
  const add = (code: string, line: { ours?: string | null; theirs?: string }) => {
    const list = lines.get(code) ?? [];
    list.push(line);
    lines.set(code, list);
  };
  if (existsSync(acceptedPath)) {
    for (const [code, a] of parseAcceptedDrift(readFileSync(acceptedPath, "utf8"))) {
      add(code, { ours: a.ours, theirs: a.theirs });
    }
  }
  if (existsSync(baselinePath)) {
    const parsed: unknown = JSON.parse(readFileSync(baselinePath, "utf8"));
    const entries: [string, unknown][] = Array.isArray(parsed)
      ? parsed.map((v) => [String((v as { code?: unknown })?.code ?? ""), v])
      : parsed && typeof parsed === "object"
        ? Object.entries(parsed as Record<string, unknown>)
        : [];
    for (const [code, v] of entries) {
      if (code === "" || code.startsWith("_")) continue;
      const o = v && typeof v === "object" ? (v as Record<string, unknown>) : {};
      add(code, {
        ours: o.ours === null || typeof o.ours === "string" ? (o.ours as string | null) : undefined,
        theirs: typeof o.theirs === "string" ? o.theirs : undefined,
      });
    }
  }
  return (code, ours, theirs) =>
    (lines.get(code) ?? []).some(
      (l) =>
        (l.ours === undefined || normType(l.ours) === normType(ours)) &&
        (l.theirs === undefined || normType(l.theirs) === normType(theirs)),
    );
}

// ── Database ─────────────────────────────────────────────────────────────────

/**
 * The whole registry, planner columns only, in keyset pages (one statement
 * per page keeps each well inside the pool's statement timeout).
 */
export async function loadRegistrySnapshot(
  db: Database | Tx,
  pageSize = 50_000,
): Promise<Map<string, OurEntry>> {
  const out = new Map<string, OurEntry>();
  let after = "";
  for (;;) {
    const page = await db
      .select({
        icao24: registry.icao24,
        registration: registry.registration,
        serial: registry.serial,
        manufacturerRaw: registry.manufacturerRaw,
        modelRaw: registry.modelRaw,
        typecode: registry.typecode,
        source: registry.source,
      })
      .from(registry)
      .where(gt(registry.icao24, after))
      .orderBy(asc(registry.icao24))
      .limit(pageSize);
    for (const r of page) out.set(r.icao24, r);
    if (page.length < pageSize) break;
    after = page[page.length - 1].icao24;
  }
  return out;
}

/** Caught planes: catches and distinct devices per hex. */
export async function loadCaught(db: Database | Tx): Promise<Map<string, CaughtInfo>> {
  const rows = await db
    .select({
      icao24: catches.icao24,
      catches: sql<number>`count(*)::integer`,
      devices: sql<number>`count(distinct ${catches.deviceId})::integer`,
    })
    .from(catches)
    .groupBy(catches.icao24);
  return new Map(rows.map((r) => [r.icao24, { catches: r.catches, devices: r.devices }]));
}

/** The current entry's start and the entry that ended there, for the decision hexes. */
export async function loadEntryDates(
  db: Database | Tx,
  icao24s: readonly string[],
): Promise<Map<string, EntryDates>> {
  const out = new Map<string, EntryDates>();
  if (icao24s.length === 0) return out;
  const current = await db
    .select({ icao24: registry.icao24, validFrom: registry.validFrom })
    .from(registry)
    .where(inArray(registry.icao24, [...icao24s]));
  for (const c of current) {
    let previous: EntryDates["previous"] = null;
    if (c.validFrom) {
      const h = (
        await db
          .select({
            registration: registryHistory.registration,
            typecode: registryHistory.typecode,
          })
          .from(registryHistory)
          .where(
            and(eq(registryHistory.icao24, c.icao24), eq(registryHistory.validTo, c.validFrom)),
          )
          .limit(1)
      )[0];
      previous = h ?? null;
    }
    out.set(c.icao24, { validFrom: c.validFrom, previous });
  }
  return out;
}

/** Typecode → tier, for the report. */
export async function loadRarities(db: Database | Tx): Promise<Map<string, string | null>> {
  const rows = await db
    .select({ typecode: typecodes.typecode, rarity: typecodes.rarity })
    .from(typecodes);
  return new Map(rows.map((r) => [r.typecode, r.rarity]));
}
