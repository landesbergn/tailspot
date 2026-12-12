import { mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import type { AcftRef } from "../src/ingest/faa.js";
import { makeNotable } from "../src/notable/mapping.js";
import {
  REGISTRY_ACCEPTED_PATH,
  type RefreshResult,
  acceptedLine,
  exclusionLine,
  needsDecision,
  parseRegistryAccepted,
  parseUpstreamAirframes,
  renderReport,
  undecidedMismatches,
} from "../src/notable/refresh.js";
import {
  type FaaRecord,
  type UpstreamAirframe,
  auditAgainstRegistry,
  isUsIcao24,
  readFaaMaster,
  registrySignature,
} from "../src/notable/registryAudit.js";
import { CELEBRITY_AIRFRAMES, EXCLUDED_AIRFRAMES } from "../src/notable/reviewed.js";

const ref = (manufacturer: string, model: string): AcftRef => ({
  manufacturer,
  model,
  typeAircraft: "",
  typeEngine: "",
});

const ACFTREF = new Map<string, AcftRef>([
  ["S64", ref("ERICKSON AIR-CRANE INC", "S-64F")],
  ["DRONE", ref("DJI", "AGRAS T100")],
  ["G650", ref("GULFSTREAM AEROSPACE CORP", "GVI (G650ER)")],
  ["C750", ref("CESSNA", "750")],
  ["AC690", ref("ROCKWELL INTERNATIONAL", "690B")],
]);
const TYPECODES = new Map([
  ["S64", "S64"],
  ["G650", "GLF6"],
  ["C750", "C750"],
  ["AC690", "AC6L"],
]);

function upstream(over: Partial<UpstreamAirframe> = {}): UpstreamAirframe {
  return {
    icao24: "a1008d",
    registration: "N164AC",
    operator: "Erickson Air-Crane",
    type: "S-64E Skycrane",
    icaoType: "S64",
    ...over,
  };
}

function faa(over: Partial<FaaRecord> = {}): FaaRecord {
  return {
    nNumber: "N164AC",
    mfrMdlCode: "S64",
    owner: "ERICKSON AIR-CRANE INC",
    otherNames: [],
    certIssued: "20100101",
    ...over,
  };
}

function verdict(u: UpstreamAirframe, f: FaaRecord): string | undefined {
  return auditAgainstRegistry([u], new Map([[u.icao24, f]]), ACFTREF, TYPECODES)[0]?.verdict;
}

describe("registry audit", () => {
  it("knows the US block", () => {
    expect(isUsIcao24("a00001")).toBe(true);
    expect(isUsIcao24("afffff")).toBe(true);
    expect(isUsIcao24("400f01")).toBe(false);
  });

  it("the same type is ok, whoever owns it", () => {
    expect(verdict(upstream(), faa())).toBe("ok");
    expect(verdict(upstream(), faa({ owner: "SOMEBODY ELSE LLC" }))).toBe("ok");
  });

  it("a different type under an unrelated owner is a mismatch", () => {
    expect(verdict(upstream(), faa({ mfrMdlCode: "DRONE", owner: "WAYMAN MARK A" }))).toBe(
      "mismatch",
    );
  });

  it("a different type with no owner on record is a mismatch", () => {
    expect(verdict(upstream(), faa({ mfrMdlCode: "DRONE", owner: "", certIssued: "" }))).toBe(
      "mismatch",
    );
  });

  it("a different type under a matching owner or a trustee is a replacement", () => {
    const g5 = upstream({ operator: "Nike Corporation", type: "Gulfstream G-V", icaoType: "GLF5" });
    expect(verdict(g5, faa({ mfrMdlCode: "G650", owner: "NIKE INC" }))).toBe("replaced");
    expect(verdict(g5, faa({ mfrMdlCode: "G650", owner: "BANK OF UTAH TRUSTEE" }))).toBe(
      "replaced",
    );
    expect(
      verdict(g5, faa({ mfrMdlCode: "G650", owner: "SWOOSH LLC", otherNames: ["NIKE INC"] })),
    ).toBe("replaced");
  });

  it("an upstream operator that names nobody is never a mismatch", () => {
    const priv = upstream({ operator: "Private" });
    expect(verdict(priv, faa({ mfrMdlCode: "DRONE", owner: "WAYMAN MARK A" }))).toBe("replaced");
  });

  it("differing designators with the same maker and model number are the same type", () => {
    // Upstream files the Citation X as C56X; the registry calls it a Cessna 750.
    const citation = upstream({ type: "Cessna Citation 750 X", icaoType: "C56X" });
    expect(verdict(citation, faa({ mfrMdlCode: "C750", owner: "SIDELINE INC" }))).toBe("ok");
    const commander = upstream({ type: "Rockwell Commander 690/840", icaoType: "AC90" });
    expect(verdict(commander, faa({ mfrMdlCode: "AC690", owner: "SOMEBODY LLC" }))).toBe("ok");
  });

  it("gives no finding without a registry record, and ok for an unknown model code", () => {
    expect(auditAgainstRegistry([upstream()], new Map(), ACFTREF, TYPECODES)).toEqual([]);
    expect(verdict(upstream(), faa({ mfrMdlCode: "NOPE", owner: "X" }))).toBe("ok");
  });

  it("reads only the wanted hexes from MASTER.txt", async () => {
    const dir = mkdtempSync(join(tmpdir(), "master-test-"));
    const header =
      "N-NUMBER,SERIAL NUMBER,MFR MDL CODE,NAME,CERT ISSUE DATE,OTHER NAMES(1),OTHER NAMES(2),OTHER NAMES(3),OTHER NAMES(4),OTHER NAMES(5),MODE S CODE HEX,";
    const rows = [
      "164AC ,1 ,DRONE  ,WAYMAN MARK A   ,20260817,ACME FARMS ,,,,,A1008D    ,",
      "1     ,2 ,S64    ,SOMEONE         ,20000101,,,,,,A00001    ,",
    ];
    // The real file starts with a UTF-8 byte-order mark, read here as latin-1.
    const path = join(dir, "MASTER.txt");
    writeFileSync(path, `\u00ef\u00bb\u00bf${header}\n${rows.join("\n")}\n`, "latin1");
    const { records, rowsRead } = await readFaaMaster(path, new Set(["a1008d"]));
    expect(rowsRead).toBe(2);
    expect([...records.keys()]).toEqual(["a1008d"]);
    expect(records.get("a1008d")).toEqual({
      nNumber: "N164AC",
      mfrMdlCode: "DRONE",
      owner: "WAYMAN MARK A",
      otherNames: ["ACME FARMS"],
      certIssued: "20260817",
    });
  });
});

describe("refresh", () => {
  const mismatch = auditAgainstRegistry(
    [upstream()],
    new Map([["a1008d", faa({ mfrMdlCode: "DRONE", owner: "WAYMAN MARK A" })]]),
    ACFTREF,
    TYPECODES,
  );

  it("parses the upstream fields it needs, first row winning", () => {
    const csv = [
      "$ICAO,$Registration,$Operator,$Type,$ICAO Type,#CMPG,$Tag 1,$#Tag 2,$#Tag 3,Category,$#Link",
      "A1008D,N164AC,Erickson Air-Crane,S-64E Skycrane,S64,Civ,,,,Big Hello,",
      "A1008D,N164AC,Someone Else,Other,X,Civ,,,,Big Hello,",
    ].join("\n");
    const rows = parseUpstreamAirframes(csv);
    expect(rows.size).toBe(1);
    expect(rows.get("a1008d")).toEqual({ ...upstream(), category: "Big Hello" });
  });

  it("a keep decision silences a mismatch until the registry record changes", () => {
    const sig = registrySignature(mismatch[0].faa);
    expect(undecidedMismatches(mismatch, new Map())).toHaveLength(1);
    expect(undecidedMismatches(mismatch, new Map([["a1008d", sig]]))).toHaveLength(0);
    expect(undecidedMismatches(mismatch, new Map([["a1008d", `${sig} LLC`]]))).toHaveLength(1);
  });

  it("prints paste-ready lines for both decisions", () => {
    expect(exclusionLine(mismatch[0], "2026-12-12")).toBe(
      '  "a1008d", // N164AC: listed as Erickson Air-Crane S-64E Skycrane, registry has a DJI AGRAS T100 (N164AC, checked 2026-12-12)',
    );
    expect(acceptedLine(mismatch[0])).toBe('  "a1008d": "N164AC|DRONE|WAYMAN MARK A",');
  });

  it("escapes a backslash in a table cell, so it cannot undo the escape after it", () => {
    const result: RefreshResult = {
      before: new Map(),
      after: new Map([["a00003", makeNotable("team", "A \\| B")]]),
      upstream: new Map(),
      mismatches: [],
      faaChecked: 0,
    };
    expect(renderReport(result, "2026-12-12")).toContain("A \\\\\\| B");
  });

  it("keeps a hostile operator on one comment line", () => {
    const evil = { ...mismatch[0], upstream: upstream({ operator: "x */\nprocess.exit()" }) };
    const line = exclusionLine(evil, "2026-12-12");
    expect(line).not.toContain("\n");
    expect(line).not.toContain("*/");
  });

  it("reports additions, changes, removals and what needs a decision", () => {
    const celebrity = Object.keys(CELEBRITY_AIRFRAMES)[0];
    const before = new Map([
      ["a00001", makeNotable("business", "Old Name")],
      ["a00002", makeNotable("working", "Gone Soon")],
      ["a1008d", makeNotable("special", "Erickson Air-Crane")],
    ]);
    const after = new Map([
      ["a00001", makeNotable("business", "New Name")],
      ["a00003", makeNotable("team", "A | <b>[Team](x)")],
      ["a1008d", makeNotable("special", "Erickson Air-Crane")],
    ]);
    const result: RefreshResult = {
      before,
      after,
      upstream: new Map([["a1008d", { ...upstream(), category: "Big Hello" }]]),
      mismatches: mismatch,
      faaChecked: 1,
    };
    const report = renderReport(result, "2026-12-12");
    expect(report).toContain("| Added by upstream | 1 |");
    expect(report).toContain("| Removed by upstream | 1 |");
    expect(report).toContain("| Business jet · Old Name | Business jet · New Name |");
    expect(report).toContain("A \\| &lt;b&gt;\\[Team\\](x)");
    expect(report).toContain("| a00002 | Special mission · Gone Soon |");
    expect(report).toContain("N164AC");
    expect(report).toContain('"a1008d": "N164AC|DRONE|WAYMAN MARK A",');
    // Every reviewed celebrity is missing from this tiny list, so all have lapsed.
    expect(report).toContain("Reviewed celebrities whose row changed upstream");
    expect(report).toContain(CELEBRITY_AIRFRAMES[celebrity]);
    expect(needsDecision(result)).toBe(true);
  });

  it("the committed keep decisions are well formed and none is also excluded", () => {
    const accepted = parseRegistryAccepted(readFileSync(REGISTRY_ACCEPTED_PATH, "utf8"));
    expect(accepted.size).toBeGreaterThan(0);
    for (const [hex, signature] of accepted) {
      expect(hex, hex).toMatch(/^a[0-9a-f]{5}$/);
      expect(signature.split("|"), hex).toHaveLength(3);
      expect(EXCLUDED_AIRFRAMES.has(hex), hex).toBe(false);
    }
  });
});
