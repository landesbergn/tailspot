/**
 * The stored copy of an import run (src/registry/reviewRun.ts): the body is
 * built from the plan and the apply result with nothing that names a player,
 * the catch evidence is read in a fixed number of statements, and the table
 * keeps the newest 30 rows and the newest applied one.
 */

import { asc, eq, sql } from "drizzle-orm";
import { describe, expect, it } from "vitest";
import type { RescoreReport } from "../src/catches/rescore.js";
import type { Database } from "../src/db/client.js";
import { catches, devices, registryReviewRuns } from "../src/db/schema.js";
import type { ApplyResult } from "../src/registry/importApply.js";
import type { DecisionOutcome, ImportPlan, ReviewLine } from "../src/registry/importPlan.js";
import type { ReviewDecision } from "../src/registry/reviewDecisions.js";
import {
  type ReviewRunContext,
  buildReviewRunBody,
  errorText,
  loadReviewEvidence,
  reviewRunsTableExists,
  saveFailedRun,
  saveReviewRun,
  scrubErrorText,
} from "../src/registry/reviewRun.js";
import {
  REVIEW_RUN_SCHEMA,
  type ReviewRunBody,
  type ReviewRunStatus,
} from "../src/registry/reviewRunTypes.js";
import { makeTestDb } from "./helpers/pgliteDb.js";

const NOW = new Date("2026-12-13T12:00:00.000Z");
const CHANGES_AT = new Date("2026-12-13T12:00:05.123Z");

const line = (icao24: string, extra: Partial<ReviewLine> = {}): ReviewLine => ({
  icao24,
  rule: "4b",
  info: false,
  ours: { registration: "C-FHMO", typecode: "B06" },
  theirs: { source: "tar1090", registration: "C-FHMO", typecode: "BCS3" },
  caught: { catches: 2, devices: 1 },
  military: false,
  ...extra,
});

const decision = (icao24: string, extra: Partial<ReviewDecision> = {}): ReviewDecision => ({
  icao24,
  ours: { registration: "N1", typecode: "PA46" },
  theirs: { source: "faa", registration: "N1", typecode: "P46T" },
  answer: "take_theirs",
  reason: "seen on the ramp",
  by: "noah",
  at: "2026-12-12",
  ...extra,
});

const plan = (review: ReviewLine[], decisions: DecisionOutcome[] = []): ImportPlan => ({
  actions: [],
  review,
  counts: { "4b-review": review.length },
  decisions,
  inputs: { registry: 10, faa: 5, tar: 6, caught: 4 },
});

const rescore = (extra: Partial<RescoreReport> = {}): RescoreReport => ({
  scanned: 7,
  distinctIcaos: 2,
  changed: 3,
  written: 3,
  pointsBefore: 100,
  pointsAfter: 130,
  transitions: [],
  tierMoves: [],
  flagMoves: [],
  outOfScopeTypeChanges: [],
  applied: true,
  ...extra,
});

const result = (extra: Partial<ApplyResult> = {}): ApplyResult => ({
  runId: "run-1",
  dryRun: false,
  refused: false,
  brake: { tripped: false, caughtPlanes: 2, rows: 9, reasons: [] },
  written: { insert: 2, fill: 1, correction: 2, change: 2, decision: 0 },
  parts: { noPoints: 5, points: 4 },
  skipped: [],
  rescore: null,
  rescoredPlanes: [],
  changesAt: CHANGES_AT,
  reviewEffects: new Map(),
  reviewEffectsTotal: 0,
  reviewEffectsMeasured: 0,
  logLines: 9,
  timings: { noPoints: 1, pointsTx: 1, reviewEffects: 1 },
  pace: { pausedMs: 0, checkpoints: 0 },
  ...extra,
});

const ctx = (extra: Partial<ReviewRunContext> = {}): ReviewRunContext => ({
  now: NOW,
  today: "2026-12-13",
  rarity: new Map<string, string | null>([
    ["B06", "uncommon"],
    ["BCS3", "rare"],
    ["NOTIER", null],
  ]),
  notable: new Set(),
  sources: ["FAA file, 5 rows"],
  answered: new Set(),
  evidence: new Map(),
  gitSha: "abc123",
  limits: { maxCaught: 25, maxRows: 2000 },
  ...extra,
});

