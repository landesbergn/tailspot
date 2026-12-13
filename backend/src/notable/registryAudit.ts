/**
 * Check the US rows of the notable list against the FAA registry.
 *
 * A US icao24 is derived from the N-number. When a registration is reissued
 * to another aircraft, upstream's row keeps starring that hex, which now
 * belongs to something else (a Skycrane's old number on a crop-spraying
 * drone, say). This module finds those rows. refresh.ts acts on them.
 *
 * The verdict for a row the registry knows:
 *
 *   - `mismatch`: the registry's aircraft looks like a different type from
 *     the one upstream lists, and its owner shares no name with upstream's
 *     operator (or the registry names no owner). The star may be on the wrong
 *     plane. A person decides: the rule is a lead, not proof. Run against the
 *     hand audit of 2026-12-12 it also flagged new jets bought by the same
 *     owner under a differently named company (Michael Jordan's, Steve
 *     Ballmer's), so refresh.ts reports these and never drops them itself.
 *   - `replaced`: a different type, but the owner matches or sits behind a
 *     trustee. The owner bought a new aircraft and kept the number, so the
 *     star and the name are still right.
 *   - `ok`: the same type, as far as we can tell.
 *
 * A decision to keep a `mismatch` is recorded in
 * data/notable-registry-accepted.json as the registry record it was made on
 * (`registrySignature`). The row is then quiet until the registry's record
 * for that hex changes.
 *
 * What it cannot see: a registration that moved to another aircraft of the
 * same type, an owner change on the same aircraft, and anything outside the
 * US.
 */

import { createReadStream } from "node:fs";
import { createInterface } from "node:readline";
import { type AcftRef, headerIndex, splitFaaLine } from "../ingest/faa.js";

/** What upstream says about one airframe. */
export interface UpstreamAirframe {
  icao24: string;
  registration: string;
  operator: string;
  /** Free-text type, e.g. "S-64F Skycrane". */
  type: string;
  /** ICAO type designator, e.g. "S64". */
  icaoType: string;
}

/** What the FAA registry says about one hex. */
export interface FaaRecord {
  nNumber: string;
  mfrMdlCode: string;
  owner: string;
  otherNames: string[];
  /** YYYYMMDD, or "" when the certificate is pending. */
  certIssued: string;
}

export type RegistryVerdict = "mismatch" | "replaced" | "ok";

export interface RegistryFinding {
  icao24: string;
  verdict: RegistryVerdict;
  upstream: UpstreamAirframe;
  faa: FaaRecord;
  /** "MAKE MODEL" as the registry spells it. */
  faaAircraft: string;
}

/** US civil icao24 block. */
export function isUsIcao24(icao24: string): boolean {
  return icao24 >= "a00001" && icao24 <= "afffff";
}

/**
 * Stream MASTER.txt and keep the records for the wanted hexes. The file is
 * about 300 MB, so it is never held whole. Returns the records and the number
 * of data rows read, which the caller uses to refuse a truncated download.
 */
export async function readFaaMaster(
  path: string,
  wanted: ReadonlySet<string>,
): Promise<{ records: Map<string, FaaRecord>; rowsRead: number }> {
  const records = new Map<string, FaaRecord>();
  let rowsRead = 0;
  let ix: Record<string, number> | undefined;
  const lines = createInterface({ input: createReadStream(path, { encoding: "latin1" }) });
  for await (const line of lines) {
    if (!ix) {
      ix = headerIndex(line);
      for (const col of [
        "N-NUMBER",
        "MFR MDL CODE",
        "NAME",
        "CERT ISSUE DATE",
        "MODE S CODE HEX",
      ]) {
        if (ix[col] === undefined) throw new Error(`MASTER.txt has no "${col}" column`);
      }
      continue;
    }
    if (line.trim() === "") continue;
    rowsRead++;
    const f = splitFaaLine(line);
    const hex = (f[ix["MODE S CODE HEX"]] ?? "").toLowerCase();
    if (!wanted.has(hex)) continue;
    const otherNames: string[] = [];
    for (let k = 1; k <= 5; k++) {
      const v = f[ix[`OTHER NAMES(${k})`]] ?? "";
      if (v !== "") otherNames.push(v);
    }
    records.set(hex, {
      nNumber: `N${f[ix["N-NUMBER"]] ?? ""}`,
      mfrMdlCode: f[ix["MFR MDL CODE"]] ?? "",
      owner: f[ix.NAME] ?? "",
      otherNames,
      certIssued: f[ix["CERT ISSUE DATE"]] ?? "",
    });
  }
  return { records, rowsRead };
}

