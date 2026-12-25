/**
 * The daily registry import, step 1 of 2: the PLANNER. Pure: the registry as
 * it is, the FAA file, tar1090-db, which planes have been caught and the
 * review decisions go in; a list of planned writes and a review list come
 * out. Nothing here touches the database (importApply.ts does the writes).
 *
 * The rules (Noah, 2026-12-13; backend/README.md, "Daily registry import"):
 *
 *   1  Plane not in the registry: insert (FAA values if the hex is in the FAA
 *      file, else tar1090's).
 *   2  We have no type (or no registration) and a source does: fill it.
 *   3  US plane (hex in the FAA file). Our type for it is `ingestTypecode()`;
 *      the FAA file wins over tar1090.
 *      3a  stored serial = FAA serial: same aircraft; a different type is a
 *          CORRECTION.
 *      3b  stored serial set and different: CHANGE, dated now.
 *      3c  stored serial null: store it. Same raw model names as the FAA
 *          file: a type difference is our lookup's, CORRECTION. Names differ
 *          (or none stored): uncaught, take the FAA values; caught, REVIEW
 *          and write only what is not in dispute.
 *      3d  FAA has no type for the model code: keep ours (rule 2 may fill
 *          from tar1090 when we have none).
 *      3e  US plane that has left the FAA file: leave the row alone.
 *      3f  tar1090 disagrees with the FAA type: FAA wins, nothing written;
 *          REVIEW only when caught and the drift files do not already cover
 *          the model code.
 *   4  Other planes, from tar1090:
 *      4a  registration differs (both set): CHANGE, dated now; caught, also
 *          an information line on the review list.
 *      4b  same registration, different type: uncaught, CORRECTION; caught,
 *          REVIEW, nothing written.
 *   5  Review decisions (data/registry-review-decisions.json): an answered
 *      line whose signature still matches is applied or kept quiet; one
 *      that no longer matches brings its line back.
 *
 * Normalisation: typecodes are trimmed and uppercased; registrations and
 * serials are compared with everything but letters and digits stripped,
 * uppercased. A blank or absent source value never overwrites a value we
 * have: every write below is built only from non-null source values.
 *
 * One planned action per plane at most, so the change log has one line per
 * written row and undo is a per-row restore.
 */

import { type ReviewDecision, UNATTENDED_BY } from "./reviewDecisions.js";

// ── Inputs ───────────────────────────────────────────────────────────────────

/** The registry's current entry for a hex, as the planner needs it. */
export interface OurEntry {
  icao24: string;
  registration: string | null;
  serial: string | null;
  manufacturerRaw: string | null;
  modelRaw: string | null;
  typecode: string | null;
  source: string;
}

/** One US plane from MASTER.txt + ACFTREF.txt. */
export interface FaaPlane {
  icao24: string;
  /** "N" + N-number. */
  registration: string | null;
  serial: string | null;
  /** FAA "MFR MDL CODE". */
  code: string;
  manufacturerRaw: string | null;
  modelRaw: string | null;
  /** `ingestTypecode()` for the row: our lookup's type, null when unmapped. */
  typecode: string | null;
  /**
   * `ingestTypecode()` WITHOUT the serial number: the model code's type
   * alone. Differs from `typecode` only where a serial rule splits the code
   * (the Challenger 300/350); there equal model names do not prove equal
   * aircraft. Undefined = not computed (treated as equal to `typecode`).
   */
  typecodeWithoutSerial?: string | null;
}

/** One tar1090-db row that carries a registration or a type. */
export interface TarPlane {
  icao24: string;
  registration: string | null;
  typecode: string | null;
  /** tar1090's military flag. */
  military: boolean;
}

export interface CaughtInfo {
  catches: number;
  devices: number;
}

/** Dates the decision rules need for one hex (only loaded for decision hexes). */
export interface EntryDates {
  /** The current entry's start; null = since before dates were tracked. */
  validFrom: Date | null;
  /** The history row that ended exactly at `validFrom`, if any. */
  previous: { registration: string | null; typecode: string | null } | null;
}

/** Is a tar1090 type for this FAA model code a known, already-reviewed disagreement? */
export type DriftCoverage = (code: string, ours: string | null, theirs: string) => boolean;

