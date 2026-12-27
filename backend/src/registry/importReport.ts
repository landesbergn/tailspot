/**
 * The Markdown report of a registry import run: what was written per rule,
 * the points effect of the re-score, the review list and the decisions.
 * It goes to a file (`--report`); the daily workflow publishes only its count
 * tables in the job summary and opens no issue. Pure: plan + apply result in,
 * text out.
 */

import { table } from "../reportText.js";
import type { ApplyResult } from "./importApply.js";
import { type ImportPlan, RULE_LABELS, type ReviewLine, sourceName } from "./importPlan.js";
import { UNATTENDED_BY, signatureText } from "./reviewDecisions.js";

/** The line the workflow greps for: alone on a line when the review list is not empty. */
export const NEEDS_REVIEW_MARKER = "NEEDS_REVIEW";

export interface ReportContext {
  today: string;
  /** Typecode → tier, from the typecodes table. */
  rarity: ReadonlyMap<string, string | null>;
  /** Notable hexes (data/notable-airframes.json). */
  notable: ReadonlySet<string>;
  /** Where the sources came from, e.g. "FAA file 2026-12-11 (319,962 rows)". */
  sources: string[];
  /** Rows in the review list shown in full. */
  limit?: number;
}

const tier = (rarity: ReadonlyMap<string, string | null>, t: string | null) =>
  t === null ? "unknown" : (rarity.get(t) ?? "unknown");
const signed = (n: number) => (n > 0 ? `+${n}` : `${n}`);
const reg = (r: string | null) => r ?? "(none)";
const typ = (t: string | null) => t ?? "(none)";

