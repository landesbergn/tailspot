import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  type AcceptedDrift,
  type BaselineDrift,
  DEFAULT_DRIFT_OPTIONS,
  type DriftPlane,
  assertNoOverlap,
  findDrift,
  hasWaiting,
  parseAcceptedDrift,
  parseBaselineDrift,
  parseTar1090,
  renderDriftReport,
} from "../src/registry/drift.js";

/** n planes under one model code, hexes unique per code. */
function planes(
  code: string,
  ours: string | null,
  n: number,
  aircraft = "BOEING 737-8",
): DriftPlane[] {
  return Array.from({ length: n }, (_, i) => ({
    icao24: `${code.padStart(3, "0").slice(0, 3)}${String(i).padStart(3, "0")}`.toLowerCase(),
    code,
    aircraft,
    ours,
  }));
}

/** tar1090 types for a code's planes: the first `counts[type]` planes get each type. */
function tarFor(ps: DriftPlane[], counts: Record<string, number>): Map<string, string> {
  const m = new Map<string, string>();
  let i = 0;
  for (const [type, n] of Object.entries(counts)) {
    for (let k = 0; k < n; k++) m.set(ps[i++].icao24, type);
  }
  return m;
}

const NONE = new Map<string, AcceptedDrift>();
const NO_BASELINE = new Map<string, BaselineDrift>();

describe("parseTar1090", () => {
  it("reads icao24;registration;typecode and skips rows with no type or a bad hex", () => {
    const csv = [
      "A00001;N1;C680;0001;CESSNA 680 Citation Sovereign;;FAA;",
      "a00002;N1A;;00;;;GOODYEAR;",
      "00A7C0;ZS-PAT;cl60;00;BOMBARDIER CL-600 Challenger;;;",
      "zzzzzz;N9;B738;00;;;;",
      "",
    ].join("\n");
    const { types, rows } = parseTar1090(csv);
    expect(rows).toBe(4);
    expect(types.get("a00001")).toBe("C680");
    expect(types.get("00a7c0")).toBe("CL60");
    expect(types.has("a00002")).toBe(false);
    expect(types.has("zzzzzz")).toBe(false);
  });
});