// ── Same aircraft type? ──────────────────────────────────────────────────────

/** ICAO designators that name one airframe family closely enough. */
const EQUIVALENT_TYPES: ReadonlySet<string>[] = [
  new Set(["PA27", "PA23"]),
  new Set(["T206", "C206"]),
  new Set(["FA8X", "FA7X"]),
  new Set(["LJ40", "LJ45"]),
  new Set(["CL35", "CL30"]),
  new Set(["U21", "BE9L"]),
];

/**
 * Manufacturer names that mean the same maker, through mergers, licences and
 * the registry's spellings. Used only when the registry's model has no ICAO
 * designator in our map. Generous on purpose: a false match keeps a star.
 */
const MANUFACTURER_GROUPS: ReadonlySet<string>[] = [
  [
    "bombardier",
    "canadair",
    "learjet",
    "lear",
    "gates",
    "de",
    "dehavilland",
    "havilland",
    "short",
    "shorts",
  ],
  ["gulfstream", "grumman", "iai", "israel", "rockwell", "aero", "north", "american", "schweizer"],
  [
    "hawker",
    "beechcraft",
    "beech",
    "raytheon",
    "british",
    "bae",
    "textron",
    "cessna",
    "bell",
    "de",
  ],
  [
    "airbus",
    "eurocopter",
    "aerospatiale",
    "mbb",
    "mbb-bk",
    "sud",
    "american",
    "aerospatiale/alenia",
    "atr",
    "messerschmitt-bolkow-blohm",
  ],
  ["leonardo", "agusta", "agustawestland", "westland", "alenia", "aermacchi", "finmeccanica"],
  [
    "boeing",
    "mcdonnell",
    "douglas",
    "stearman",
    "hughes",
    "md",
    "north",
    "vertol",
    "boeing-stearman",
  ],
  ["lockheed", "general", "lockheed-martin", "martin"],
  ["sikorsky", "schweizer", "pzl", "erickson"],
  ["viking", "de", "dehavilland", "havilland", "bombardier", "canadair", "dhc"],
  ["air", "airtractor", "at"],
  ["daher", "socata", "eads", "kodiak", "quest"],
  ["mitsubishi", "mhi", "beechcraft", "raytheon", "hawker"],
  ["honda", "hondajet"],
  ["dassault", "dassault-breguet", "dornier"],
  ["wsk", "wsk-pzl", "pzl", "mikoyan", "mikoyan-gurevich", "poland", "state"],
  ["consolidated", "convair", "vultee", "consolidated-vultee"],
  ["curtiss", "curtiss-wright"],
  ["fairchild", "swearingen", "fairchild-dornier", "dornier"],
  ["britten-norman", "britten", "pilatus"],
  ["saab", "saab-scania"],
  ["zlt", "zeppelin", "goodyear"],
].map((g) => new Set(g));

function makerWords(text: string): Set<string> {
  return new Set(text.toLowerCase().match(/[a-z][a-z\-/]*/g) ?? []);
}

function sameManufacturer(upstreamType: string, faaAircraft: string): boolean {
  const a = makerWords(upstreamType);
  const b = makerWords(faaAircraft);
  for (const w of a) if (b.has(w)) return true;
  return MANUFACTURER_GROUPS.some(
    (g) => [...a].some((w) => g.has(w)) && [...b].some((w) => g.has(w)),
  );
}

/** True when the registry's aircraft could be the one upstream lists. */
export function sameAircraftType(
  upstream: UpstreamAirframe,
  faaIcaoType: string | undefined,
  faaAircraft: string,
): boolean {
  if (faaIcaoType) {
    const up = upstream.icaoType.trim().toUpperCase();
    // No designator upstream: nothing to compare, so no finding.
    if (up === "") return true;
    if (up === faaIcaoType || EQUIVALENT_TYPES.some((s) => s.has(up) && s.has(faaIcaoType))) {
      return true;
    }
    // The designators differ, but upstream's are hand-typed and our map has
    // gaps (a Citation X filed as C56X, a G600 as GLF6). The same maker and a
    // shared model number is the same aircraft: "Commander 690" and "690B".
    return sameManufacturer(upstream.type, faaAircraft) && sharesModelNumber(upstream, faaAircraft);
  }
  return sameManufacturer(upstream.type, faaAircraft);
}