export interface PlanInput {
  registry: ReadonlyMap<string, OurEntry>;
  faa: ReadonlyMap<string, FaaPlane>;
  tar: ReadonlyMap<string, TarPlane>;
  caught: ReadonlyMap<string, CaughtInfo>;
  decisions?: ReadonlyMap<string, ReviewDecision>;
  entryDates?: ReadonlyMap<string, EntryDates>;
  driftCovered?: DriftCoverage;
  /**
   * Hexes that appear on more than one MASTER.txt row. Which row is the
   * plane is ambiguous, so nothing is planned for them; they are counted.
   */
  faaAmbiguous?: ReadonlySet<string>;
  /**
   * Typecode → tier and the notable hexes. With them, an unattended answer
   * (`by` = UNATTENDED_BY) on a line that is the owner's is held, not applied.
   */
  rarity?: ReadonlyMap<string, string | null>;
  notable?: ReadonlySet<string>;
  /** "Dated now": when a change seen in this run starts. */
  now: Date;
}

// ── Outputs ──────────────────────────────────────────────────────────────────

export type ActionKind = "insert" | "fill" | "correction" | "change" | "decision";

/** The entry fields a write sets. In an update, absent = unchanged and never null. */
export interface EntryFields {
  registration?: string | null;
  serial?: string | null;
  manufacturerRaw?: string | null;
  modelRaw?: string | null;
  typecode?: string | null;
  source?: string;
}

export interface PlannedAction {
  icao24: string;
  /** What the change log records. */
  kind: ActionKind;
  /**
   * How it is written: insert a row; update fields in place (fills and
   * corrections, no history); change (end the entry, start a new one at
   * `at`); backdate (move a recorded change's start back to `at`).
   */
  op: "insert" | "update" | "change" | "backdate";
  /** Rule labels that produced it (see RULE_LABELS). */
  rules: string[];
  caught: boolean;
  /** insert: the new row. update: only the fields that change. change: the new entry. */
  fields: EntryFields;
  /** The row before; null for an insert. */
  before: OurEntry | null;
  /** change / backdate: when the new entry starts. */
  at?: Date;
  /** The type of the plane's catches moves, so a caught plane needs a re-score. */
  typeChanged: boolean;
  /** Set when a review decision made this action. */
  decision?: ReviewDecision;
}

export type ReviewRule = "3c" | "3f" | "4a" | "4b";

/** One line of the review list. */
export interface ReviewLine {
  icao24: string;
  rule: ReviewRule;
  /** An information line (4a): the change was applied, the date may need back-dating. */
  info: boolean;
  /** What the registry says (after this run's writes). */
  ours: { registration: string | null; typecode: string | null };
  /** What the other source says. */
  theirs: { source: "faa" | "tar1090"; registration: string | null; typecode: string | null };
  caught: CaughtInfo;
  military: boolean;
  /** Set when the line is the owner's; "tier" leaves `keep_ours` to an unattended reviewer. */
  owner?: OwnerKind;
  /** FAA model code and names, for US planes. */
  faa?: { code: string; aircraft: string };
  /** For 4a: when the change was dated. */
  changedAt?: Date;
  /** A decision on this hex that no longer matches. */
  staleDecision?: ReviewDecision;
  /** Why the line is here, when the rule alone does not say. */
  why?: string;
}

export interface DecisionOutcome {
  decision: ReviewDecision;
  /** applied: written this run. quiet: in force, nothing to do. stale: no longer matches. obsolete: stale and the plane has no disagreement any more. held: an unattended answer on a line that is the owner's; ignored. */
  state: "applied" | "quiet" | "stale" | "obsolete" | "held";
  why: string;
}

export interface ImportPlan {
  actions: PlannedAction[];
  review: ReviewLine[];
  /** Planes per rule label, including outcomes that write nothing. */
  counts: Record<string, number>;
  decisions: DecisionOutcome[];
  /** Sizes, for the report. */
  inputs: { registry: number; faa: number; tar: number; caught: number };
}