describe("findDrift", () => {
  it("reports a code where tar1090's majority differs from ours (the 737 MAX shape)", () => {
    const ps = planes("13844FZ", "B738", 20);
    const r = findDrift(ps, tarFor(ps, { B38M: 18, B738: 2 }), NONE);
    expect(r.findings).toHaveLength(1);
    expect(r.findings[0]).toMatchObject({
      code: "13844FZ",
      planes: 20,
      tarTyped: 20,
      tarTypeCount: 2,
      equal: 2,
      ours: "B738",
      theirs: "B38M",
      theirsCount: 18,
    });
  });

  it("stays quiet when ours is the majority, or when the majority is under 80%", () => {
    const a = planes("1111111", "B738", 10);
    const b = planes("2222222", "B738", 10);
    const r = findDrift(
      [...a, ...b],
      new Map([...tarFor(a, { B738: 9, B38M: 1 }), ...tarFor(b, { B38M: 7, B738: 3 })]),
      NONE,
    );
    expect(r.findings).toHaveLength(0);
  });

  it("needs at least minPlanes planes with a tar1090 type, not planes in total", () => {
    const ps = planes("3333333", "B738", 50);
    // Only 4 planes have a tar1090 type.
    expect(findDrift(ps, tarFor(ps, { B38M: 4 }), NONE).findings).toHaveLength(0);
    expect(findDrift(ps, tarFor(ps, { B38M: 5 }), NONE).findings).toHaveLength(1);
    expect(
      findDrift(ps, tarFor(ps, { B38M: 5 }), NONE, NO_BASELINE, { minPlanes: 6, minShare: 0.8 })
        .findings,
    ).toHaveLength(0);
  });

  it("lists an unmapped code as a gap, never as a finding", () => {
    const ps = planes("4444444", null, 6, "SOME GLIDER");
    const r = findDrift(ps, tarFor(ps, { GLID: 6 }), NONE);
    expect(r.findings).toHaveLength(0);
    expect(r.unmapped).toHaveLength(1);
    expect(r.unmapped[0]).toMatchObject({ code: "4444444", ours: null, theirs: "GLID" });
    const md = renderDriftReport(r, "2026-12-13", DEFAULT_DRIFT_OPTIONS);
    expect(md).toContain("## Unmapped");
    expect(md).toContain("1 codes, 6 planes");
  });

  it("lists only the 30 biggest unmapped codes by name, but counts them all", () => {
    const ps: DriftPlane[] = [];
    for (let c = 0; c < 40; c++)
      ps.push(...planes(`U${String(c).padStart(2, "0")}`, null, 6 + c, `GLIDER${c}`));
    const tar = new Map<string, string>();
    for (const p of ps) tar.set(p.icao24, "GLID");
    const md = renderDriftReport(findDrift(ps, tar, NONE), "2026-12-13", DEFAULT_DRIFT_OPTIONS);
    expect(md).toContain("40 FAA model codes");
    expect(md).toContain("GLIDER39");
    expect(md).not.toContain("GLIDER5 ");
    expect(md).toContain("…and 10 more.");
  });

  it("uses our most common type for a code the serial rule splits, and sorts by plane count", () => {
    const ch = [...planes("5555555", "CL30", 8), ...planes("5555555", "CL35", 3)].map((p, i) => ({
      ...p,
      icao24: `55${String(i).padStart(4, "0")}`,
    }));
    const small = planes("6666666", "B738", 6);
    const big = planes("7777777", "B738", 30);
    const tar = new Map([
      ...tarFor(ch, { CL35: 11 }),
      ...tarFor(small, { B38M: 6 }),
      ...tarFor(big, { B38M: 30 }),
    ]);
    const r = findDrift([...small, ...ch, ...big], tar, NONE);
    expect(r.findings.map((f) => f.code)).toEqual(["7777777", "5555555", "6666666"]);
    expect(r.findings[1].ours).toBe("CL30");
    expect(r.findings[1].equal).toBe(3);
  });

  it("an accepted line silences a finding while both types match, and returns when either changes", () => {
    const ps = planes("2072401", "C172", 10, "CESSNA 172R");
    const tar = tarFor(ps, { C72R: 10 });
    const line: AcceptedDrift = { ours: "C172", theirs: "C72R", reason: "fixed gear" };

    const quiet = findDrift(ps, tar, new Map([["2072401", line]]));
    expect(quiet.findings).toHaveLength(0);
    expect(quiet.accepted).toHaveLength(1);
    expect(quiet.accepted[0].reason).toBe("fixed gear");

    // Our type for the code changed.
    const oursMoved = planes("2072401", "C72R", 10, "CESSNA 172R");
    expect(
      findDrift(oursMoved, tarFor(oursMoved, { C172: 10 }), new Map([["2072401", line]])).findings,
    ).toHaveLength(1);

    // tar1090's type for the code changed.
    const theirsMoved = findDrift(ps, tarFor(ps, { C172R: 10 }), new Map([["2072401", line]]));
    expect(theirsMoved.findings).toHaveLength(1);
    expect(theirsMoved.staleAccepted[0].why).toContain("reported again");
  });

  it("says why a line is stale when the code is no longer checked, not that it agrees", () => {
    const line = { ours: "B738", theirs: "B38M", reason: "x" };
    const ps = planes("8888888", "B738", 20);
    // Only 4 planes have a tar1090 type now.
    const few = findDrift(ps, tarFor(ps, { B38M: 4 }), new Map([["8888888", line]]));
    expect(few.staleAccepted[0].why).toContain("only 4");
    expect(few.staleAccepted[0].why).not.toContain("agree");
    // tar1090's majority fell under 80%.
    const split = findDrift(ps, tarFor(ps, { B38M: 12, B738: 8 }), new Map([["8888888", line]]));
    expect(split.staleAccepted[0].why).toContain("holds only 60%");
    expect(split.staleAccepted[0].why).not.toContain("agree");
  });

  it("lists accepted lines that no longer describe anything", () => {
    const ps = planes("8888888", "B738", 10);
    const r = findDrift(
      ps,
      tarFor(ps, { B738: 10 }),
      new Map([
        ["8888888", { ours: "B738", theirs: "B38M", reason: "x" }],
        ["9999999", { ours: null, theirs: "GLID", reason: "y" }],
      ]),
    );
    expect(r.staleAccepted.map((s) => s.code)).toEqual(["8888888", "9999999"]);
    expect(r.staleAccepted[0].why).toContain("agree");
    expect(r.staleAccepted[1].why).toContain("no US plane");
  });

  it("matches an accepted line for an unmapped code with ours: null", () => {
    const ps = planes("4444444", null, 6);
    const r = findDrift(
      ps,
      tarFor(ps, { GLID: 6 }),
      new Map([["4444444", { ours: null, theirs: "GLID", reason: "gliders" }]]),
    );
    expect(r.findings).toHaveLength(0);
    expect(r.accepted).toHaveLength(1);
  });
});

