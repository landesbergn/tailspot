/**
 * Answers to the registry import's review list, kept in the repo
 * (`data/registry-review-decisions.json`) and changed by pull request, like
 * `data/registry-drift-accepted.json`.
 *
 * The file is an object keyed by icao24 (lowercase hex); keys starting with
 * "_" are comments. One decision per plane:
 *
 *   "c013c3": {
 *     "ours":   { "registration": "C-FHMO", "typecode": "B06" },
 *     "theirs": { "source": "tar1090", "registration": "C-FHMO", "typecode": "BCS3" },
 *     "answer": "take_theirs_as_change",
 *     "changeDate": "2026-05-01T00:00:00Z",
 *     "reason": "Caught flying as Air Canada 573; the mark moved to an A220.",
 *     "by": "noah",
 *     "at": "2026-12-14"
 *   }
 *
 * `ours` + `theirs` are the SIGNATURE: the disagreement the answer was made
 * on. The import applies an answer only while the named source still says
 * `theirs` and the registry still shows `ours` (or already shows the answer);
 * otherwise the decision is stale and its line comes back.
 *
 * Answers: `keep_ours` (nothing is written and the line stays quiet),
 * `take_theirs` (a correction: past catches re-score), and
 * `take_theirs_as_change` with a `changeDate` (the old entry ends then and
 * the new one starts: catches before it keep the old aircraft).
 */

import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = dirname(fileURLToPath(import.meta.url));

export const REVIEW_DECISIONS_PATH = join(__dirname, "../../data/registry-review-decisions.json");

/**
 * The `by` of an answer made by the unattended review session (README, "The
 * unattended review"). No person read it before it merged, so the planner
 * holds it for the owner when the line is the owner's, and the brake counts it.
 */
export const UNATTENDED_BY = "claude-auto";

export type ReviewAnswer = "keep_ours" | "take_theirs" | "take_theirs_as_change";

export interface ReviewDecision {
  icao24: string;
  ours: { registration: string | null; typecode: string | null };
  theirs: { source: "faa" | "tar1090"; registration: string | null; typecode: string | null };
  answer: ReviewAnswer;
  /** take_theirs_as_change only: when the new aircraft took over the hex. */
  changeDate?: Date;
  reason: string;
  by: string;
  at: string;
}

const ANSWERS: readonly ReviewAnswer[] = ["keep_ours", "take_theirs", "take_theirs_as_change"];

const nullableString = (v: unknown): v is string | null => v === null || typeof v === "string";

/** Parse and check the decisions file. A malformed entry is an error, never skipped. */
export function parseReviewDecisions(jsonText: string): Map<string, ReviewDecision> {
  const parsed: unknown = JSON.parse(jsonText);
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("registry-review-decisions.json must be an object keyed by icao24");
  }
  const out = new Map<string, ReviewDecision>();
  for (const [key, raw] of Object.entries(parsed)) {
    if (key.startsWith("_")) continue;
    const bad = (why: string) => new Error(`registry-review-decisions.json: ${key}: ${why}`);
    if (!/^[0-9a-f]{6}$/.test(key)) throw bad("the key must be a lowercase 6-character hex");
    const v = raw as Record<string, unknown> | null;
    if (!v || typeof v !== "object") throw bad("not an object");
    const ours = v.ours as Record<string, unknown> | undefined;
    const theirs = v.theirs as Record<string, unknown> | undefined;
    if (!ours || !nullableString(ours.registration) || !nullableString(ours.typecode)) {
      throw bad('"ours" needs "registration" and "typecode" (string or null)');
    }
    if (
      !theirs ||
      (theirs.source !== "faa" && theirs.source !== "tar1090") ||
      !nullableString(theirs.registration) ||
      !nullableString(theirs.typecode)
    ) {
      throw bad('"theirs" needs "source" ("faa" or "tar1090"), "registration" and "typecode"');
    }
    if (!ANSWERS.includes(v.answer as ReviewAnswer)) {
      throw bad(`"answer" must be one of ${ANSWERS.join(", ")}`);
    }
    for (const field of ["reason", "by", "at"] as const) {
      if (typeof v[field] !== "string" || (v[field] as string).trim() === "") {
        throw bad(`"${field}" is required`);
      }
    }
    // The hold and the brake turn on `by` being exactly the unattended
    // label, so a near miss ("Claude-auto", a trailing space) must not parse
    // as a person's answer.
    const by = v.by as string;
    if (!/^[a-z][a-z0-9-]*$/.test(by)) {
      throw bad('"by" must be a lowercase name with no spaces, such as noah or claude-auto');
    }
    if (by.startsWith("claude") && by !== "claude" && by !== UNATTENDED_BY) {
      throw bad(`"by" ${by}: an unattended answer is "${UNATTENDED_BY}", an attended one "claude"`);
    }
    let changeDate: Date | undefined;
    if (v.answer === "take_theirs_as_change") {
      if (typeof v.changeDate !== "string") throw bad('take_theirs_as_change needs a "changeDate"');
      changeDate = parseChangeDate(v.changeDate);
      if (!changeDate) {
        throw bad(
          `"changeDate" ${v.changeDate} must be an ISO date and time with Z or an offset, e.g. 2026-05-01T00:00:00Z (a bare date or a local time is ambiguous)`,
        );
      }
    } else if (v.changeDate !== undefined) {
      throw bad('"changeDate" only goes with take_theirs_as_change');
    }
    out.set(key, {
      icao24: key,
      ours: { registration: ours.registration, typecode: ours.typecode },
      theirs: {
        source: theirs.source,
        registration: theirs.registration,
        typecode: theirs.typecode,
      },
      answer: v.answer as ReviewAnswer,
      changeDate,
      reason: v.reason as string,
      by: v.by as string,
      at: v.at as string,
    });
  }
  return out;
}

/** An ISO date and time that names its zone: `Z` or `+hh:mm` / `-hh:mm`. */
const ZONED_ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(:\d{2}(\.\d{1,6})?)?(Z|[+-]\d{2}:\d{2})$/;

function parseChangeDate(s: string): Date | undefined {
  if (!ZONED_ISO.test(s)) return undefined;
  const d = new Date(s);
  return Number.isNaN(d.getTime()) ? undefined : d;
}

export function loadReviewDecisions(path = REVIEW_DECISIONS_PATH): Map<string, ReviewDecision> {
  return parseReviewDecisions(readFileSync(path, "utf8"));
}

/** The signature as one line, for the report. */
export function signatureText(d: Pick<ReviewDecision, "ours" | "theirs">): string {
  const side = (x: { registration: string | null; typecode: string | null }) =>
    `${x.registration ?? "-"}/${x.typecode ?? "-"}`;
  return `${side(d.ours)} vs ${d.theirs.source} ${side(d.theirs)}`;
}