/** What each rule label means, in the report's words. */
export const RULE_LABELS: Record<string, string> = {
  "1-faa": "1. New plane, inserted from the FAA file",
  "1-tar1090": "1. New plane, inserted from tar1090-db",
  "2-type": "2. Type filled (we had none)",
  "2-registration": "2. Registration filled (we had none)",
  "3a": "3a. US, same serial, type corrected",
  "3b": "3b. US, different serial: new aircraft, change dated today",
  "3c-serial": "3c. US, serial stored for the first time",
  "3c-model": "3c. US, no serial yet, same FAA model, type corrected",
  "3c-other": "3c. US, no serial yet, FAA model differs, not caught: FAA values taken",
  "3c-review": "3c. US, no serial yet, FAA model differs, caught, types differ: review",
  "3c-serial-rule":
    "3c. US, no serial yet, caught, the type differs only by the serial rule (Challenger 300/350): review",
  "3c-unproven":
    "3c. US, no serial yet, caught, FAA model differs or none stored, no type to decide: identity unproven, nothing written",
  "faa-duplicate": "The hex appears more than once in the FAA file: ambiguous, nothing written",
  "3-details": "3. US, registration or FAA model names corrected (no type change)",
  "3d": "3d. US, FAA model code unmapped: our type kept",
  "3e": "3e. US, no longer in the FAA file: left alone",
  "3f": "3f. US, tar1090 disagrees with the FAA type: FAA kept",
  "3f-covered": "3f. ... and the drift files already cover the model code",
  "3f-review": "3f. ... caught and not covered: review",
  "4a": "4a. Other, registration changed: change dated today",
  "4a-info": "4a. ... caught: information line on the review list",
  "4b": "4b. Other, same registration, type corrected (not caught)",
  "4b-review": "4b. Other, same registration, different type, caught: review",
  "decision:take_theirs": "5. Review decision applied: take theirs (correction)",
  "decision:take_theirs_as_change": "5. Review decision applied: take theirs as a change",
  "decision:backdate": "5. Review decision applied: change back-dated",
};

// ── Normalisation ────────────────────────────────────────────────────────────

/** Trimmed, uppercased; blank = null. */
export function normType(s: string | null | undefined): string | null {
  const t = (s ?? "").trim().toUpperCase();
  return t === "" ? null : t;
}

/** Registrations and serials compare on letters and digits only, uppercased. */
export function regKey(s: string | null | undefined): string | null {
  const t = (s ?? "").replace(/[^0-9a-zA-Z]/g, "").toUpperCase();
  return t === "" ? null : t;
}

/** Trimmed; blank = null. For values we store. */
export function clean(s: string | null | undefined): string | null {
  const t = (s ?? "").trim();
  return t === "" ? null : t;
}

/** FAA model names compare trimmed, uppercased, single-spaced. */
function nameKey(s: string | null | undefined): string | null {
  const t = (s ?? "").trim().replace(/\s+/g, " ").toUpperCase();
  return t === "" ? null : t;
}

/**
 * US civil hexes, the block derived from N-numbers (a00001 to adf7c7). The
 * rest of the a/ae/af block is US military, which is never in the FAA file
 * and follows the tar1090 rules.
 */
export function isUsCivilHex(icao24: string): boolean {
  const n = Number.parseInt(icao24, 16);
  return n >= 0xa00001 && n <= 0xadf7c7;
}

// ── The planner ──────────────────────────────────────────────────────────────

