/**
 * The shape of one stored import run (`registry_review_runs.body`), served by
 * `GET /v1/admin/registry-review`. Types only, and no imports: the API
 * machine loads this file, and it must not pull the importer in with it.
 *
 * A reviewer with no database reads this and nothing else, so each review
 * line carries its own evidence. Personal data stays out: no device id, no
 * catch id, no location. Catch times are cut to the minute.
 *
 * Every time is an ISO string in UTC. `schema` goes up when a field changes
 * meaning; adding a field does not change it.
 */

export const REVIEW_RUN_SCHEMA = 1;

/** applied: the run wrote. refused: the brake stopped it, nothing written. failed: it threw. */
export type ReviewRunStatus = "applied" | "refused" | "failed";

export interface RegTypePair {
  registration: string | null;
  typecode: string | null;
}

export interface TheirsPair extends RegTypePair {
  source: "faa" | "tar1090";
}

/** One catch of the plane, as evidence: what flight it was on and when. */
export interface ReviewCatchEvidence {
  callsign: string | null;
  /** Cut to the minute. */
  caughtAt: string;
  /** The catch's stored type and tier. */
  typecode: string | null;
  rarity: string | null;
}

export interface ReviewEvidence {
  firstCaughtAt: string | null;
  lastCaughtAt: string | null;
  /** Distinct callsigns over all the plane's catches (at most 20). */
  callsigns: string[];
  /** The newest catches (at most 10). */
  recent: ReviewCatchEvidence[];
}

/** A ready-made line for `data/registry-review-decisions.json`: set answer, reason, by. */
export interface ReviewDecisionDraft {
  ours: RegTypePair;
  theirs: TheirsPair;
  answer: "keep_ours" | "take_theirs" | "take_theirs_as_change";
  changeDate?: string;
  reason: string;
  by: string;
  at: string;
}

export interface StoredReviewLine {
  icao24: string;
  rule: "3c" | "3f" | "4a" | "4b";
  /** An information line (4a): the change was applied; only its date is open. */
  info: boolean;
  ours: RegTypePair;
  theirs: TheirsPair;
  /** Tier of each side's type; "unknown" when the type is null or has no tier. */
  tiers: { ours: string; theirs: string };
  catches: number;
  devices: number;
  military: boolean;
  notable: boolean;
  /** Set when the line is the owner's; "tier" leaves `keep_ours` to an unattended reviewer. */
  owner: "military" | "notable" | "tier" | null;
  /** FAA model code and names, for US planes. */
  faa: { code: string; aircraft: string } | null;
  why: string | null;
  /** For 4a: when the change was dated. */
  changedAt: string | null;
  /** An answer in the decisions file that no longer matches this line. */
  staleDecision: { answer: string; by: string; at: string; signature: string } | null;
  /** The hex is a key in the decisions file this run read (a stale or held answer). */
  alreadyAnswered: boolean;
  /** Points effect of taking theirs as a correction; null when not measured. */
  effect: { pointsDelta: number; changed: number } | null;
  /** Why `effect` is null. */
  effectNote: string | null;
  decision: ReviewDecisionDraft;
  evidence: ReviewEvidence;
}

/** What happened to one answer from the decisions file in this run. */
export interface StoredDecisionOutcome {
  icao24: string;
  answer: string;
  by: string;
  at: string;
  changeDate: string | null;
  ours: RegTypePair;
  theirs: TheirsPair;
  state: "applied" | "stale" | "obsolete" | "held";
  why: string;
  /** applied only: the row was really written (false: skipped, refused run). */
  written: boolean | null;
  /**
   * applied only: every tier move the re-score saw on the plane's catches (one
   * per stored type and tier the catches came from); empty when none moved.
   */
  tierMoves:
    | {
        typecodeFrom: string | null;
        from: string;
        typecodeTo: string | null;
        to: string;
        catches: number;
        devices: number;
        pointsDelta: number;
      }[]
    | null;
}

export interface ReviewRunBody {
  schema: number;
  runId: string;
  status: ReviewRunStatus;
  /** When the row was built. */
  at: string;
  /** The commit the run's checkout was at (`GITHUB_SHA`), when known. */
  gitSha: string | null;
  /** failed only: what went wrong, without the statement's values (`errorText` in reviewRun.ts), cut to 2,000 characters. */
  error?: string;
  sources?: string[];
  inputs?: { registry: number; faa: number; tar: number; caught: number };
  /** Planes per rule label. */
  counts?: Record<string, number>;
  /** Rows written per kind. */
  written?: Record<string, number>;
  brake?: {
    tripped: boolean;
    /** Caught planes this run moved (or would move) points on. */
    caughtPlanes: number;
    rows: number;
    reasons: string[];
    limits: { maxCaught: number; maxRows: number };
  };
  changesAt?: string | null;
  rescore?: {
    planes: number;
    scanned: number;
    changed: number;
    pointsBefore: number;
    pointsAfter: number;
  } | null;
  skipped?: { icao24: string; why: string }[];
  reviewEffects?: { total: number; measured: number; error: string | null };
  review?: StoredReviewLine[];
  decisions?: {
    /** Answers in force with nothing to do. */
    quiet: number;
    /** Everything else: applied, stale, obsolete, held. */
    outcomes: StoredDecisionOutcome[];
  };
}

/** The endpoint's answer. */
export interface RegistryReviewResponse {
  /** The newest stored run, or null when none is stored yet. */
  run: ReviewRunBody | null;
  /** The newest runs, newest first (at most 30), without their bodies. */
  recent: { runId: string; at: string; status: ReviewRunStatus; reviewLines: number }[];
}