/** Every object key anywhere in a JSON value. */
function keysOf(value: unknown, into = new Set<string>()): Set<string> {
  if (Array.isArray(value)) for (const v of value) keysOf(v, into);
  else if (value !== null && typeof value === "object") {
    for (const [k, v] of Object.entries(value)) {
      into.add(k);
      keysOf(v, into);
    }
  }
  return into;
}

describe("buildReviewRunBody", () => {
  it("fills the run's own fields", () => {
    const body = buildReviewRunBody(
      plan([line("c013c3")]),
      result({
        skipped: [{ icao24: "a00007", why: "the row changed" }],
        reviewEffectsTotal: 1,
        reviewEffectsMeasured: 1,
      }),
      ctx(),
    );
    expect(body).toMatchObject({
      schema: REVIEW_RUN_SCHEMA,
      runId: "run-1",
      status: "applied",
      at: NOW.toISOString(),
      gitSha: "abc123",
      sources: ["FAA file, 5 rows"],
      inputs: { registry: 10, faa: 5, tar: 6, caught: 4 },
      counts: { "4b-review": 1 },
      written: { insert: 2, fill: 1, correction: 2, change: 2, decision: 0 },
      brake: {
        tripped: false,
        caughtPlanes: 2,
        rows: 9,
        reasons: [],
        limits: { maxCaught: 25, maxRows: 2000 },
      },
      changesAt: CHANGES_AT.toISOString(),
      rescore: null,
      skipped: [{ icao24: "a00007", why: "the row changed" }],
      reviewEffects: { total: 1, measured: 1, error: null },
      decisions: { quiet: 0, outcomes: [] },
    });
    expect(body.error).toBeUndefined();
    expect(body.review).toHaveLength(1);
  });

  it("names each side's tier; a null type or a type with no tier is unknown", () => {
    const body = buildReviewRunBody(
      plan([
        line("c013c3"),
        line("a00001", {
          ours: { registration: "N1", typecode: null },
          theirs: { source: "faa", registration: "N1", typecode: "ZZZZ" },
        }),
        line("a00002", {
          ours: { registration: "N2", typecode: "NOTIER" },
          theirs: { source: "faa", registration: "N2", typecode: "B06" },
        }),
      ]),
      result(),
      ctx(),
    );
    expect(body.review?.map((l) => l.tiers)).toEqual([
      { ours: "uncommon", theirs: "rare" },
      { ours: "unknown", theirs: "unknown" },
      { ours: "unknown", theirs: "uncommon" },
    ]);
  });

  it("carries the measured effect, or says why there is none", () => {
    const lines = [
      line("measured"),
      line("info", { rule: "4a", info: true, changedAt: NOW }),
      line("sametype", {
        theirs: { source: "tar1090", registration: "C-OTHER", typecode: "B06" },
      }),
      line("notype", { theirs: { source: "tar1090", registration: "C-OTHER", typecode: null } }),
      line("overcap"),
    ];
    const body = buildReviewRunBody(
      plan(lines),
      result({ reviewEffects: new Map([["measured", { pointsDelta: -40, changed: 2 }]]) }),
      ctx(),
    );
    const by = new Map(body.review?.map((l) => [l.icao24, l]));
    expect(by.get("measured")).toMatchObject({
      effect: { pointsDelta: -40, changed: 2 },
      effectNote: null,
    });
    expect(by.get("info")).toMatchObject({ effect: null, effectNote: "information line" });
    expect(by.get("sametype")).toMatchObject({
      effect: null,
      effectNote: "theirs has no different type",
    });
    expect(by.get("notype")).toMatchObject({
      effect: null,
      effectNote: "theirs has no different type",
    });
    expect(by.get("overcap")).toMatchObject({ effect: null, effectNote: "not measured" });
  });

  it("a refused run is stored as refused, with no effects and the reason", () => {
    const body = buildReviewRunBody(
      plan(
        [line("c013c3"), line("info", { rule: "4a", info: true, changedAt: NOW })],
        [{ decision: decision("a00001"), state: "applied", why: "type corrected" }],
      ),
      result({
        refused: true,
        changesAt: null,
        brake: { tripped: true, caughtPlanes: 40, rows: 60, reasons: ["too many"] },
      }),
      ctx(),
    );
    expect(body.status).toBe("refused");
    expect(body.brake).toMatchObject({ tripped: true, caughtPlanes: 40, reasons: ["too many"] });
    expect(body.changesAt).toBeNull();
    expect(body.review?.map((l) => [l.effect, l.effectNote])).toEqual([
      [null, "the run was refused"],
      [null, "information line"],
    ]);
    // Planned, never written.
    expect(body.decisions?.outcomes[0]).toMatchObject({ state: "applied", written: false });
  });

  it("marks the owner's lines, notable planes and hexes already in the decisions file", () => {
    const stale = decision("a00003", { answer: "keep_ours", by: "claude-auto" });
    const body = buildReviewRunBody(
      plan([
        line("ae0001", { military: true, owner: "military" }),
        line("a00002", { owner: "notable" }),
        line("a00003", {
          owner: "tier",
          staleDecision: stale,
          faa: { code: "7102802", aircraft: "PIPER PA46-500TP" },
          why: "the serial rule",
        }),
        line("a00004"),
      ]),
      result(),
      ctx({ notable: new Set(["a00002"]), answered: new Set(["a00003"]) }),
    );
    expect(body.review?.map((l) => [l.icao24, l.owner, l.military, l.notable])).toEqual([
      ["ae0001", "military", true, false],
      ["a00002", "notable", false, true],
      ["a00003", "tier", false, false],
      ["a00004", null, false, false],
    ]);
    expect(body.review?.map((l) => l.alreadyAnswered)).toEqual([false, false, true, false]);
    expect(body.review?.[2]).toMatchObject({
      faa: { code: "7102802", aircraft: "PIPER PA46-500TP" },
      why: "the serial rule",
      staleDecision: {
        answer: "keep_ours",
        by: "claude-auto",
        at: "2026-12-12",
        signature: "N1/PA46 vs faa N1/P46T",
      },
    });
    expect(body.review?.[3]).toMatchObject({
      faa: null,
      why: null,
      staleDecision: null,
      changedAt: null,
      catches: 2,
      devices: 1,
    });
  });

  it("drafts the decisions line the report prints", () => {
    const body = buildReviewRunBody(
      plan([
        line("c013c3"),
        line("400001", {
          rule: "4a",
          info: true,
          changedAt: NOW,
          ours: { registration: "G-WXYZ", typecode: "P28A" },
          theirs: { source: "tar1090", registration: "G-WXYZ", typecode: "P28A" },
        }),
      ]),
      result(),
      ctx(),
    );
    expect(body.review?.[0].decision).toEqual({
      ours: { registration: "C-FHMO", typecode: "B06" },
      theirs: { source: "tar1090", registration: "C-FHMO", typecode: "BCS3" },
      answer: "keep_ours",
      reason: "",
      by: "",
      at: "2026-12-13",
    });
    // An information line: the change is dated at the run's own start.
    expect(body.review?.[1].decision).toMatchObject({
      answer: "take_theirs_as_change",
      changeDate: CHANGES_AT.toISOString(),
    });
    expect(body.review?.[1].changedAt).toBe(CHANGES_AT.toISOString());
  });

  it("counts quiet answers and reports the rest, with what was really written", () => {
    const move = {
      icao24: "a00001",
      typecodeFrom: "PA46",
      from: "common",
      typecodeTo: "P46T",
      to: "uncommon",
      catches: 3,
      devices: 2,
      pointsDelta: 45,
    };
    const body = buildReviewRunBody(
      plan(
        [],
        [
          { decision: decision("a00001"), state: "applied", why: "type corrected" },
          { decision: decision("a00002"), state: "applied", why: "type corrected" },
          { decision: decision("a00003"), state: "quiet", why: "in force" },
          { decision: decision("a00004"), state: "quiet", why: "in force" },
          { decision: decision("a00005"), state: "stale", why: "ours changed" },
          { decision: decision("a00006"), state: "obsolete", why: "no disagreement" },
          {
            decision: decision("a00007", {
              answer: "take_theirs_as_change",
              changeDate: new Date("2026-05-01T00:00:00Z"),
              by: "claude-auto",
            }),
            state: "held",
            why: "the line is the owner's",
          },
        ],
      ),
      result({
        skipped: [{ icao24: "a00002", why: "the row changed" }],
        rescore: rescore({ tierMoves: [move] }),
        rescoredPlanes: ["a00001", "a00009"],
      }),
      ctx(),
    );
    expect(body.decisions?.quiet).toBe(2);
    const { icao24: _hex, ...moveWithoutHex } = move;
    expect(body.decisions?.outcomes).toEqual([
      expect.objectContaining({
        icao24: "a00001",
        state: "applied",
        written: true,
        tierMoves: [moveWithoutHex],
        answer: "take_theirs",
        by: "noah",
        at: "2026-12-12",
        changeDate: null,
        why: "type corrected",
        ours: { registration: "N1", typecode: "PA46" },
        theirs: { source: "faa", registration: "N1", typecode: "P46T" },
      }),
      expect.objectContaining({
        icao24: "a00002",
        state: "applied",
        written: false,
        tierMoves: [],
      }),
      expect.objectContaining({ icao24: "a00005", state: "stale", written: null, tierMoves: null }),
      expect.objectContaining({ icao24: "a00006", state: "obsolete", written: null }),
      expect.objectContaining({
        icao24: "a00007",
        state: "held",
        written: null,
        tierMoves: null,
        changeDate: "2026-05-01T00:00:00.000Z",
      }),
    ]);
    expect(body.rescore).toEqual({
      planes: 2,
      scanned: 7,
      changed: 3,
      pointsBefore: 100,
      pointsAfter: 130,
    });
  });

  it("a dry run's applied answer is not written", () => {
    const body = buildReviewRunBody(
      plan([], [{ decision: decision("a00001"), state: "applied", why: "type corrected" }]),
      result({ dryRun: true }),
      ctx(),
    );
    expect(body.decisions?.outcomes[0].written).toBe(false);
  });

  it("keeps every tier move of an applied answer's plane", () => {
    const move = (typecodeFrom: string | null, from: string, catches: number) => ({
      icao24: "a00001",
      typecodeFrom,
      from,
      typecodeTo: "P46T",
      to: "rare",
      catches,
      devices: 1,
      pointsDelta: 5 * catches,
    });
    const body = buildReviewRunBody(
      plan([], [{ decision: decision("a00001"), state: "applied", why: "type corrected" }]),
      result({
        rescore: rescore({ tierMoves: [move(null, "unknown", 1), move("PA46", "common", 2)] }),
        rescoredPlanes: ["a00001"],
      }),
      ctx(),
    );
    expect(body.decisions?.outcomes[0].tierMoves).toEqual([
      expect.objectContaining({ from: "unknown", catches: 1 }),
      expect.objectContaining({ from: "common", catches: 2 }),
    ]);
    expect(body.decisions?.outcomes[0].tierMoves?.[0]).not.toHaveProperty("icao24");
  });

  it("stores nothing that names a player: no device, catch or location key", () => {
    const body = buildReviewRunBody(
      plan(
        [line("c013c3")],
        [{ decision: decision("a00001"), state: "applied", why: "type corrected" }],
      ),
      result({
        rescore: rescore({
          tierMoves: [
            {
              icao24: "a00001",
              typecodeFrom: "PA46",
              from: "common",
              typecodeTo: "P46T",
              to: "uncommon",
              catches: 1,
              devices: 1,
              pointsDelta: 5,
            },
          ],
          flagMoves: [
            {
              catchId: "catch-secret",
              deviceId: "device-secret",
              icao24: "a00001",
              typecode: "P46T",
              from: false,
              to: true,
              pointsDelta: 5,
            },
          ],
          outOfScopeTypeChanges: [
            { catchId: "catch-secret-2", icao24: "a00009", from: "C172", to: "C182" },
          ],
        }),
        rescoredPlanes: ["a00001"],
      }),
      ctx({
        evidence: new Map([
          [
            "c013c3",
            {
              firstCaughtAt: "2026-03-01T18:00:00.000Z",
              lastCaughtAt: "2026-05-24T17:30:00.000Z",
              callsigns: ["ACA573"],
              recent: [
                {
                  callsign: "ACA573",
                  caughtAt: "2026-05-24T17:30:00.000Z",
                  typecode: "B06",
                  rarity: "uncommon",
                },
              ],
            },
          ],
        ]),
      }),
    );
    const text = JSON.stringify(body);
    const keys = keysOf(JSON.parse(text));
    for (const banned of [
      "deviceId",
      "catchId",
      "device_id",
      "catch_id",
      "catchUuid",
      "lat",
      "lon",
      "observerLat",
      "observerLon",
      "flagMoves",
      "outOfScopeTypeChanges",
    ]) {
      expect(keys.has(banned), banned).toBe(false);
    }
    expect(text).not.toContain("secret");
    expect(body.review?.[0].evidence.callsigns).toEqual(["ACA573"]);
    // A line with no evidence loaded still has the empty shape.
    const bare = buildReviewRunBody(plan([line("c013c3")]), result(), ctx());
    expect(bare.review?.[0].evidence).toEqual({
      firstCaughtAt: null,
      lastCaughtAt: null,
      callsigns: [],
      recent: [],
    });
  });
});

