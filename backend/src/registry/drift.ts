/**
 * Registry lookup drift: find the next "737 MAX typed as 737 NG" automatically.
 *
 * For every US plane in the FAA's MASTER.txt we compute the type our ingest
 * would store (model-code map plus the serial rule) and look up the type the
 * community database tar1090-db has for the same icao24. Planes are grouped by
 * FAA "MFR MDL CODE", because the lookup is per code: one wrong map entry
 * mistypes every plane filed under it.
 *
 * A code DISAGREES when
 *   - at least `minPlanes` of its planes have a tar1090 type, and
 *   - tar1090's most common type covers at least `minShare` of those, and
 *   - that type differs from ours.
 *
 * Disagreements come in two kinds. WRONG TYPE: our lookup gives a type and
 * tar1090's majority is a different one; these are the 737-MAX-class mistakes,
 * and a wrong-type disagreement in neither data file is a FINDING. UNMAPPED:
 * our lookup gives nothing. The daily import fills a missing type from tar1090
 * per plane, so these are gaps, not errors: they are counted and listed, and
 * never fail anything.
 *
 * "Ours" for a code is its most common ingest type (it can vary inside one
 * code: the serial rule splits Challenger 300 and 350).
 *
 * tar1090 is sometimes the one that is wrong (it reads the R in "172R" as
 * retractable gear). Those codes go in data/registry-drift-accepted.json with
 * both types and a reason ("decided: we are right"). Wrong-type
 * disagreements nobody has decided yet go in data/registry-drift-baseline.json
 * ("waiting for a decision"). Both files follow one rule: a line stays quiet
 * only while both types still match, so if either side changes for that code
 * it comes back as a new finding. A code is in one file, never both.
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

/** One wrong-type disagreement nobody has decided yet, keyed by FAA model code. */
export interface BaselineDrift {
  ours: string;
  theirs: string;
  /** Planes under the code when the line was added. */
  planes: number;
  /** YYYY-MM-DD the line was added. */
  added: string;
  /** Why it is not proven either way. */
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
  /** Wrong-type disagreements in neither file: these fail the pull-request check. */
  findings: CodeStats[];
  /** Wrong-type disagreements the baseline covers: waiting for a decision. */
  baseline: (CodeStats & { added: string; baselineReason: string })[];
  /** Disagreements an accepted line covers. */
  accepted: CodeStats[];
  /** Codes our lookup leaves unmapped where tar1090 has a majority type, biggest first. */
  unmapped: CodeStats[];
  /** Accepted lines that no longer describe anything: the code agrees now, or its types moved. */
  staleAccepted: { code: string; line: AcceptedDrift; why: string }[];
  /** Baseline lines that no longer describe anything (the map was fixed, or the types moved). */
  staleBaseline: { code: string; line: BaselineDrift; why: string }[];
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

/** Read the baseline file. A malformed entry is an error. */
export function parseBaselineDrift(jsonText: string): Map<string, BaselineDrift> {
  const parsed: unknown = JSON.parse(jsonText);
  const out = new Map<string, BaselineDrift>();
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("registry-drift-baseline.json must be an object keyed by FAA model code");
  }
  for (const [code, raw] of Object.entries(parsed)) {
    if (code.startsWith("_")) continue;
    const v = raw as Partial<BaselineDrift> | null;
    if (
      !v ||
      typeof v !== "object" ||
      typeof v.ours !== "string" ||
      typeof v.theirs !== "string" ||
      typeof v.planes !== "number" ||
      typeof v.added !== "string" ||
      !/^\d{4}-\d{2}-\d{2}$/.test(v.added) ||
      typeof v.reason !== "string"
    ) {
      throw new Error(`registry-drift-baseline.json: bad entry for model code ${code}`);
    }
    out.set(code, {
      ours: v.ours,
      theirs: v.theirs,
      planes: v.planes,
      added: v.added,
      reason: v.reason,
    });
  }
  return out;
}