export function planImport(input: PlanInput): ImportPlan {
  const plan: ImportPlan = {
    actions: [],
    review: [],
    counts: {},
    decisions: [],
    inputs: {
      registry: input.registry.size,
      faa: input.faa.size,
      tar: input.tar.size,
      caught: input.caught.size,
    },
  };
  const count = (label: string) => {
    plan.counts[label] = (plan.counts[label] ?? 0) + 1;
  };
  const covered = input.driftCovered ?? (() => false);
  const decisions = input.decisions ?? new Map<string, ReviewDecision>();

  const visit = (icao24: string) => {
    const ours = input.registry.get(icao24);
    const faa = input.faa.get(icao24);
    const tar = input.tar.get(icao24);
    const caught = input.caught.get(icao24);
    let decision = decisions.get(icao24);
    const held = decision && ownerOnly(decision, tar, input);
    if (decision && held) {
      plan.decisions.push({ decision, state: "held", why: held });
      decision = undefined;
    }

    let stale: ReviewDecision | undefined;
    let staleBySerial = false;
    // Rule 5 never hides a new airframe: a different FAA serial (3b) wins
    // over any decision, which is then reported stale.
    const newSerial =
      ours !== undefined &&
      faa !== undefined &&
      regKey(ours.serial) !== null &&
      regKey(faa.serial) !== null &&
      regKey(ours.serial) !== regKey(faa.serial);
    if (decision && newSerial) {
      stale = decision;
      staleBySerial = true;
      plan.decisions.push({
        decision,
        state: "stale",
        why: `the FAA file now has a different serial (${clean(faa?.serial)}) for this hex: another airframe, recorded as a change`,
      });
    } else if (decision) {
      const verdict = evalDecision(
        decision,
        ours,
        faa,
        tar,
        input.entryDates?.get(icao24),
        input.now,
      );
      if (verdict.state === "in-force") {
        plan.decisions.push({ decision, state: "quiet", why: verdict.why });
        return;
      }
      if (verdict.state === "apply") {
        const action = { ...verdict.action, caught: caught !== undefined };
        plan.actions.push(action);
        for (const r of action.rules) count(r);
        plan.decisions.push({ decision, state: "applied", why: verdict.why });
        return;
      }
      stale = decision;
      plan.decisions.push({ decision, state: "stale", why: verdict.why });
    }

    const out = planPlane({ icao24, ours, faa, tar, caught, covered, now: input.now });
    for (const r of out.labels) count(r);
    if (out.action) plan.actions.push(out.action);
    if (out.review) {
      const r = out.review;
      const owner = ownerKind(icao24, r.ours.typecode, r.theirs.typecode, r.military, input);
      plan.review.push({
        ...r,
        ...(owner ? { owner } : {}),
        ...(stale ? { staleDecision: stale } : {}),
      });
    } else if (stale && !staleBySerial) {
      const d = plan.decisions[plan.decisions.length - 1];
      d.state = "obsolete";
      d.why = `${d.why}; the sources and the registry no longer disagree here, so the line can be removed`;
    }
  };

  const seen = new Set<string>();
  for (const icao24 of input.faaAmbiguous ?? []) {
    seen.add(icao24);
    count("faa-duplicate");
    if (decisions.has(icao24)) {
      plan.decisions.push({
        decision: decisions.get(icao24) as ReviewDecision,
        state: "stale",
        why: "the hex appears more than once in the FAA file; nothing is applied until it is unique",
      });
    }
  }
  for (const icao24 of input.faa.keys()) {
    if (seen.has(icao24)) continue;
    seen.add(icao24);
    visit(icao24);
  }
  for (const icao24 of input.tar.keys()) {
    if (seen.has(icao24)) continue;
    seen.add(icao24);
    visit(icao24);
  }
  // Registry rows in neither source: only 3e (and decisions) can apply.
  for (const icao24 of input.registry.keys()) {
    if (seen.has(icao24)) continue;
    if (decisions.has(icao24)) {
      seen.add(icao24);
      visit(icao24);
    } else if (isUsCivilHex(icao24)) count("3e");
  }
  // Decisions on hexes nobody has.
  for (const icao24 of decisions.keys()) {
    if (!seen.has(icao24)) visit(icao24);
  }

  plan.actions.sort((a, b) => (a.icao24 < b.icao24 ? -1 : a.icao24 > b.icao24 ? 1 : 0));
  plan.review.sort(
    (a, b) =>
      b.caught.catches - a.caught.catches ||
      (a.icao24 < b.icao24 ? -1 : a.icao24 > b.icao24 ? 1 : 0),
  );
  return plan;
}

interface PlaneInput {
  icao24: string;
  ours: OurEntry | undefined;
  faa: FaaPlane | undefined;
  tar: TarPlane | undefined;
  caught: CaughtInfo | undefined;
  covered: DriftCoverage;
  now: Date;
}

interface PlaneOutcome {
  action?: PlannedAction;
  review?: ReviewLine;
  labels: string[];
}

/** Rules 1 to 4 for one plane. Exported for the per-rule tests. */
export function planPlane(p: PlaneInput): PlaneOutcome {
  if (!p.ours) return planInsert(p);
  if (p.faa) return planUs(p, p.ours, p.faa);
  if (isUsCivilHex(p.icao24)) return { labels: ["3e"] };
  if (p.tar) return planOther(p, p.ours, p.tar);
  return { labels: [] };
}

function planInsert(p: PlaneInput): PlaneOutcome {
  const tarType = normType(p.tar?.typecode);
  if (p.faa) {
    const fields: EntryFields = {
      registration: clean(p.faa.registration),
      serial: clean(p.faa.serial),
      manufacturerRaw: clean(p.faa.manufacturerRaw),
      modelRaw: clean(p.faa.modelRaw),
      typecode: normType(p.faa.typecode) ?? tarType,
      source: "faa",
    };
    return { action: insertAction(p, fields, "1-faa"), labels: ["1-faa"] };
  }
  if (!p.tar) return { labels: [] };
  const registration = clean(p.tar.registration);
  if (registration === null && tarType === null) return { labels: [] };
  const fields: EntryFields = { registration, typecode: tarType, source: "tar1090" };
  return { action: insertAction(p, fields, "1-tar1090"), labels: ["1-tar1090"] };
}

function insertAction(p: PlaneInput, fields: EntryFields, rule: string): PlannedAction {
  return {
    icao24: p.icao24,
    kind: "insert",
    op: "insert",
    rules: [rule],
    caught: p.caught !== undefined,
    fields,
    before: null,
    typeChanged: fields.typecode !== null && fields.typecode !== undefined,
  };
}

