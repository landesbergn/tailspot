/**
 * Download the FAA Releasable Aircraft Database. Shared by the notable refresh,
 * the registry drift check and the daily registry import.
 *
 * The zip is about 73 MB. The FAA front end (Akamai) refuses requests without
 * a browser User-Agent. The contents are read as data only.
 */

import { execFileSync } from "node:child_process";
import { mkdtempSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

export const FAA_REGISTRY_ZIP_URL = "https://registry.faa.gov/database/ReleasableAircraft.zip";
const BROWSER_USER_AGENT =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36";

/** The registry has about 300,000 aircraft. Fewer means a broken download. */
export const MIN_FAA_ROWS = 200_000;

/** Download and unzip the FAA registry into a fresh temp directory. */
export async function downloadFaaRegistry(): Promise<string> {
  const dir = mkdtempSync(join(tmpdir(), "faa-registry-"));
  const res = await fetch(FAA_REGISTRY_ZIP_URL, {
    headers: { "User-Agent": BROWSER_USER_AGENT },
    signal: AbortSignal.timeout(10 * 60_000),
  });
  if (!res.ok) throw new Error(`FAA registry download failed: HTTP ${res.status}`);
  const zip = join(dir, "ReleasableAircraft.zip");
  writeFileSync(zip, Buffer.from(await res.arrayBuffer()));
  // Only the two files we read, by name, into the fresh directory.
  execFileSync("unzip", ["-o", "-q", zip, "MASTER.txt", "ACFTREF.txt", "-d", dir]);
  return dir;
}