/** A model code is decided (accepted) or undecided (baseline), never both. */
export function assertNoOverlap(
  accepted: ReadonlyMap<string, AcceptedDrift>,
  baseline: ReadonlyMap<string, BaselineDrift>,
): void {
  const both = [...baseline.keys()].filter((c) => accepted.has(c));
  if (both.length > 0) {
    throw new Error(
      `model code in both registry-drift-accepted.json and registry-drift-baseline.json: ${both.join(", ")}`,
    );
  }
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
  baseline: ReadonlyMap<string, BaselineDrift> = new Map(),
  opts: DriftOptions = DEFAULT_DRIFT_OPTIONS,
): DriftResult {
  assertNoOverlap(accepted, baseline);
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
  const baselineHits: DriftResult["baseline"] = [];
  const unmapped: CodeStats[] = [];
  const matched = new Set<string>();
  /** Why a code with planes did not count as a disagreement, for stale lines. */
  const notDisagreeing = new Map<string, string>();
  for (const [code, a] of byCode) {
    if (a.tarTyped < opts.minPlanes) {
      notDisagreeing.set(
        code,
        `only ${a.tarTyped} of its planes have a tar1090 type now (the minimum is ${opts.minPlanes}), so the code is not checked; the line may still be valid`,
      );
      continue;
    }
    const top = majority(a.theirs);
    if (top.count / a.tarTyped < opts.minShare) {
      notDisagreeing.set(
        code,
        `tar1090's most common type (${top.key}) holds only ${pct(top.count, a.tarTyped)} of its typed planes now (the minimum is ${Math.round(opts.minShare * 100)}%), so the code is not checked; the line may still be valid`,
      );
      continue;
    }
    const ours = majority(a.ours).key;
    if (ours === top.key) {
      notDisagreeing.set(code, "tar1090 and our lookup agree on this code now");
      continue;
    }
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
    const waiting = baseline.get(code);
    if (ok && ok.ours === ours && ok.theirs === top.key) {
      acceptedHits.push({ ...stats, reason: ok.reason });
      matched.add(code);
    } else if (ours === null) {
      unmapped.push(stats);
    } else if (waiting && waiting.ours === ours && waiting.theirs === top.key) {
      baselineHits.push({ ...stats, added: waiting.added, baselineReason: waiting.reason });
      matched.add(code);
    } else {
      findings.push(stats);
    }
  }
  const bySize = (x: CodeStats, y: CodeStats) =>
    y.planes - x.planes || x.code.localeCompare(y.code);
  findings.sort(bySize);
  acceptedHits.sort(bySize);
  baselineHits.sort(bySize);
  unmapped.sort(bySize);

  const whyStale = (code: string) =>
    byCode.has(code)
      ? findings.some((f) => f.code === code)
        ? "the types for this code changed, so it is reported again as a finding"
        : unmapped.some((f) => f.code === code)
          ? "our lookup has no type for this code now, so it is listed as unmapped"
          : (notDisagreeing.get(code) ?? "this code no longer disagrees")
      : "no US plane has this model code any more";
  const staleAccepted: DriftResult["staleAccepted"] = [];
  for (const [code, line] of accepted) {
    if (!matched.has(code)) staleAccepted.push({ code, line, why: whyStale(code) });
  }
  const staleBaseline: DriftResult["staleBaseline"] = [];
  for (const [code, line] of baseline) {
    if (!matched.has(code)) staleBaseline.push({ code, line, why: whyStale(code) });
  }
  return {
    findings,
    baseline: baselineHits,
    accepted: acceptedHits,
    unmapped,
    staleAccepted,
    staleBaseline,
    totalPlanes,
    planesWithTarType,
    codes: byCode.size,
  };
}

// ── Report ───────────────────────────────────────────────────────────────────

const typeLabel = (t: string | null) => t ?? "(unmapped)";
const pct = (n: number, d: number) => `${Math.round((n / d) * 100)}%`;

/** The line the workflow greps for: alone on a line when there is a new wrong-type finding. */
export const FINDINGS_MARKER = "FINDINGS";
/** Alone on a line when the baseline has lines waiting for a decision, or either file has a stale line (the weekly issue stays open). */
export const WAITING_MARKER = "WAITING";

/**
 * True when something is waiting for a person: a baseline line, or a stale
 * line in either file. The weekly issue stays open while this holds, so a dead
 * line is shown instead of silently closing the issue.
 */
export function hasWaiting(r: DriftResult): boolean {
  return r.baseline.length > 0 || r.staleBaseline.length > 0 || r.staleAccepted.length > 0;
}

/** Unmapped codes the report lists by name. */
const UNMAPPED_LIST_LIMIT = 30;

function statsRow(f: CodeStats): string[] {
  return [
    f.code,
    f.aircraft,
    String(f.planes),
    `${f.tarTyped} planes, ${f.tarTypeCount} type${f.tarTypeCount === 1 ? "" : "s"}`,
    `${f.equal} of ${f.tarTyped}`,
    typeLabel(f.ours),
    `${f.theirs} (${f.theirsCount} of ${f.tarTyped}, ${pct(f.theirsCount, f.tarTyped)})`,
  ];
}

const STATS_HEAD = [
  "Model code",
  "FAA aircraft",
  "Planes",
  "tar1090 types",
  "Ours = theirs",
  "Ours",
  "tar1090 majority",
];

