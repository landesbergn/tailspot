/**
 * Registry lookup drift: find the next "737 MAX typed as 737 NG" automatically.
 *
 * For every US plane in the FAA's MASTER.txt we compute the type our ingest
 * would store (model-code map plus the serial rule) and look up the type the
 * community database tar1090-db has for the same icao24. Planes are grouped by
 * FAA "MFR MDL CODE", because the lookup is per code: one wrong map entry
 * mistypes every plane filed under it.
 *
 * A code is a FINDING when
 *   - at least `minPlanes` of its planes have a tar1090 type, and
 *   - tar1090's most common type covers at least `minShare` of those, and
 *   - that type differs from ours (ours being unmapped counts as different).
 *
 * "Ours" for a code is its most common ingest type (it can vary inside one
 * code: the serial rule splits Challenger 300 and 350).
 *
 * tar1090 is sometimes the one that is wrong (it reads the R in "172R" as
 * retractable gear). Those codes go in data/registry-drift-accepted.json with
 * both types and a reason. A line stays quiet only while both types still
 * match: if either side changes for that code, the finding returns.
 *
 * Pure logic. The files and the network are in driftCli.ts and driftInput.ts.
 */

import { table } from "../reportText.js";

/** One US plane: what the FAA files it under and what our ingest makes of it. */
export interface DriftPlane {
  icao24: string;
  /** FAA "MFR MDL CODE". */
  code: string;
  /** "MAKE MODEL" as ACFTREF spells it, for the report. */
  aircraft: string;
  /** Our ICAO designator for it, or null when the lookup has none. */
  ours: string | null;
}

export interface DriftOptions {
  /** Fewest planes with a tar1090 type for a code to count. */
  minPlanes: number;
  /** Share of those planes the majority type must hold, 0 to 1. */
  minShare: number;
}

export const DEFAULT_DRIFT_OPTIONS: DriftOptions = { minPlanes: 5, minShare: 0.8 };

/** One accepted disagreement, keyed by FAA model code in the JSON file. */
export interface AcceptedDrift {
  ours: string | null;
  theirs: string;
  reason: string;
}

export interface CodeStats {
  code: string;
  aircraft: string;
  planes: number;
  /** Planes tar1090 has a type for. */
  tarTyped: number;
  /** How many distinct tar1090 types those planes have. */
  tarTypeCount: number;
  /** Planes where our type equals tar1090's. */
  equal: number;
  /** Our most common type for the code (null: unmapped). */
  ours: string | null;
  /** tar1090's most common type, and how many planes hold it. */
  theirs: string;
  theirsCount: number;
  /** Why tar1090 is wrong here, for an accepted disagreement. */
  reason?: string;
}

export interface DriftResult {
  findings: CodeStats[];
  /** Disagreements an accepted line covers. */
  accepted: CodeStats[];
  /** Accepted lines that no longer describe anything: the code agrees now, or its types moved. */
  staleAccepted: { code: string; line: AcceptedDrift; why: string }[];
  totalPlanes: number;
  planesWithTarType: number;
  codes: number;
}

// ── Inputs ───────────────────────────────────────────────────────────────────

/**
 * Parse tar1090-db's aircraft.csv: semicolon-separated, no header,
 * `icao24;registration;typecode;flags;description;...`. Returns icao24
 * (lowercase) → typecode (uppercase) for rows that have a type. Also returns
 * the row count, which the caller uses to refuse a truncated download.
 */
export function parseTar1090(csv: string): { types: Map<string, string>; rows: number } {
  const types = new Map<string, string>();
  let rows = 0;
  for (const line of csv.split(/\r?\n/)) {
    if (line === "") continue;
    rows++;
    const f = line.split(";");
    const icao24 = (f[0] ?? "").trim().toLowerCase();
    const type = (f[2] ?? "").trim().toUpperCase();
    if (!/^[0-9a-f]{6}$/.test(icao24) || type === "") continue;
    types.set(icao24, type);
  }
  return { types, rows };
}

