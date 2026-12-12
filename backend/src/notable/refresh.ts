/**
 * Bring the notable list up to date, and say what changed.
 *
 *   npm run notable:refresh                         # fetch upstream and the FAA registry
 *   npm run notable:refresh -- --input pad.csv      # upstream from a saved copy
 *   npm run notable:refresh -- --faa-dir <dir>      # MASTER.txt and ACFTREF.txt already unzipped
 *   npm run notable:refresh -- --report report.md   # also write the report to a file
 *   npm run notable:refresh -- --dry-run            # report only, change no files
 *
 * It does three things:
 *
 *   1. Maps upstream's current list (the same rules as snapshot.ts) and
 *      writes the snapshot.
 *   2. Checks every US row against the FAA registry (registryAudit.ts) for
 *      registrations that may now be on a different aircraft.
 *   3. Prints a Markdown report of the difference from the committed
 *      snapshot: planes added, removed and changed, and the rows a person
 *      has to decide (registry mismatches, celebrity rows).
 *
 * It decides nothing about a mismatch. The report gives, for each one, the
 * line to paste to drop it (EXCLUDED_AIRFRAMES in reviewed.ts) or to keep it
 * (data/notable-registry-accepted.json). A kept row stays quiet until the
 * registry's record for it changes.
 *
 * It never deploys. The monthly workflow (.github/workflows/notable-refresh.yml)
 * runs it, pushes the new snapshot to a branch and opens an issue with the
 * report; a person reads it, opens the pull request and merges.
 *
 * The FAA download is about 73 MB. Its front end refuses requests without a
 * browser User-Agent. Both inputs are read as data only.
 */

import { execFileSync } from "node:child_process";
import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { parseAcftRef } from "../ingest/faa.js";
import { loadTypecodeMap } from "../ingest/typecodeMap.js";
import { parseCsv } from "./csv.js";
import {
  DEFAULT_NOTABLE_SNAPSHOT_PATH,
  parseNotableSnapshot,
  serializeNotableSnapshot,
} from "./directory.js";
import { CATEGORY_KINDS, NOTABLE_LABELS, type Notable, parsePlaneAlertCsv } from "./mapping.js";
import {
  type RegistryFinding,
  type UpstreamAirframe,
  auditAgainstRegistry,
  isUsIcao24,
  readFaaMaster,
  registrySignature,
} from "./registryAudit.js";
import { CELEBRITY_AIRFRAMES } from "./reviewed.js";
import { PLANE_ALERT_DB_CSV_URL } from "./snapshot.js";

const __dirname = dirname(fileURLToPath(import.meta.url));

export const FAA_REGISTRY_ZIP_URL = "https://registry.faa.gov/database/ReleasableAircraft.zip";
const BROWSER_USER_AGENT =
  "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36";

/** Keep-decisions for registry mismatches: icao24 → registry signature. */
export const REGISTRY_ACCEPTED_PATH = join(__dirname, "../../data/notable-registry-accepted.json");

/** The registry has about 300,000 aircraft. Fewer means a broken download. */
const MIN_FAA_ROWS = 200_000;
/** Refuse to shrink the list by more than this share in one run. */
const MAX_SHRINK = 0.1;
/** Longest list the report prints in full. */
const REPORT_LIST_LIMIT = 60;

type UpstreamRow = UpstreamAirframe & { category: string };

// ── Upstream ─────────────────────────────────────────────────────────────────

/** The per-airframe fields the registry check and the report read. */
export function parseUpstreamAirframes(csv: string): Map<string, UpstreamRow> {
  const rows = parseCsv(csv);
  const header = rows[0]?.map((h) => h.trim()) ?? [];
  const col = (name: string) => header.indexOf(name);
  const c = {
    icao: col("$ICAO"),
    registration: col("$Registration"),
    operator: col("$Operator"),
    type: col("$Type"),
    icaoType: col("$ICAO Type"),
    category: col("Category"),
  };
  const out = new Map<string, UpstreamRow>();
  if (c.icao < 0) return out;
  const field = (r: string[], i: number) => (i >= 0 ? (r[i] ?? "").trim() : "");
  for (let i = 1; i < rows.length; i++) {
    const r = rows[i];
    const icao24 = field(r, c.icao).toLowerCase();
    if (out.has(icao24)) continue; // first row wins, as in parsePlaneAlertCsv
    out.set(icao24, {
      icao24,
      registration: field(r, c.registration),
      operator: field(r, c.operator),
      type: field(r, c.type),
      icaoType: field(r, c.icaoType),
      category: field(r, c.category),
    });
  }
  return out;
}