export function renderDriftReport(
  r: DriftResult,
  today: string,
  opts: DriftOptions,
  /** Most new findings listed in full; the count table always has the total. */
  limit = 60,
): string {
  const out: string[] = [];
  const unmappedPlanes = r.unmapped.reduce((n, f) => n + f.planes, 0);
  out.push(`Registry lookup drift, ${today}.`, "");
  out.push(
    table(
      ["", "Count"],
      [
        ["US planes in the FAA registry", String(r.totalPlanes)],
        ["FAA model codes", String(r.codes)],
        ["Planes tar1090-db has a type for", String(r.planesWithTarType)],
        ["New wrong-type findings", String(r.findings.length)],
        ["Wrong-type, waiting for a decision (baseline)", String(r.baseline.length)],
        ["Wrong-type, accepted (tar1090 is wrong)", String(r.accepted.length)],
        [
          "Unmapped by us, tar1090 has a type (gaps)",
          `${r.unmapped.length} codes, ${unmappedPlanes} planes`,
        ],
      ],
    ),
    "",
  );
  out.push(
    `A code disagrees when at least ${opts.minPlanes} of its planes have a tar1090 type, tar1090's most common type holds at least ${Math.round(opts.minShare * 100)}% of them, and it differs from ours. **Wrong type** means our lookup gives a type and it is a different one: those are the mistakes. **Unmapped** means our lookup gives nothing.`,
    "",
  );
  out.push("## New findings (wrong type)", "");
  if (r.findings.length === 0) {
    out.push("None.", "");
  } else {
    out.push(
      "For each code, decide who is right from the FAA model string and the sources in the repo (DOC 8643 `AircraftTypes.json`, `tools/data/faa_aircraft_characteristics.xlsx`, the ACFTREF columns). If ours is wrong, fix `tools/build-typecode-map.py`, regenerate the map and extend `test/typecodeMap.test.ts`. If tar1090 is wrong, add a line to `backend/data/registry-drift-accepted.json` with the evidence. If it cannot be proven either way, add it to `backend/data/registry-drift-baseline.json` with the reason.",
      "",
      table(STATS_HEAD, r.findings.map(statsRow), limit),
      "",
      "Lines to paste (`accepted` file, or `baseline` file with `planes`, `added` and `reason`):",
      "",
      "```json",
      ...r.findings
        .slice(0, limit)
        .map(
          (f) =>
            `  ${JSON.stringify(f.code)}: { "ours": ${JSON.stringify(f.ours)}, "theirs": ${JSON.stringify(f.theirs)}, "planes": ${f.planes}, "added": ${JSON.stringify(today)}, "reason": "" },`,
        ),
      "```",
      "",
    );
  }
  out.push("## Waiting for a decision (baseline)", "");
  if (r.baseline.length === 0) {
    out.push("None.", "");
  } else {
    out.push(
      "Known wrong-type disagreements nobody has settled. A line goes away when the map is fixed so the two agree, or moves to the accepted file once someone proves tar1090 wrong.",
      "",
      table(
        [
          "Model code",
          "FAA aircraft",
          "Planes",
          "Ours",
          "tar1090 majority",
          "Since",
          "Why not proven",
        ],
        r.baseline.map((b) => [
          b.code,
          b.aircraft,
          String(b.planes),
          typeLabel(b.ours),
          `${b.theirs} (${pct(b.theirsCount, b.tarTyped)})`,
          b.added,
          b.baselineReason,
        ]),
        500,
      ),
      "",
    );
  }
  if (r.staleBaseline.length > 0 || r.staleAccepted.length > 0) {
    out.push(
      "## Lines that no longer apply",
      "",
      "Remove these from the data files (or, where the types moved, the code is listed above as a new finding).",
      "",
      table(
        ["File", "Model code", "Ours", "Theirs", "Why"],
        [
          ...r.staleBaseline.map((s) => ["baseline", s.code, s.line.ours, s.line.theirs, s.why]),
          ...r.staleAccepted.map((s) => [
            "accepted",
            s.code,
            typeLabel(s.line.ours),
            s.line.theirs,
            s.why,
          ]),
        ],
        500,
      ),
      "",
    );
  }
  out.push(
    "## Unmapped (gaps, never a failure)",
    "",
    `${r.unmapped.length} FAA model codes (${unmappedPlanes} planes) have no type in our map, where tar1090 has one. The daily import fills a missing type from tar1090 per plane, so these are gaps rather than errors. The ${Math.min(UNMAPPED_LIST_LIMIT, r.unmapped.length)} biggest:`,
    "",
  );
  if (r.unmapped.length > 0) {
    out.push(
      table(
        ["Model code", "FAA aircraft", "Planes", "tar1090 majority"],
        r.unmapped.map((f) => [
          f.code,
          f.aircraft,
          String(f.planes),
          `${f.theirs} (${pct(f.theirsCount, f.tarTyped)} of ${f.tarTyped})`,
        ]),
        UNMAPPED_LIST_LIMIT,
      ),
      "",
    );
  }
  if (r.accepted.length > 0) {
    out.push(
      "## Accepted (tar1090 is wrong here)",
      "",
      table(
        ["Model code", "FAA aircraft", "Planes", "Ours", "tar1090", "Evidence"],
        r.accepted.map((a) => [
          a.code,
          a.aircraft,
          String(a.planes),
          typeLabel(a.ours),
          a.theirs,
          a.reason ?? "",
        ]),
        500,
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