export function renderImportReport(
  plan: ImportPlan,
  result: ApplyResult,
  ctx: ReportContext,
): string {
  const limit = ctx.limit ?? 100;
  const out: string[] = [];
  const mode = result.refused
    ? result.dryRun
      ? "dry run; the real run would be REFUSED by the brake"
      : "REFUSED by the brake, nothing written"
    : result.dryRun
      ? "dry run, nothing written"
      : "applied";
  out.push(`Registry import, ${ctx.today} (${mode}). Run id \`${result.runId}\`.`, "");
  if (ctx.sources.length > 0) out.push(`Sources: ${ctx.sources.join("; ")}.`, "");

  if (result.refused) {
    out.push(
      `The brake stopped this run because ${result.brake.reasons.join(", and ")}. A broken source file or a lookup change looks like this. Check the numbers below; if they are right, run it by hand with \`--allow-large\`.`,
      "",
    );
  }

  const w = result.written;
  const writtenRows = w.insert + w.fill + w.correction + w.change + w.decision;
  out.push(
    table(
      ["", "Count"],
      [
        ["Planes in the registry", String(plan.inputs.registry)],
        ["US planes in the FAA file", String(plan.inputs.faa)],
        ["tar1090-db planes with a registration or type", String(plan.inputs.tar)],
        ["Caught planes", String(plan.inputs.caught)],
        [result.dryRun ? "Rows that would be written" : "Rows written", String(writtenRows)],
        ["... inserted", String(w.insert)],
        ["... filled", String(w.fill)],
        ["... corrected", String(w.correction)],
        ["... changed (new entry)", String(w.change)],
        ["... from review decisions", String(w.decision)],
        [
          "... in the no-points part (uncaught planes, short batches)",
          String(result.parts.noPoints),
        ],
        [
          "... in the points transaction (caught planes, changes, decisions)",
          String(result.parts.points),
        ],
        ["Planned rows skipped (changed or caught during the run)", String(result.skipped.length)],
        [
          "Caught planes whose points this run can move (the brake counts these)",
          String(result.brake.caughtPlanes),
        ],
        [
          "Caught US planes with identity unproven, nothing written",
          String(plan.counts["3c-unproven"] ?? 0),
        ],
        [
          "FAA hexes on more than one row, nothing written",
          String(plan.counts["faa-duplicate"] ?? 0),
        ],
        ["Review list", String(plan.review.length)],
        [
          "Unattended answers held for the owner",
          String(plan.decisions.filter((d) => d.state === "held").length),
        ],
      ],
    ),
    "",
  );

  out.push("## By rule", "");
  const ruleRows = Object.keys(RULE_LABELS)
    .filter((k) => plan.counts[k])
    .map((k) => [RULE_LABELS[k], String(plan.counts[k])]);
  for (const k of Object.keys(plan.counts)) {
    if (!(k in RULE_LABELS)) ruleRows.push([k, String(plan.counts[k])]);
  }
  out.push(
    ruleRows.length === 0
      ? "Nothing differs."
      : table(["Rule", "Planes"], ruleRows, Number.POSITIVE_INFINITY),
    "",
    "A plane can count under more than one line (a serial stored and a type corrected in one write). Lines 3d, 3e and 3f write nothing.",
    "",
  );

  out.push("## Points", "");
  const r = result.rescore;
  if (!r) {
    out.push("No caught plane's type moved, so nothing was re-scored.", "");
  } else {
    const delta = r.pointsAfter - r.pointsBefore;
    const granted = r.flagMoves.filter((m) => m.to).length;
    out.push(
      `${result.rescoredPlanes.length} caught planes re-scored: ${r.scanned} catches, ${r.changed} of them changed. Total points ${r.pointsBefore} → ${r.pointsAfter} (${signed(delta)}). First-of-type flags: ${granted} granted, ${r.flagMoves.length - granted} cleared (included in the total). Catches of other planes whose stale stored type was healed because a flag moved onto them: ${r.outOfScopeTypeChanges.length}.`,
      "",
    );
    if (r.transitions.length > 0) {
      out.push(
        table(
          ["Tier before", "Tier after", "Catches", "Points"],
          r.transitions.map((t) => [t.from, t.to, String(t.catches), signed(t.pointsDelta)]),
          Number.POSITIVE_INFINITY,
        ),
        "",
      );
    }
    if (r.tierMoves.length > 0) {
      const reg = new Map(
        plan.actions.map((a) => [
          a.icao24,
          a.fields.registration ?? a.before?.registration ?? null,
        ]),
      );
      const down = r.tierMoves.filter((m) => m.pointsDelta < 0);
      out.push(
        `Planes whose catches change tier: ${r.tierMoves.length} (${down.length} lose points). Largest loss first.`,
        "",
        table(
          ["Plane ID", "Registration", "Type", "Tier", "Catches (devices)", "Points"],
          r.tierMoves.map((m) => [
            m.icao24,
            reg.get(m.icao24) ?? "",
            `${typ(m.typecodeFrom)} → ${typ(m.typecodeTo)}`,
            `${m.from} → ${m.to}`,
            `${m.catches} (${m.devices})`,
            signed(m.pointsDelta),
          ]),
          200,
        ),
        "",
      );
    }
    if (r.flagMoves.length > 0) {
      out.push(
        table(
          ["First-of-type", "Catch", "Plane ID", "Type", "Points"],
          r.flagMoves.map((m) => [
            m.to ? "granted" : "cleared",
            m.catchId,
            m.icao24,
            typ(m.typecode),
            signed(m.pointsDelta),
          ]),
          30,
        ),
        "",
      );
    }
  }
  out.push(
    "Changes dated today move no points: every earlier catch keeps the entry that covered it.",
    "",
  );

  out.push("## Review list", "");
  if (plan.review.length === 0) {
    out.push("Empty.", "");
  } else {
    out.push(
      "Caught planes where the import could not prove which side is right, so it wrote nothing for them (4a lines are information: the change was applied, dated today). Answer each in `backend/data/registry-review-decisions.json` by pull request; the next run applies it. How to decide: backend/README.md, Daily registry import, Answering the review list.",
      "",
      table(
        [
          "Plane ID",
          "Registration",
          "Registry says",
          "Other source says",
          "Source",
          "Catches (devices)",
          "Tier if theirs",
          "Points if theirs",
          "Rule",
          "Note",
        ],
        plan.review.map((l) => reviewRow(l, result, ctx)),
        limit,
      ),
      "",
      ...(result.reviewEffectsMeasured < result.reviewEffectsTotal
        ? [
            `Points if theirs was measured for the first ${result.reviewEffectsMeasured} of ${result.reviewEffectsTotal} lines (the cap); the rest say "not measured".`,
            "",
          ]
        : []),
      ...(result.dryRun && result.reviewEffectsMeasured > 0
        ? [
            "On a dry run, Points if theirs is measured with this run's correction to that plane applied, but not its corrections to other planes. A line can differ by a first-of-type bonus after the real run, when the same player also caught another plane this run corrects.",
            "",
          ]
        : []),
      ...(result.reviewEffectsError
        ? [
            `Measuring the points effect failed (${result.reviewEffectsError}); the run itself is unaffected.`,
            "",
          ]
        : []),
      "To answer, add lines like these to the decisions file and change `answer` (`keep_ours`, `take_theirs`, or `take_theirs_as_change` with a `changeDate`), `reason` and `by`:",
      "",
      "```json",
      ...plan.review
        .slice(0, limit)
        .map((l) => `  ${decisionSnippet(l, ctx.today, result.changesAt)},`),
      "```",
      "",
    );
  }

  const applied = plan.decisions.filter((d) => d.state === "applied");
  const quiet = plan.decisions.filter((d) => d.state === "quiet");
  const stale = plan.decisions.filter((d) => d.state === "stale" || d.state === "obsolete");
  out.push("## Decisions", "");
  const held = plan.decisions.filter((d) => d.state === "held");
  out.push(
    `${applied.length} applied this run, ${quiet.length} in force with nothing to do, ${stale.length} no longer match, ${held.length} held for the owner.`,
    "",
  );
  if (held.length > 0) {
    out.push(
      `Unattended answers (by ${UNATTENDED_BY}) on lines that are the owner's. They were ignored; change \`by\` to your name to apply one.`,
      "",
      table(
        ["Plane ID", "Answer", "Signature", "Why held", "Reason"],
        held.map((d) => [
          d.decision.icao24,
          d.decision.answer,
          signatureText(d.decision),
          d.why,
          d.decision.reason,
        ]),
        Number.POSITIVE_INFINITY,
      ),
      "",
    );
  }
  if (applied.length > 0) {
    out.push(
      table(
        ["Plane ID", "Answer", "Signature", "What happened", "Reason", "By"],
        applied.map((d) => [
          d.decision.icao24,
          d.decision.answer,
          signatureText(d.decision),
          d.why,
          d.decision.reason,
          d.decision.by,
        ]),
        Number.POSITIVE_INFINITY,
      ),
      "",
    );
  }
  if (stale.length > 0) {
    out.push(
      "Decisions whose signature no longer matches. Their lines are back on the review list when there is still a disagreement; an obsolete one can be deleted.",
      "",
      table(
        ["Plane ID", "Answer", "Signature", "Why", "State"],
        stale.map((d) => [
          d.decision.icao24,
          d.decision.answer,
          signatureText(d.decision),
          d.why,
          d.state,
        ]),
        Number.POSITIVE_INFINITY,
      ),
      "",
    );
  }
  if (result.skipped.length > 0) {
    out.push(
      "## Skipped",
      "",
      table(
        ["Plane ID", "Why"],
        result.skipped.map((s) => [s.icao24, s.why]),
        30,
      ),
      "",
    );
  }
  out.push(
    "## Undo",
    "",
    `Every written row, in both parts, has a line in \`registry_change_log\` under run id \`${result.runId}\`. \`npm run registry:undo -- --run ${result.runId} --dry-run\` shows what undoing it would do.`,
  );
  return `${out.join("\n")}\n`;
}