describe("loadReviewEvidence", () => {
  it("reads the newest ten catches, the span and the callsigns, cut to the minute", async () => {
    const statements: { text: string; params: unknown[] }[] = [];
    const db = await makeTestDb({ onQuery: (text, params) => statements.push({ text, params }) });
    const [{ id: deviceId }] = await db
      .insert(devices)
      .values({ tokenHash: "evidence-device" })
      .returning({ id: devices.id });
    const caught = (n: number, icao24: string, at: string, callsign: string | null) => ({
      catchUuid: `00000000-0000-4000-8000-${String(n).padStart(12, "0")}`,
      deviceId,
      icao24,
      callsign,
      typecode: "B06",
      rarity: "uncommon",
      points: 10,
      caughtAt: new Date(at),
      observerLat: 37.8,
      observerLon: -122.3,
    });
    // 25 catches of one plane, one a day, each with seconds and milliseconds;
    // 22 distinct callsigns (two more repeat one) and one catch with none.
    const day = (d: number) => `2026-11-${String(d).padStart(2, "0")}T10:15:42.789Z`;
    const busy = Array.from({ length: 25 }, (_, i) => {
      const d = i + 1;
      const callsign =
        d === 25
          ? null
          : d === 24
            ? "TS001"
            : d === 23
              ? "TS002"
              : `TS${String(d).padStart(3, "0")}`;
      return caught(d, "aaaaaa", day(d), callsign);
    });
    await db
      .insert(catches)
      .values([...busy, caught(100, "bbbbbb", "2026-10-05T08:00:59.999Z", "SOLO1")]);

    statements.length = 0;
    const evidence = await loadReviewEvidence(db, ["aaaaaa", "cccccc", "bbbbbb", "aaaaaa"]);
    // Three statements for the chunk, however many hexes or catches.
    expect(statements).toHaveLength(3);
    for (const s of statements) {
      expect(s.params.some((p) => p instanceof Date)).toBe(false);
    }
    expect([...evidence.keys()].sort()).toEqual(["aaaaaa", "bbbbbb", "cccccc"]);

    const a = evidence.get("aaaaaa");
    expect(a?.recent).toHaveLength(10);
    expect(a?.recent.map((c) => c.caughtAt)).toEqual(
      Array.from({ length: 10 }, (_, i) => `2026-11-${25 - i}T10:15:00.000Z`),
    );
    expect(a?.recent[0]).toEqual({
      callsign: null,
      caughtAt: "2026-11-25T10:15:00.000Z",
      typecode: "B06",
      rarity: "uncommon",
    });
    expect(a?.recent[1].callsign).toBe("TS001");
    expect(a?.firstCaughtAt).toBe("2026-11-01T10:15:00.000Z");
    expect(a?.lastCaughtAt).toBe("2026-11-25T10:15:00.000Z");
    // 22 distinct callsigns, sorted, the first 20.
    expect(a?.callsigns).toEqual(
      Array.from({ length: 20 }, (_, i) => `TS${String(i + 1).padStart(3, "0")}`),
    );

    expect(evidence.get("bbbbbb")).toEqual({
      firstCaughtAt: "2026-10-05T08:00:00.000Z",
      lastCaughtAt: "2026-10-05T08:00:00.000Z",
      callsigns: ["SOLO1"],
      recent: [
        {
          callsign: "SOLO1",
          caughtAt: "2026-10-05T08:00:00.000Z",
          typecode: "B06",
          rarity: "uncommon",
        },
      ],
    });
    expect(evidence.get("cccccc")).toEqual({
      firstCaughtAt: null,
      lastCaughtAt: null,
      callsigns: [],
      recent: [],
    });
  });

  it("asks nothing for an empty list", async () => {
    const statements: string[] = [];
    const db = await makeTestDb({ onQuery: (text) => statements.push(text) });
    statements.length = 0;
    expect(await loadReviewEvidence(db, [])).toEqual(new Map());
    expect(statements).toEqual([]);
  });
});