/** Builds one update from field-by-field decisions. */
class UpdateBuilder {
  readonly fields: EntryFields = {};
  readonly rules = new Set<string>();
  corrected = false;
  typeChanged = false;

  /** Fill a null field. */
  fill(key: Exclude<keyof EntryFields, "source">, value: string, rule: string) {
    this.fields[key] = value;
    this.rules.add(rule);
    if (key === "typecode") this.typeChanged = true;
  }

  /** Overwrite a non-null field. */
  correct(key: Exclude<keyof EntryFields, "source">, value: string, rule: string, source: string) {
    this.fields[key] = value;
    this.fields.source = source;
    this.rules.add(rule);
    this.corrected = true;
    if (key === "typecode") this.typeChanged = true;
  }

  build(p: PlaneInput, ours: OurEntry): PlannedAction | undefined {
    if (Object.keys(this.fields).length === 0) return undefined;
    return {
      icao24: p.icao24,
      kind: this.corrected ? "correction" : "fill",
      op: "update",
      rules: [...this.rules],
      caught: p.caught !== undefined,
      fields: this.fields,
      before: ours,
      typeChanged: this.typeChanged,
    };
  }
}

function planUs(p: PlaneInput, ours: OurEntry, faa: FaaPlane): PlaneOutcome {
  const labels: string[] = [];
  const caught = p.caught !== undefined;
  const ourType = normType(ours.typecode);
  const faaType = normType(faa.typecode);
  const tarType = normType(p.tar?.typecode);
  const ourSerial = regKey(ours.serial);
  const faaSerial = regKey(faa.serial);

  // 3b: a different serial is a different aircraft.
  if (ourSerial !== null && faaSerial !== null && ourSerial !== faaSerial) {
    const fields: EntryFields = {
      registration: clean(faa.registration),
      serial: clean(faa.serial),
      manufacturerRaw: clean(faa.manufacturerRaw),
      modelRaw: clean(faa.modelRaw),
      typecode: faaType ?? tarType,
      source: "faa",
    };
    return {
      action: {
        icao24: p.icao24,
        kind: "change",
        op: "change",
        rules: ["3b"],
        caught,
        fields,
        before: ours,
        at: p.now,
        typeChanged: fields.typecode !== ourType,
      },
      labels: ["3b"],
    };
  }

  const sameSerial = ourSerial !== null && ourSerial === faaSerial;
  const sameModel =
    nameKey(ours.modelRaw) !== null &&
    nameKey(ours.modelRaw) === nameKey(faa.modelRaw) &&
    nameKey(ours.manufacturerRaw) === nameKey(faa.manufacturerRaw);
  const typeRule = sameSerial ? "3a" : sameModel ? "3c-model" : "3c-other";
  const typeDispute = ourType !== null && faaType !== null && ourType !== faaType;

  const u = new UpdateBuilder();
  const faaReg = clean(faa.registration);

  // Rule 3c, caught and identity unproven. Without a matching serial, only
  // the same FAA model names prove the FAA's aircraft is the one caught, and
  // even then not where a serial rule splits the model code (ours equals
  // the code's type without the serial). Write no serial and no names:
  // stored, they would let a later run read "same serial" (3a) and re-type
  // the catches with no review. Only a missing registration is filled (a US
  // hex is derived from the N-number). A type difference is a review line;
  // otherwise there is nothing to decide, and the plane is only counted.
  const withoutSerial =
    faa.typecodeWithoutSerial === undefined ? faaType : normType(faa.typecodeWithoutSerial);
  const bySerialRule = typeDispute && withoutSerial !== faaType && withoutSerial === ourType;
  if (caught && !sameSerial && (!sameModel || bySerialRule)) {
    if (ours.registration === null && faaReg !== null) {
      u.fill("registration", faaReg, "2-registration");
    }
    // A typeless plane has no type to protect: fill it (FAA, else tar1090).
    // The brake counts these fills, since they move the plane's points.
    if (ourType === null && (faaType ?? tarType) !== null) {
      u.fill("typecode", (faaType ?? tarType) as string, "2-type");
    }
    const action = u.build(p, ours);
    if (action) labels.push(...action.rules);
    if (!typeDispute) {
      labels.push("3c-unproven");
      return { action, labels };
    }
    labels.push(bySerialRule && sameModel ? "3c-serial-rule" : "3c-review");
    return {
      action,
      labels,
      review: {
        icao24: p.icao24,
        rule: "3c",
        info: false,
        ours: { registration: action?.fields.registration ?? ours.registration, typecode: ourType },
        theirs: { source: "faa", registration: faaReg, typecode: faaType },
        caught: p.caught ?? { catches: 0, devices: 0 },
        military: p.tar?.military ?? false,
        faa: { code: faa.code, aircraft: faaAircraft(faa) },
        why:
          bySerialRule && sameModel
            ? `the type differs only by the serial rule (the model code alone gives ${ourType}); no stored serial proves this is the same airframe`
            : undefined,
      },
    };
  }

  // Same aircraft, or nothing to protect: take the FAA values field by field.
  if (ourSerial === null && faaSerial !== null)
    u.fill("serial", clean(faa.serial) as string, "3c-serial");
  if (faaReg !== null && regKey(faaReg) !== regKey(ours.registration)) {
    if (ours.registration === null) u.fill("registration", faaReg, "2-registration");
    else u.correct("registration", faaReg, "3-details", "faa");
  }
  for (const key of ["manufacturerRaw", "modelRaw"] as const) {
    const theirs = clean(faa[key]);
    if (theirs === null || nameKey(theirs) === nameKey(ours[key])) continue;
    if (ours[key] === null) u.fill(key, theirs, "3-details");
    else u.correct(key, theirs, "3-details", "faa");
  }
  if (faaType !== null) {
    if (ourType === null) u.fill("typecode", faaType, "2-type");
    else if (ourType !== faaType) u.correct("typecode", faaType, typeRule, "faa");
  } else {
    // 3d: unmapped model code. Keep ours; fill from tar1090 when we have none.
    if (ourType === null && tarType !== null) u.fill("typecode", tarType, "2-type");
    else if (ourType !== null) labels.push("3d");
  }
  const action = u.build(p, ours);
  if (action) labels.push(...action.rules);

  // 3f: tar1090 disagrees with the FAA type. FAA wins; nothing written.
  let review: ReviewLine | undefined;
  if (faaType !== null && tarType !== null && tarType !== faaType) {
    labels.push("3f");
    if (p.covered(faa.code, faaType, tarType)) labels.push("3f-covered");
    else if (caught) {
      labels.push("3f-review");
      review = {
        icao24: p.icao24,
        rule: "3f",
        info: false,
        ours: {
          registration: action?.fields.registration ?? ours.registration,
          typecode: faaType,
        },
        theirs: {
          source: "tar1090",
          registration: clean(p.tar?.registration),
          typecode: tarType,
        },
        caught: p.caught ?? { catches: 0, devices: 0 },
        military: p.tar?.military ?? false,
        faa: { code: faa.code, aircraft: faaAircraft(faa) },
      };
    }
  }
  return { action, review, labels };
}