function modelNumbers(text: string): string[] {
  return text.match(/\d{2,}/g) ?? [];
}

function sharesModelNumber(upstream: UpstreamAirframe, faaAircraft: string): boolean {
  const faa = new Set(modelNumbers(faaAircraft));
  return modelNumbers(`${upstream.type} ${upstream.icaoType}`).some((n) => faa.has(n));
}

// ── Same owner? ──────────────────────────────────────────────────────────────

/** Words that say nothing about who an owner is. */
const GENERIC_OWNER_WORDS: ReadonlySet<string> = new Set(
  "llc inc corp co company corporation aviation air trustee tr trust ltd lp the of and services service group holdings leasing aircraft na bank usa us america american international intl flight jet jets partners enterprises management operations department dept state county city university national association systems solutions".split(
    " ",
  ),
);

/** Registrants that hold title for someone else, so the name tells us nothing. */
const TRUSTEE_MARKERS = [
  "TRUSTEE",
  "BANK OF UTAH",
  "WILMINGTON TRUST",
  "TVPX",
  "WELLS FARGO",
  "PNC BANK",
  "BANC OF AMERICA",
  "UMB BANK",
  "REGISTRATION PENDING",
];

/** Upstream operators that name nobody, so there is no owner to compare. */
const NO_OWNER_WORDS: ReadonlySet<string> = new Set(["private", "unknown", "owner", "corporate"]);

function ownerWords(text: string): string[] {
  const words =
    text
      .toLowerCase()
      .replace(/'/g, "")
      .match(/[a-z0-9]+/g) ?? [];
  return words.filter((w) => w.length > 1 && !GENERIC_OWNER_WORDS.has(w) && !NO_OWNER_WORDS.has(w));
}

/**
 * True when the registry's owner could be upstream's operator: a shared word,
 * a shared five-letter stem, a trustee, or an upstream operator that names
 * nobody ("Private"). A clear mismatch or a registry record with no owner
 * returns false.
 */
export function ownerCouldMatch(operator: string, faa: FaaRecord): boolean {
  const faaNames = [faa.owner, ...faa.otherNames].join(" ");
  // No owner on record (a pending or reserved registration): unknown, which
  // is not a match.
  if (faa.owner === "") return false;
  if (TRUSTEE_MARKERS.some((t) => faaNames.toUpperCase().includes(t))) return true;
  const a = ownerWords(operator);
  const b = ownerWords(faaNames);
  if (a.length === 0 || b.length === 0) return true;
  return a.some((x) =>
    b.some(
      (y) =>
        x === y ||
        (x.length >= 5 &&
          y.length >= 5 &&
          (x.startsWith(y.slice(0, 5)) || y.startsWith(x.slice(0, 5)))),
    ),
  );
}

// ── The audit ────────────────────────────────────────────────────────────────

/**
 * Give a verdict for every airframe the registry has a record for. Airframes
 * with no record (government and military aircraft, deregistered ones) get no
 * finding: no aircraft should be sending those codes.
 */
export function auditAgainstRegistry(
  airframes: Iterable<UpstreamAirframe>,
  master: ReadonlyMap<string, FaaRecord>,
  acftRef: ReadonlyMap<string, AcftRef>,
  typecodeMap: ReadonlyMap<string, string>,
): RegistryFinding[] {
  const findings: RegistryFinding[] = [];
  for (const upstream of airframes) {
    const faa = master.get(upstream.icao24);
    if (!faa) continue;
    const ref = acftRef.get(faa.mfrMdlCode);
    const faaAircraft = ref ? `${ref.manufacturer} ${ref.model}`.trim() : "";
    // A model code the reference file doesn't know: nothing to compare.
    const sameType =
      !ref || sameAircraftType(upstream, typecodeMap.get(faa.mfrMdlCode), faaAircraft);
    const verdict: RegistryVerdict = sameType
      ? "ok"
      : ownerCouldMatch(upstream.operator, faa)
        ? "replaced"
        : "mismatch";
    findings.push({ icao24: upstream.icao24, verdict, upstream, faa, faaAircraft });
  }
  return findings;
}

/**
 * The registry record a keep-decision was made on. If the number, the model
 * or the owner changes, the signature changes and the row is reported again.
 */
export function registrySignature(faa: FaaRecord): string {
  return [faa.nNumber, faa.mfrMdlCode, faa.owner].join("|");
}