/** Read the keep-decisions file. Anything that isn't a string value is ignored. */
export function parseRegistryAccepted(jsonText: string): Map<string, string> {
  const parsed: unknown = JSON.parse(jsonText);
  const out = new Map<string, string>();
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) return out;
  for (const [hex, signature] of Object.entries(parsed)) {
    if (typeof signature === "string") out.set(hex.toLowerCase(), signature);
  }
  return out;
}

/** The mismatches nobody has decided yet. */
export function undecidedMismatches(
  findings: RegistryFinding[],
  accepted: ReadonlyMap<string, string>,
): RegistryFinding[] {
  return findings.filter(
    (f) => f.verdict === "mismatch" && accepted.get(f.icao24) !== registrySignature(f.faa),
  );
}

// ── Report ───────────────────────────────────────────────────────────────────

export interface RefreshResult {
  before: ReadonlyMap<string, Notable>;
  after: ReadonlyMap<string, Notable>;
  upstream: ReadonlyMap<string, UpstreamRow>;
  /** Registry mismatches with no decision on file. */
  mismatches: RegistryFinding[];
  /** How many US rows the registry had a record for. */
  faaChecked: number;
}

/** Free text from upstream or the registry, made safe for one line of a report or comment. */
function oneLine(text: string): string {
  return (
    text
      .replace(/[\r\n`]+/g, " ")
      // An "@name" in a pull request body would notify a stranger on GitHub.
      .replace(/@/g, "(at)")
      .replace(/\*\//g, "")
      .trim()
  );
}

/** The EXCLUDED_AIRFRAMES line that drops a mismatch. */
export function exclusionLine(f: RegistryFinding, today: string): string {
  const was = [f.upstream.operator, f.upstream.type].filter((s) => s !== "").join(" ");
  const note = `${f.upstream.registration || f.faa.nNumber}: listed as ${was}, registry has a ${f.faaAircraft} (${f.faa.nNumber}, checked ${today})`;
  return `  "${f.icao24}", // ${oneLine(note)}`;
}

/** The notable-registry-accepted.json line that keeps a mismatch. */
export function acceptedLine(f: RegistryFinding): string {
  return `  ${JSON.stringify(f.icao24)}: ${JSON.stringify(registrySignature(f.faa))},`;
}

function describe(n: Notable | undefined): string {
  if (!n) return "";
  return n.name ? `${NOTABLE_LABELS[n.kind]} · ${n.name}` : NOTABLE_LABELS[n.kind];
}

function table(head: string[], rows: string[][]): string {
  // Upstream is community-edited: no cell may plant HTML, a link or an image.
  const cell = (text: string) =>
    oneLine(text)
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/([\\\[\]|])/g, "\\$1");
  const shown = rows.slice(0, REPORT_LIST_LIMIT);
  const lines = [
    `| ${head.join(" | ")} |`,
    `|${head.map(() => "---").join("|")}|`,
    ...shown.map((r) => `| ${r.map(cell).join(" | ")} |`),
  ];
  if (rows.length > shown.length) lines.push("", `…and ${rows.length - shown.length} more.`);
  return lines.join("\n");
}

const CELEBRITY_CATEGORY = Object.entries(CATEGORY_KINDS).find(([, k]) => k === "celebrity")?.[0];

/** True when the refresh found something a person has to decide. */
export function needsDecision(r: RefreshResult): boolean {
  return r.mismatches.length > 0 || lapsedCelebrities(r).length > 0;
}

function lapsedCelebrities(r: RefreshResult): string[] {
  return Object.keys(CELEBRITY_AIRFRAMES).filter((h) => r.after.get(h)?.kind !== "celebrity");
}

/** The Markdown report: what a person needs to read before merging. */
export function renderReport(r: RefreshResult, today: string): string {
  const reg = (hex: string) => r.upstream.get(hex)?.registration || hex;
  const added = [...r.after.keys()].filter((h) => !r.before.has(h));
  const removed = [...r.before.keys()].filter((h) => !r.after.has(h));
  const changed = [...r.after.keys()].filter((h) => {
    const b = r.before.get(h);
    return b !== undefined && describe(b) !== describe(r.after.get(h));
  });
  const lapsed = lapsedCelebrities(r);
  const unreviewed = added.filter(
    (h) =>
      r.upstream.get(h)?.category === CELEBRITY_CATEGORY && !Object.hasOwn(CELEBRITY_AIRFRAMES, h),
  );

  const out: string[] = [];
  out.push(`Notable list refresh, ${today}.`, "");
  out.push(
    table(
      ["", "Planes"],
      [
        ["On the list before", String(r.before.size)],
        ["On the list now", String(r.after.size)],
        ["Added by upstream", String(added.length)],
        ["Removed by upstream", String(removed.length)],
        ["Name or kind changed", String(changed.length)],
        ["US planes checked against the FAA registry", String(r.faaChecked)],
        ["Registration may be on another aircraft", String(r.mismatches.length)],
      ],
    ),
    "",
  );

  out.push("## Needs a decision", "");
  if (r.mismatches.length === 0 && lapsed.length === 0 && unreviewed.length === 0) {
    out.push("Nothing.", "");
  }
  if (r.mismatches.length > 0) {
    out.push(
      "**The registration may be on another aircraft.** The FAA registry shows a different aircraft type than upstream lists, under an owner whose name does not match. These are still on the list. For each one, either drop it or keep it:",
      "",
      table(
        ["Plane", "Listed as", "Registry now shows", "Registered owner", "Since"],
        r.mismatches.map((f) => [
          f.upstream.registration || f.faa.nNumber,
          `${f.upstream.operator} ${f.upstream.type}`.trim(),
          f.faaAircraft,
          f.faa.owner || "(none on record)",
          f.faa.certIssued || "(pending)",
        ]),
      ),
      "",
      "To drop (wrong aircraft), add its line to `EXCLUDED_AIRFRAMES` in `backend/src/notable/reviewed.ts` and remove its row from the snapshot:",
      "",
      "```ts",
      ...r.mismatches.map((f) => exclusionLine(f, today)),
      "```",
      "",
      "To keep (same owner under another name, or the same aircraft), add its line to `backend/data/notable-registry-accepted.json`. It is not reported again unless the registry's record changes:",
      "",
      "```json",
      ...r.mismatches.map(acceptedLine),
      "```",
      "",
    );
  }
  if (lapsed.length > 0) {
    out.push(
      "**Reviewed celebrities whose row changed upstream.** They are business jets until reviewed again, and the snapshot test fails until `reviewed.ts` is updated.",
      "",
      table(
        ["Plane", "Reviewed as", "Upstream now"],
        lapsed.map((h) => [
          reg(h),
          CELEBRITY_AIRFRAMES[h],
          r.upstream.get(h)?.operator || "(row removed)",
        ]),
      ),
      "",
    );
  }
  if (unreviewed.length > 0) {
    out.push(
      "**New in upstream's celebrity category.** Shown as business jets under upstream's name. To show one as a celebrity, add it to `CELEBRITY_AIRFRAMES` in `reviewed.ts`. Leaving them is fine.",
      "",
      table(
        ["Plane", "Upstream operator", "Type"],
        unreviewed.map((h) => [
          reg(h),
          r.upstream.get(h)?.operator ?? "",
          r.upstream.get(h)?.type ?? "",
        ]),
      ),
      "",
    );
  }

  if (added.length > 0) {
    out.push(
      "## Added",
      "",
      "Every name here will appear in the app.",
      "",
      table(
        ["Plane", "Shown as"],
        added.map((h) => [reg(h), describe(r.after.get(h))]),
      ),
      "",
    );
  }
  if (changed.length > 0) {
    out.push(
      "## Changed",
      "",
      table(
        ["Plane", "Was", "Now"],
        changed.map((h) => [reg(h), describe(r.before.get(h)), describe(r.after.get(h))]),
      ),
      "",
    );
  }
  if (removed.length > 0) {
    out.push(
      "## Removed",
      "",
      table(
        ["Hex", "Was"],
        removed.map((h) => [h, describe(r.before.get(h))]),
      ),
      "",
    );
  }

  out.push(
    "## What the registry check cannot see",
    "",
    "A registration that moved to another aircraft of the same type, an owner change on the same aircraft, and anything outside the US.",
    "",
    "Existing catches keep the kind and name frozen on their row. Nothing reaches players until the backend is deployed.",
  );
  return `${out.join("\n")}\n`;
}

// ── Inputs ───────────────────────────────────────────────────────────────────

async function fetchText(url: string): Promise<string> {
  const res = await fetch(url, { signal: AbortSignal.timeout(60_000) });
  if (!res.ok) throw new Error(`fetch failed: HTTP ${res.status} for ${url}`);
  return res.text();
}

/** Download and unzip the FAA registry into a fresh temp directory. */
async function downloadFaaRegistry(): Promise<string> {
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

function argValue(args: string[], flag: string): string | undefined {
  const i = args.indexOf(flag);
  return i >= 0 ? args[i + 1] : undefined;
}

async function main(): Promise<void> {
  const args = process.argv.slice(2);
  const dryRun = args.includes("--dry-run");
  const input = argValue(args, "--input");
  const output = argValue(args, "--output") ?? DEFAULT_NOTABLE_SNAPSHOT_PATH;
  const reportPath = argValue(args, "--report");
  const today = new Date().toISOString().slice(0, 10);

  const csv = input ? readFileSync(input, "utf8") : await fetchText(PLANE_ALERT_DB_CSV_URL);
  const after = parsePlaneAlertCsv(csv);
  if (after.size === 0) {
    throw new Error("no notable airframes parsed: is this the plane-alert-db CSV?");
  }
  const upstream = parseUpstreamAirframes(csv);
  const before = parseNotableSnapshot(readFileSync(DEFAULT_NOTABLE_SNAPSHOT_PATH, "utf8"));
  if (after.size < before.size * (1 - MAX_SHRINK)) {
    throw new Error(
      `the list would shrink from ${before.size} to ${after.size}: refusing, check upstream`,
    );
  }

  // The registry check, over the US rows on the list.
  const faaDir = argValue(args, "--faa-dir") ?? (await downloadFaaRegistry());
  const usRows: UpstreamAirframe[] = [];
  for (const hex of after.keys()) {
    const row = upstream.get(hex);
    if (row && isUsIcao24(hex)) usRows.push(row);
  }
  const { records, rowsRead } = await readFaaMaster(
    join(faaDir, "MASTER.txt"),
    new Set(usRows.map((r) => r.icao24)),
  );
  if (rowsRead < MIN_FAA_ROWS) {
    throw new Error(`MASTER.txt has only ${rowsRead} rows: the FAA download looks truncated`);
  }
  const acftRef = parseAcftRef(readFileSync(join(faaDir, "ACFTREF.txt"), "latin1"));
  const findings = auditAgainstRegistry(usRows, records, acftRef, loadTypecodeMap());
  const accepted = parseRegistryAccepted(readFileSync(REGISTRY_ACCEPTED_PATH, "utf8"));

  const result: RefreshResult = {
    before,
    after,
    upstream,
    mismatches: undecidedMismatches(findings, accepted),
    faaChecked: findings.length,
  };
  const report = renderReport(result, today);
  if (reportPath) writeFileSync(reportPath, report);
  console.log(report);

  if (dryRun) {
    console.log("dry run: no files changed");
    return;
  }
  // The date only moves when the rows do, so a run with no change leaves no diff.
  const rowsChanged = serializeNotableSnapshot(after, "") !== serializeNotableSnapshot(before, "");
  if (rowsChanged) {
    writeFileSync(output, serializeNotableSnapshot(after, today));
    console.log(`wrote ${output}`);
  } else {
    console.log("the list is unchanged: snapshot left as it is");
  }
  // For the workflow: open the report issue even when no row changed.
  if (needsDecision(result)) console.log("NEEDS_DECISION");
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((err) => {
    console.error(err);
    process.exit(1);
  });
}