function planOther(p: PlaneInput, ours: OurEntry, tar: TarPlane): PlaneOutcome {
  const caught = p.caught !== undefined;
  const ourType = normType(ours.typecode);
  const tarType = normType(tar.typecode);
  const tarReg = clean(tar.registration);
  const ourRegKey = regKey(ours.registration);
  const tarRegKey = regKey(tarReg);

  // 4a: a new registration on the hex is a new aircraft.
  if (ourRegKey !== null && tarRegKey !== null && ourRegKey !== tarRegKey) {
    const fields: EntryFields = { registration: tarReg, typecode: tarType, source: "tar1090" };
    const labels = caught ? ["4a", "4a-info"] : ["4a"];
    return {
      action: {
        icao24: p.icao24,
        kind: "change",
        op: "change",
        rules: ["4a"],
        caught,
        fields,
        before: ours,
        at: p.now,
        typeChanged: tarType !== ourType,
      },
      labels,
      review: caught
        ? {
            icao24: p.icao24,
            rule: "4a",
            info: true,
            ours: { registration: ours.registration, typecode: ourType },
            theirs: { source: "tar1090", registration: tarReg, typecode: tarType },
            caught: p.caught ?? { catches: 0, devices: 0 },
            military: tar.military,
            changedAt: p.now,
          }
        : undefined,
    };
  }

  const u = new UpdateBuilder();
  if (ours.registration === null && tarReg !== null)
    u.fill("registration", tarReg, "2-registration");
  let review: ReviewLine | undefined;
  const labels: string[] = [];
  if (tarType !== null) {
    if (ourType === null) u.fill("typecode", tarType, "2-type");
    else if (ourType !== tarType) {
      if (!caught) u.correct("typecode", tarType, "4b", "tar1090");
      else {
        labels.push("4b-review");
        review = {
          icao24: p.icao24,
          rule: "4b",
          info: false,
          ours: { registration: ours.registration ?? tarReg, typecode: ourType },
          theirs: { source: "tar1090", registration: tarReg, typecode: tarType },
          caught: p.caught ?? { catches: 0, devices: 0 },
          military: tar.military,
        };
      }
    }
  }
  const action = u.build(p, ours);
  if (action) labels.unshift(...action.rules);
  return { action, review, labels };
}