/** Read the accepted-drift file. A malformed entry is an error, not silently ignored. */
export function parseAcceptedDrift(jsonText: string): Map<string, AcceptedDrift> {
  const parsed: unknown = JSON.parse(jsonText);
  const out = new Map<string, AcceptedDrift>();
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("registry-drift-accepted.json must be an object keyed by FAA model code");
  }
  for (const [code, raw] of Object.entries(parsed)) {
    if (code.startsWith("_")) continue; // room for a comment key
    const v = raw as Partial<AcceptedDrift> | null;
    const oursOk =
      v !== null && typeof v === "object" && (v.ours === null || typeof v.ours === "string");
    if (!v || !oursOk || typeof v.theirs !== "string" || typeof v.reason !== "string") {
      throw new Error(`registry-drift-accepted.json: bad entry for model code ${code}`);
    }
    out.set(code, { ours: v.ours as string | null, theirs: v.theirs, reason: v.reason });
  }
  return out;
}

// ── The check ────────────────────────────────────────────────────────────────

/** Most common key, ties broken alphabetically (null sorts last) so the answer is stable. */
function majority<T extends string | null>(counts: Map<T, number>): { key: T; count: number } {
  let best: { key: T; count: number } | undefined;
  for (const [key, count] of counts) {
    if (
      !best ||
      count > best.count ||
      (count === best.count && String(key ?? "￿") < String(best.key ?? "￿"))
    ) {
      best = { key, count };
    }
  }
  if (!best) throw new Error("majority of nothing");
  return best;
}

export function findDrift(
  planes: Iterable<DriftPlane>,
  tar: ReadonlyMap<string, string>,
  accepted: ReadonlyMap<string, AcceptedDrift>,
  opts: DriftOptions = DEFAULT_DRIFT_OPTIONS,
): DriftResult {
  interface Acc {
    aircraft: string;
    planes: number;
    equal: number;
    tarTyped: number;
    ours: Map<string | null, number>;
    theirs: Map<string, number>;
  }
  const byCode = new Map<string, Acc>();
  let totalPlanes = 0;
  let planesWithTarType = 0;
  for (const p of planes) {
    totalPlanes++;
    let a = byCode.get(p.code);
    if (!a) {
      a = {
        aircraft: p.aircraft,
        planes: 0,
        equal: 0,
        tarTyped: 0,
        ours: new Map(),
        theirs: new Map(),
      };
      byCode.set(p.code, a);
    }
    a.planes++;
    a.ours.set(p.ours, (a.ours.get(p.ours) ?? 0) + 1);
    const t = tar.get(p.icao24);
    if (t === undefined) continue;
    planesWithTarType++;
    a.tarTyped++;
    a.theirs.set(t, (a.theirs.get(t) ?? 0) + 1);
    if (t === p.ours) a.equal++;
  }

  const findings: CodeStats[] = [];
  const acceptedHits: CodeStats[] = [];
  const matched = new Set<string>();
  for (const [code, a] of byCode) {
    if (a.tarTyped < opts.minPlanes) continue;
    const top = majority(a.theirs);
    if (top.count / a.tarTyped < opts.minShare) continue;
    const ours = majority(a.ours).key;
    if (ours === top.key) continue;
    const stats: CodeStats = {
      code,
      aircraft: a.aircraft,
      planes: a.planes,
      tarTyped: a.tarTyped,
      tarTypeCount: a.theirs.size,
      equal: a.equal,
      ours,
      theirs: top.key,
      theirsCount: top.count,
    };
    const ok = accepted.get(code);
    if (ok && ok.ours === ours && ok.theirs === top.key) {
      acceptedHits.push({ ...stats, reason: ok.reason });
      matched.add(code);
    } else {
      findings.push(stats);
    }
  }
  const bySize = (x: CodeStats, y: CodeStats) =>
    y.planes - x.planes || x.code.localeCompare(y.code);
  findings.sort(bySize);
  acceptedHits.sort(bySize);

  const staleAccepted: DriftResult["staleAccepted"] = [];
  for (const [code, line] of accepted) {
    if (matched.has(code)) continue;
    const why = byCode.has(code)
      ? findings.some((f) => f.code === code)
        ? "the types for this code changed, so it is reported again as a finding"
        : "tar1090 and our lookup agree on this code now"
      : "no US plane has this model code any more";
    staleAccepted.push({ code, line, why });
  }
  return {
    findings,
    accepted: acceptedHits,
    staleAccepted,
    totalPlanes,
    planesWithTarType,
    codes: byCode.size,
  };
}