describe("saving a run", () => {
  const body = (runId: string, status: ReviewRunStatus = "applied", lines = 0): ReviewRunBody => ({
    ...buildReviewRunBody(
      plan(Array.from({ length: lines }, (_, i) => line(`a0000${i}`))),
      result({ runId, refused: status === "refused" }),
      ctx(),
    ),
    status,
  });
  const stored = (db: Database) =>
    db
      .select()
      .from(registryReviewRuns)
      .orderBy(asc(registryReviewRuns.createdAt), asc(registryReviewRuns.runId));
  /** `count` rows a day apart from `fromDay` (days before NOW), oldest first. */
  const seed = async (
    db: Database,
    prefix: string,
    count: number,
    fromDay: number,
    status: ReviewRunStatus,
  ) => {
    await db.insert(registryReviewRuns).values(
      Array.from({ length: count }, (_, i) => ({
        runId: `${prefix}-${String(i).padStart(2, "0")}`,
        createdAt: new Date(NOW.getTime() - (fromDay - i) * 86_400_000),
        status,
        reviewLines: 0,
        body: body(`${prefix}-${i}`, status),
      })),
    );
  };

  it("knows whether the table is there", async () => {
    const db = await makeTestDb();
    expect(await reviewRunsTableExists(db)).toBe(true);
    await db.execute(sql`drop table registry_review_runs`);
    expect(await reviewRunsTableExists(db)).toBe(false);
  });

  it("stores the status, the line count and the body; a second save replaces the first", async () => {
    const db = await makeTestDb();
    await saveReviewRun(db, body("run-a", "applied", 2));
    let rows = await stored(db);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ runId: "run-a", status: "applied", reviewLines: 2 });
    expect((rows[0].body as ReviewRunBody).review?.map((l) => l.icao24)).toEqual([
      "a00000",
      "a00001",
    ]);
    const firstSavedAt = rows[0].createdAt.getTime();

    await saveReviewRun(db, body("run-a", "refused", 3));
    rows = await stored(db);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ runId: "run-a", status: "refused", reviewLines: 3 });
    expect((rows[0].body as ReviewRunBody).status).toBe("refused");
    expect(rows[0].createdAt.getTime()).toBeGreaterThanOrEqual(firstSavedAt);
  });

  it("keeps the newest 30 rows", async () => {
    const db = await makeTestDb();
    await seed(db, "old", 35, 40, "applied");
    await saveReviewRun(db, body("today"));
    const rows = await stored(db);
    expect(rows).toHaveLength(30);
    // The six oldest went; today's is the newest.
    expect(rows[0].runId).toBe("old-06");
    expect(rows[29].runId).toBe("today");
  });

  it("never deletes the newest applied row, however many newer runs were refused or failed", async () => {
    const db = await makeTestDb();
    await seed(db, "applied", 2, 60, "applied");
    await seed(db, "refused", 20, 40, "refused");
    await seed(db, "failed", 10, 15, "failed");
    await saveReviewRun(db, body("today", "refused"));
    const rows = await stored(db);
    // The newest 30 (29 seeded and today's) and the newer of the two applied rows.
    expect(rows).toHaveLength(31);
    expect(rows[0]).toMatchObject({ runId: "applied-01", status: "applied" });
    expect(rows.filter((r) => r.status === "applied")).toHaveLength(1);
    expect(rows[1].runId).toBe("refused-01");
    expect(rows[30].runId).toBe("today");

    // A failed run trims the same way.
    await saveFailedRun(db, "broken", new Error("boom"), NOW, null);
    const after = await stored(db);
    expect(after).toHaveLength(31);
    expect(after[0].runId).toBe("applied-01");
    expect(after[1].runId).toBe("refused-02");
  });

  it("stores a failed run with the error and nothing else", async () => {
    const db = await makeTestDb();
    await saveFailedRun(db, "run-f", new Error("x".repeat(2500)), NOW, "abc123");
    const [row] = await stored(db);
    expect(row).toMatchObject({ runId: "run-f", status: "failed", reviewLines: 0 });
    expect(row.body).toEqual({
      schema: REVIEW_RUN_SCHEMA,
      runId: "run-f",
      status: "failed",
      at: NOW.toISOString(),
      gitSha: "abc123",
      error: "x".repeat(2000),
    });
    // Something thrown that is not an Error.
    await saveFailedRun(db, "run-g", "a string", NOW, null);
    const rows = await stored(db);
    expect((rows.find((r) => r.runId === "run-g")?.body as ReviewRunBody).error).toBe("a string");
  });

  it("a failed statement is stored without its values", async () => {
    const device = "7b1f6f0e-52a4-4c1d-9c55-0f1f9a3f8a11";
    const driver = Object.assign(new Error("canceling statement due to statement timeout"), {
      code: "57014",
    });
    const failed = Object.assign(
      new Error(
        `Failed query: select "device_id" from "catches" where "device_id" in ($1, $2)\nparams: ${device},${device}`,
      ),
      { cause: driver, query: "select …", params: [device, device] },
    );
    const db = await makeTestDb();
    await saveFailedRun(db, "run-q", failed, NOW, null);
    const [row] = await db
      .select()
      .from(registryReviewRuns)
      .where(eq(registryReviewRuns.runId, "run-q"));
    const stored = JSON.stringify(row.body);
    expect(stored).not.toContain(device);
    expect(stored).not.toContain("params");
    expect((row.body as { error: string }).error).toMatch(
      /^canceling statement due to statement timeout \(57014\): Failed query: select/,
    );
  });

  it("blanks an id that is in the message itself", () => {
    expect(scrubErrorText("no row for 7b1f6f0e-52a4-4c1d-9c55-0f1f9a3f8a11 here")).toBe(
      "no row for <id> here",
    );
    expect(errorText("plain")).toBe("plain");
  });

  it("a failure after the run was saved leaves the saved list standing", async () => {
    const db = await makeTestDb();
    await saveReviewRun(db, body("run-a", "applied", 1));
    await saveFailedRun(db, "run-a", new Error("late"), NOW, null);
    const rows = await stored(db);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ status: "applied", reviewLines: 1 });
  });
});