function faaAircraft(faa: FaaPlane): string {
  return [clean(faa.manufacturerRaw), clean(faa.modelRaw)].filter((s) => s !== null).join(" ");
}

// ── Decisions (rule 5) ───────────────────────────────────────────────────────

type DecisionVerdict =
  | { state: "in-force"; why: string }
  | { state: "apply"; why: string; action: PlannedAction }
  | { state: "stale"; why: string };

const sameRT = (
  a: { registration: string | null; typecode: string | null },
  b: { registration: string | null; typecode: string | null },
) =>
  regKey(a.registration) === regKey(b.registration) &&
  normType(a.typecode) === normType(b.typecode);

/** Why a line is the owner's (README, "Answering the review list"). */
export type OwnerKind = "military" | "notable" | "tier";

/**
 * Is this disagreement the owner's to answer? Military and notable airframes
 * always; "tier" when taking theirs would move the plane to another tier (or
 * a tier is unknown), in which case only `keep_ours` is open to an
 * unattended reviewer. Without `rarity` the tier is not checked.
 */
function ownerKind(
  icao24: string,
  oursType: string | null,
  theirsType: string | null,
  military: boolean,
  input: Pick<PlanInput, "rarity" | "notable">,
): OwnerKind | undefined {
  if (military) return "military";
  if (input.notable?.has(icao24)) return "notable";
  if (!input.rarity) return undefined;
  const tier = (t: string | null) => (t === null ? null : (input.rarity?.get(t) ?? null));
  const from = tier(oursType);
  const to = tier(theirsType);
  return from === null || to === null || from !== to ? "tier" : undefined;
}

/** Why an unattended answer is not applied. Undefined when it may apply. */
function ownerOnly(
  d: ReviewDecision,
  tar: TarPlane | undefined,
  input: Pick<PlanInput, "rarity" | "notable">,
): string | undefined {
  if (d.by !== UNATTENDED_BY) return undefined;
  const kind = ownerKind(
    d.icao24,
    d.ours.typecode,
    d.theirs.typecode,
    tar?.military ?? false,
    input,
  );
  if (!kind || (kind === "tier" && d.answer === "keep_ours")) return undefined;
  return kind === "tier"
    ? "an unattended answer that would move the plane to another tier, or to or from a type with no tier: the owner answers it"
    : `an unattended answer on a ${kind} airframe: the owner answers it`;
}

/** Does `ours` show the decision's "theirs" (fields theirs leaves blank are not compared)? */
const showsTheirs = (
  ours: { registration: string | null; typecode: string | null },
  theirs: { registration: string | null; typecode: string | null },
) =>
  (theirs.registration === null || regKey(ours.registration) === regKey(theirs.registration)) &&
  (theirs.typecode === null || normType(ours.typecode) === normType(theirs.typecode));

const fmtRT = (x: { registration: string | null; typecode: string | null }) =>
  `${x.registration ?? "(no registration)"} ${x.typecode ?? "(no type)"}`;

/**
 * Rule 5 for one hex. A decision is IN FORCE while the source it names still
 * says what it said, and the registry shows either our side (not yet
 * applied) or the answer (already applied). For a US plane answered from
 * tar1090, the FAA type must also still be the one the line was made on.
 */