describe("baseline", () => {
  const line: BaselineDrift = {
    ours: "B738",
    theirs: "B38M",
    planes: 20,
    added: "2026-12-13",
    reason: "not proven",
  };

  it("keeps a wrong-type finding quiet while both types match, and reports it as waiting", () => {
    const ps = planes("13844FZ", "B738", 20);
    const r = findDrift(ps, tarFor(ps, { B38M: 20 }), NONE, new Map([["13844FZ", line]]));
    expect(r.findings).toHaveLength(0);
    expect(r.baseline).toHaveLength(1);
    expect(r.baseline[0]).toMatchObject({ code: "13844FZ", added: "2026-12-13" });
    const md = renderDriftReport(r, "2026-12-14", DEFAULT_DRIFT_OPTIONS);
    expect(md).toContain("## Waiting for a decision");
    expect(md).toContain("not proven");
  });

  it("returns as a new finding when either side's type for the code changes", () => {
    const ps = planes("13844FZ", "B738", 20);
    const theirsMoved = findDrift(ps, tarFor(ps, { B39M: 20 }), NONE, new Map([["13844FZ", line]]));
    expect(theirsMoved.findings).toHaveLength(1);
    expect(theirsMoved.staleBaseline[0].why).toContain("reported again");

    const oursMoved = planes("13844FZ", "B739", 20);
    const r = findDrift(
      oursMoved,
      tarFor(oursMoved, { B38M: 20 }),
      NONE,
      new Map([["13844FZ", line]]),
    );
    expect(r.findings).toHaveLength(1);
  });

  it("flags a baseline line whose code agrees now (the map was fixed)", () => {
    const ps = planes("13844FZ", "B38M", 20);
    const r = findDrift(ps, tarFor(ps, { B38M: 20 }), NONE, new Map([["13844FZ", line]]));
    expect(r.findings).toHaveLength(0);
    expect(r.baseline).toHaveLength(0);
    expect(r.staleBaseline[0].why).toContain("agree");
    expect(renderDriftReport(r, "2026-12-14", DEFAULT_DRIFT_OPTIONS)).toContain("no longer apply");
  });

  it("is an error for a model code to be in both files", () => {
    const accepted = new Map([["13844FZ", { ours: "B738", theirs: "B38M", reason: "x" }]]);
    expect(() => assertNoOverlap(accepted, new Map([["13844FZ", line]]))).toThrow(/both/);
    const ps = planes("13844FZ", "B738", 20);
    expect(() =>
      findDrift(ps, tarFor(ps, { B38M: 20 }), accepted, new Map([["13844FZ", line]])),
    ).toThrow(/both/);
  });

  it("counts a stale accepted line as waiting, so the weekly issue does not close over it", () => {
    const ps = planes("8888888", "B738", 20);
    const tar = tarFor(ps, { B738: 20 });
    const stale = findDrift(
      ps,
      tar,
      new Map([["8888888", { ours: "B738", theirs: "B38M", reason: "x" }]]),
    );
    expect(stale.findings).toHaveLength(0);
    expect(hasWaiting(stale)).toBe(true);
    expect(hasWaiting(findDrift(ps, tar, NONE))).toBe(false);
  });

  it("refuses a malformed baseline entry", () => {
    expect(() => parseBaselineDrift('{"1": {"ours": "A", "theirs": "B"}}')).toThrow(/bad entry/);
    expect(() =>
      parseBaselineDrift(
        '{"1": {"ours": "A", "theirs": "B", "planes": 5, "added": "yesterday", "reason": "r"}}',
      ),
    ).toThrow(/bad entry/);
  });
});

describe("renderDriftReport", () => {
  it("caps the listed findings but keeps the total, and neutralises text from outside data", () => {
    const ps: DriftPlane[] = [];
    for (let c = 0; c < 5; c++)
      ps.push(...planes(`C${c}`, "B738", 6, c === 0 ? "EVIL @user <b>x</b> | `y`" : "BOEING"));
    const tar = new Map<string, string>();
    for (const p of ps) tar.set(p.icao24, "B38M");
    const r = findDrift(ps, tar, NONE);
    const md = renderDriftReport(r, "2026-12-13", DEFAULT_DRIFT_OPTIONS, 3);
    expect(md).toContain("| New wrong-type findings | 5 |");
    expect(md).toContain("…and 2 more.");
    expect(md).not.toContain("@user");
    expect(md).not.toContain("<b>");
  });
});

describe("committed accepted file", () => {
  it("parses, and every line gives a reason", () => {
    const text = readFileSync(
      new URL("../data/registry-drift-accepted.json", import.meta.url),
      "utf8",
    );
    const accepted = parseAcceptedDrift(text);
    expect(accepted.size).toBeGreaterThan(0);
    for (const [code, line] of accepted) {
      expect(line.reason.length, code).toBeGreaterThan(10);
      expect(line.ours, code).not.toBe(line.theirs);
    }
  });

  it("shares no model code with the committed baseline", () => {
    const read = (f: string) => readFileSync(new URL(`../data/${f}`, import.meta.url), "utf8");
    const accepted = parseAcceptedDrift(read("registry-drift-accepted.json"));
    const baseline = parseBaselineDrift(read("registry-drift-baseline.json"));
    expect(baseline.size).toBeGreaterThan(0);
    for (const [code, line] of baseline) {
      expect(line.reason.length, code).toBeGreaterThan(10);
      expect(line.ours, code).not.toBe(line.theirs);
    }
    expect(() => assertNoOverlap(accepted, baseline)).not.toThrow();
  });

  it("refuses a malformed entry", () => {
    expect(() => parseAcceptedDrift('{"1": {"ours": "A"}}')).toThrow(/bad entry/);
    expect(() => parseAcceptedDrift("[]")).toThrow();
  });
});
