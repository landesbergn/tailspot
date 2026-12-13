/**
 * Inputs for the registry drift check: the FAA's US planes with our computed
 * type, and tar1090-db's types. See drift.ts for the check itself.
 */

import { createReadStream, readFileSync } from "node:fs";
import { join } from "node:path";
import { createInterface } from "node:readline";
import { gunzipSync } from "node:zlib";
import { headerIndex, ingestTypecode, parseAcftRef, splitFaaLine } from "../ingest/faa.js";
import { MIN_FAA_ROWS } from "../ingest/faaDownload.js";
import type { TypecodeMap } from "../ingest/typecodeMap.js";
import { type DriftPlane, parseTar1090 } from "./drift.js";

export const TAR1090_CSV_URL =
  "https://raw.githubusercontent.com/wiedehopf/tar1090-db/csv/aircraft.csv.gz";

/** tar1090-db has about 650,000 rows. Far fewer means a broken download. */
export const MIN_TAR1090_ROWS = 400_000;

/**
 * Stream MASTER.txt and compute, for every plane with a Mode S hex, the type
 * our ingest would store (the same function the ingest calls). Refuses a
 * truncated file.
 */
export async function readUsPlanes(
  faaDir: string,
  typecodeMap: TypecodeMap,
): Promise<DriftPlane[]> {
  const acftRef = parseAcftRef(readFileSync(join(faaDir, "ACFTREF.txt"), "latin1"));
  const planes: DriftPlane[] = [];
  let rows = 0;
  let ix: Record<string, number> | undefined;
  const lines = createInterface({
    input: createReadStream(join(faaDir, "MASTER.txt"), { encoding: "latin1" }),
    crlfDelay: Number.POSITIVE_INFINITY,
  });
  for await (const line of lines) {
    if (!ix) {
      ix = headerIndex(line);
      for (const col of ["MFR MDL CODE", "MODE S CODE HEX", "SERIAL NUMBER"]) {
        if (ix[col] === undefined) throw new Error(`MASTER.txt has no "${col}" column`);
      }
      continue;
    }
    if (line.trim() === "") continue;
    rows++;
    const f = splitFaaLine(line);
    const hex = (f[ix["MODE S CODE HEX"]] ?? "").toLowerCase();
    if (!/^[0-9a-f]{6}$/.test(hex)) continue;
    const code = f[ix["MFR MDL CODE"]] ?? "";
    const ref = acftRef.get(code);
    planes.push({
      icao24: hex,
      code,
      aircraft: ref ? `${ref.manufacturer} ${ref.model}`.trim() : "(not in ACFTREF)",
      ours: ingestTypecode(code, typecodeMap, ref?.model, f[ix["SERIAL NUMBER"]]),
    });
  }
  if (rows < MIN_FAA_ROWS) {
    throw new Error(`MASTER.txt has only ${rows} rows: the FAA download looks truncated`);
  }
  return planes;
}

/** Read tar1090-db's aircraft.csv, or the .csv.gz, from a file. */
export function readTar1090File(path: string): { types: Map<string, string>; rows: number } {
  const raw = readFileSync(path);
  const text = path.endsWith(".gz") ? gunzipSync(raw).toString("utf8") : raw.toString("utf8");
  return checkedTar1090(text);
}

/** Download tar1090-db's aircraft.csv.gz. A failed or short download throws. */
export async function downloadTar1090(): Promise<{ types: Map<string, string>; rows: number }> {
  const res = await fetch(TAR1090_CSV_URL, { signal: AbortSignal.timeout(5 * 60_000) });
  if (!res.ok) throw new Error(`tar1090-db download failed: HTTP ${res.status}`);
  // A truncated gzip stream throws here.
  const text = gunzipSync(Buffer.from(await res.arrayBuffer())).toString("utf8");
  return checkedTar1090(text);
}

function checkedTar1090(text: string): { types: Map<string, string>; rows: number } {
  const parsed = parseTar1090(text);
  if (parsed.rows < MIN_TAR1090_ROWS) {
    throw new Error(`tar1090-db has only ${parsed.rows} rows: the download looks truncated`);
  }
  return parsed;
}