function evalDecision(
  d: ReviewDecision,
  ours: OurEntry | undefined,
  faa: FaaPlane | undefined,
  tar: TarPlane | undefined,
  dates: EntryDates | undefined,
  now: Date,
): DecisionVerdict {
  if (!ours) return { state: "stale", why: "the plane is not in the registry" };
  const src = d.theirs.source === "faa" ? faa : tar;
  if (!src)
    return { state: "stale", why: `${sourceName(d.theirs.source)} no longer has this plane` };
  const theirsNow = { registration: clean(src.registration), typecode: normType(src.typecode) };
  if (!sameRT(theirsNow, d.theirs)) {
    return {
      state: "stale",
      why: `${sourceName(d.theirs.source)} now says ${fmtRT(theirsNow)}, the decision was made on ${fmtRT(d.theirs)}`,
    };
  }
  if (
    d.theirs.source === "tar1090" &&
    faa &&
    normType(faa.typecode) !== normType(d.ours.typecode)
  ) {
    return {
      state: "stale",
      why: `the FAA type is now ${normType(faa.typecode) ?? "(unmapped)"}, the decision was made on ${d.ours.typecode ?? "(none)"}`,
    };
  }
  const oursNow = { registration: ours.registration, typecode: ours.typecode };
  const matchesOurs = sameRT(oursNow, d.ours);
  const matchesTheirs = showsTheirs(oursNow, d.theirs);

  if (d.answer === "keep_ours") {
    return matchesOurs
      ? { state: "in-force", why: "kept ours" }
      : {
          state: "stale",
          why: `the registry now says ${fmtRT(oursNow)}, the decision kept ${fmtRT(d.ours)}`,
        };
  }

  if (d.answer === "take_theirs") {
    if (matchesOurs && !matchesTheirs) {
      const u = new UpdateBuilder();
      for (const [key, value] of theirFields(d.theirs.source, src)) {
        const stored = ours[key];
        const same =
          key === "typecode"
            ? normType(stored) === value
            : key === "registration" || key === "serial"
              ? regKey(stored) === regKey(value)
              : nameKey(stored) === nameKey(value);
        if (same) continue;
        if (stored === null) u.fill(key, value, "decision:take_theirs");
        else u.correct(key, value, "decision:take_theirs", d.theirs.source);
      }
      const action = u.build({ icao24: d.icao24 } as PlaneInput, ours);
      if (!action) return { state: "in-force", why: "already applied" };
      return {
        state: "apply",
        why: "taken theirs",
        action: { ...action, kind: "decision", rules: ["decision:take_theirs"], decision: d },
      };
    }
    if (matchesTheirs) return { state: "in-force", why: "already applied" };
    return { state: "stale", why: `the registry now says ${fmtRT(oursNow)}` };
  }

  // take_theirs_as_change
  const changeDate = d.changeDate as Date;
  if (changeDate.getTime() > now.getTime()) {
    return { state: "stale", why: `changeDate ${iso(changeDate)} is in the future` };
  }
  if (matchesOurs && !matchesTheirs) {
    if (dates?.validFrom && changeDate.getTime() <= dates.validFrom.getTime()) {
      return {
        state: "stale",
        why: `changeDate ${iso(changeDate)} is not after the current entry's start ${iso(dates.validFrom)}`,
      };
    }
    const fields: EntryFields = { source: d.theirs.source };
    for (const [key, value] of theirFields(d.theirs.source, src)) fields[key] = value;
    return {
      state: "apply",
      why: `taken theirs as a change from ${iso(changeDate)}`,
      action: {
        icao24: d.icao24,
        kind: "decision",
        op: "change",
        rules: ["decision:take_theirs_as_change"],
        caught: false,
        fields,
        before: ours,
        at: changeDate,
        typeChanged: true,
        decision: d,
      },
    };
  }
  if (matchesTheirs) {
    const from = dates?.validFrom ?? null;
    if (from !== null && from.getTime() === changeDate.getTime()) {
      return { state: "in-force", why: "already applied" };
    }
    if (
      from !== null &&
      changeDate.getTime() < from.getTime() &&
      dates?.previous &&
      sameRT(dates.previous, d.ours)
    ) {
      return {
        state: "apply",
        why: `change back-dated from ${iso(from)} to ${iso(changeDate)}`,
        action: {
          icao24: d.icao24,
          kind: "decision",
          op: "backdate",
          rules: ["decision:backdate"],
          caught: false,
          fields: {},
          before: ours,
          at: changeDate,
          typeChanged: true,
          decision: d,
        },
      };
    }
    return {
      state: "stale",
      why:
        from === null
          ? "the registry shows their side with no recorded change to date"
          : `the registry's change is dated ${iso(from)} and cannot be moved to ${iso(changeDate)}`,
    };
  }
  return { state: "stale", why: `the registry now says ${fmtRT(oursNow)}` };
}

/** The non-null fields a source offers for an answered line. */
function theirFields(
  source: "faa" | "tar1090",
  src: FaaPlane | TarPlane,
): [Exclude<keyof EntryFields, "source">, string][] {
  const out: [Exclude<keyof EntryFields, "source">, string][] = [];
  const push = (k: Exclude<keyof EntryFields, "source">, v: string | null) => {
    if (v !== null) out.push([k, v]);
  };
  push("registration", clean(src.registration));
  if (source === "faa") {
    const f = src as FaaPlane;
    push("serial", clean(f.serial));
    push("manufacturerRaw", clean(f.manufacturerRaw));
    push("modelRaw", clean(f.modelRaw));
  }
  push("typecode", normType(src.typecode));
  return out;
}

export const sourceName = (s: "faa" | "tar1090") => (s === "faa" ? "the FAA file" : "tar1090-db");
const iso = (d: Date) => d.toISOString().slice(0, 10);
