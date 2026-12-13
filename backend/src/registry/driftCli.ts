/**
 * Registry lookup drift check. See drift.ts for what it looks for.
 *
 *   npm run registry:drift                                  # download the FAA registry and tar1090-db
 *   npm run registry:drift -- --faa-dir <dir>               # MASTER.txt and ACFTREF.txt already unzipped
 *   npm run registry:drift -- --tar1090 <aircraft.csv[.gz]> # tar1090-db from a saved copy
 *   npm run registry:drift -- --report report.md            # also write the report to a file
 *   npm run registry:drift -- --limit all                   # list every finding (default: the 60 biggest)
 *
 * Exit code 0 whenever it ran, findings or not. When there is at least one
 * finding it prints the line FINDINGS on its own; the workflow greps for it.
 * A failed or truncated download exits non-zero.
 */

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { downloadFaaRegistry } from "../ingest/faaDownload.js";
import { loadTypecodeMap } from "../ingest/typecodeMap.js";
import {
  DEFAULT_DRIFT_OPTIONS,
  FINDINGS_MARKER,
  findDrift,
  parseAcceptedDrift,
  renderDriftReport,
} from "./drift.js";
import { downloadTar1090, readTar1090File, readUsPlanes } from "./driftInput.js";

const __dirname = dirname(fileURLToPath(import.meta.url));

/** Drift lines accepted as tar1090's mistake, keyed by FAA model code. */
export const DRIFT_ACCEPTED_PATH = join(__dirname, "../../data/registry-drift-accepted.json");

function argValue(args: string[], flag: string): string | undefined {
  const i = args.indexOf(flag);
  return i >= 0 ? args[i + 1] : undefined;
}

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  const reportPath = argValue(args, "--report");
  const tarPath = argValue(args, "--tar1090");
  const limitArg = argValue(args, "--limit");
  const limit = limitArg === "all" ? Number.POSITIVE_INFINITY : Number(limitArg ?? 60);
  if (!(limit > 0)) throw new Error(`--limit must be a positive number or "all", got ${limitArg}`);
  const today = new Date().toISOString().slice(0, 10);

  const faaDir = argValue(args, "--faa-dir") ?? (await downloadFaaRegistry());
  const tar = tarPath ? readTar1090File(tarPath) : await downloadTar1090();
  const planes = await readUsPlanes(faaDir, loadTypecodeMap());
  const accepted = parseAcceptedDrift(readFileSync(DRIFT_ACCEPTED_PATH, "utf8"));

  const result = findDrift(planes, tar.types, accepted, DEFAULT_DRIFT_OPTIONS);
  const report = renderDriftReport(result, today, DEFAULT_DRIFT_OPTIONS, limit);
  if (reportPath) writeFileSync(reportPath, report);
  console.log(report);
  if (result.findings.length > 0) console.log(FINDINGS_MARKER);
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