function reviewRow(l: ReviewLine, result: ApplyResult, ctx: ReportContext): string[] {
  const effect = result.reviewEffects.get(l.icao24);
  const notes: string[] = [];
  if (l.military) notes.push("military");
  if (ctx.notable.has(l.icao24)) notes.push("notable");
  const changedAt = result.changesAt ?? l.changedAt;
  if (l.info && changedAt) {
    notes.push(
      `changed on ${changedAt.toISOString().slice(0, 10)}; back-date if you know the real date`,
    );
  }
  if (l.rule === "3f") notes.push("FAA type kept");
  if (l.faa) notes.push(`FAA ${l.faa.code} ${l.faa.aircraft}`);
  if (l.staleDecision) notes.push(`decision went stale (${l.staleDecision.answer})`);
  if (l.why) notes.push(l.why);
  const tierFrom = tier(ctx.rarity, l.ours.typecode);
  const tierTo = tier(ctx.rarity, l.theirs.typecode);
  return [
    l.icao24,
    reg(l.ours.registration),
    typ(l.ours.typecode),
    `${l.theirs.registration ?? ""} ${typ(l.theirs.typecode)}`.trim(),
    sourceName(l.theirs.source),
    `${l.caught.catches} (${l.caught.devices})`,
    tierFrom === tierTo ? `${tierTo} (same)` : `${tierFrom} → ${tierTo}`,
    l.info ? "applied" : effect ? signed(effect.pointsDelta) : "not measured",
    l.rule,
    notes.join("; "),
  ];
}

/**
 * The whole review list as JSON (`--review-out`): the report's table stops at
 * its row limit, and the first production run left 374 lines. One object per
 * line, with `decision` ready to move into the decisions file once `answer`,
 * `reason` and `by` are set.
 */
export function reviewListJson(plan: ImportPlan, today: string): string {
  return `${JSON.stringify(
    plan.review.map((l) => ({
      icao24: l.icao24,
      rule: l.rule,
      info: l.info,
      ours: l.ours,
      theirs: l.theirs,
      catches: l.caught.catches,
      devices: l.caught.devices,
      military: l.military,
      owner: l.owner ?? null,
      faa: l.faa ?? null,
      why: l.why ?? null,
      changedAt: l.changedAt?.toISOString() ?? null,
      decision: JSON.parse(`{${decisionSnippet(l, today)}}`)[l.icao24],
    })),
    null,
    1,
  )}\n`;
}

/** A ready-to-edit decisions line for one review line. */
export function decisionSnippet(l: ReviewLine, today: string, changesAt?: Date | null): string {
  const entry: Record<string, unknown> = {
    ours: l.ours,
    theirs: l.theirs,
    answer: l.info ? "take_theirs_as_change" : "keep_ours",
  };
  if (l.info) entry.changeDate = (changesAt ?? l.changedAt)?.toISOString();
  entry.reason = "";
  entry.by = "";
  entry.at = today;
  return `${JSON.stringify(l.icao24)}: ${JSON.stringify(entry)}`;
}