// ── Report ───────────────────────────────────────────────────────────────────

const typeLabel = (t: string | null) => t ?? "(unmapped)";
const pct = (n: number, d: number) => `${Math.round((n / d) * 100)}%`;

/** The line the workflow greps for: alone on a line when there is a finding. */
export const FINDINGS_MARKER = "FINDINGS";

export function renderDriftReport(
  r: DriftResult,
  today: string,
  opts: DriftOptions,
  /** Most findings listed in full; the count line above always has the total. */
  limit = 60,
): string {
  const out: string[] = [];
  out.push(`Registry lookup drift, ${today}.`, "");
  out.push(
    table(
      ["", "Count"],
      [
        ["US planes in the FAA registry", String(r.totalPlanes)],
        ["FAA model codes", String(r.codes)],
        ["Planes tar1090-db has a type for", String(r.planesWithTarType)],
        ["Codes where tar1090 disagrees with our lookup (findings)", String(r.findings.length)],
        ["Disagreements accepted as tar1090's mistake", String(r.accepted.length)],
      ],
    ),
    "",
  );
  out.push(
    `A code is a finding when at least ${opts.minPlanes} of its planes have a tar1090 type, tar1090's most common type holds at least ${Math.round(opts.minShare * 100)}% of them, and it differs from ours.`,
    "",
  );
  out.push("## Findings", "");
  if (r.findings.length === 0) {
    out.push("None.", "");
  } else {
    out.push(
      "For each code, decide who is right from the FAA model string (the FAA file is the authority on what the aircraft is). If ours is wrong, fix `tools/build-typecode-map.py` and regenerate the map. If tar1090 is wrong, add a line to `backend/data/registry-drift-accepted.json` with the reason.",
      "",
      table(
        [
          "Model code",
          "FAA aircraft",
          "Planes",
          "tar1090 types",
          "Ours = theirs",
          "Ours",
          "tar1090 majority",
        ],
        r.findings.map((f) => [
          f.code,
          f.aircraft,
          String(f.planes),
          `${f.tarTyped} planes, ${f.tarTypeCount} type${f.tarTypeCount === 1 ? "" : "s"}`,
          `${f.equal} of ${f.tarTyped}`,
          typeLabel(f.ours),
          `${f.theirs} (${f.theirsCount} of ${f.tarTyped}, ${pct(f.theirsCount, f.tarTyped)})`,
        ]),
        limit,
      ),
      "",
      "To accept one as tar1090's mistake, add to `backend/data/registry-drift-accepted.json`:",
      "",
      "```json",
      ...r.findings
        .slice(0, limit)
        .map(
          (f) =>
            `  ${JSON.stringify(f.code)}: { "ours": ${JSON.stringify(f.ours)}, "theirs": ${JSON.stringify(f.theirs)}, "reason": "" },`,
        ),
      "```",
      "",
    );
  }
  if (r.staleAccepted.length > 0) {
    out.push(
      "## Accepted lines that no longer apply",
      "",
      table(
        ["Model code", "Ours", "Theirs", "Why"],
        r.staleAccepted.map((s) => [s.code, typeLabel(s.line.ours), s.line.theirs, s.why]),
      ),
      "",
    );
  }
  if (r.accepted.length > 0) {
    out.push(
      "## Accepted (tar1090 is wrong here)",
      "",
      table(
        ["Model code", "FAA aircraft", "Planes", "Ours", "tar1090", "Reason"],
        r.accepted.map((a) => [
          a.code,
          a.aircraft,
          String(a.planes),
          typeLabel(a.ours),
          a.theirs,
          a.reason ?? "",
        ]),
      ),
      "",
    );
  }
  out.push(
    "## What this cannot see",
    "",
    "A wrong type that tar1090 shares, a code where tar1090 is split with no 80% majority, codes with fewer than the minimum typed planes, and anything outside the US.",
  );
  return `${out.join("\n")}\n`;
}
