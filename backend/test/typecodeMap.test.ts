import { describe, expect, it } from "vitest";
import { loadTypecodeMap, parseTypecodeMap } from "../src/ingest/typecodeMap.js";

/**
 * Unit tests for the committed-map loader (WP 1.4b). The on-disk load path is
 * exercised end-to-end by faa.test.ts via the injected map; here we cover the
 * pure parse function (string in -> Map out) in isolation.
 */
describe("parseTypecodeMap", () => {
  it("parses a code -> designator object into a Map", () => {
    const map = parseTypecodeMap('{"1380530":"B738","2072725":"SR22"}');
    expect(map.size).toBe(2);
    expect(map.get("1380530")).toBe("B738");
    expect(map.get("2072725")).toBe("SR22");
  });

  it("trims keys and uppercases designators", () => {
    const map = parseTypecodeMap('{" 0560200 ":"c172"}');
    expect(map.get("0560200")).toBe("C172");
  });

  it("skips empty/non-string entries defensively", () => {
    const map = parseTypecodeMap('{"good":"B738","empty":"","missing":null,"num":42}');
    expect(map.size).toBe(1);
    expect(map.get("good")).toBe("B738");
  });

  it("returns an empty map for an empty object", () => {
    expect(parseTypecodeMap("{}").size).toBe(0);
  });
});

/**
 * The committed map itself, for the variants a prefix rule once swallowed.
 * Each code is the FAA "MFR MDL CODE"; the comment is its ACFTREF model. A
 * registry audit against tar1090-db on 2026-12-12 found 799 caught 737 MAXes
 * typed as 737 NGs because "737-8" matched the "737-8xx" rule.
 */
describe("committed faa-typecode-map.json", () => {
  const map = loadTypecodeMap();

  it.each([
    ["13843FZ", "B37M"], // BOEING 737-7
    ["13844FZ", "B38M"], // BOEING 737-8
    ["13845FZ", "B38M"], // BOEING 737-8
    ["138441D", "B38M"], // BOEING 737-8200
    ["13845CP", "B38M"], // BOEING 737-8200
    ["138469A", "B39M"], // BOEING 737-9
    ["138470A", "B39M"], // BOEING 737-9
    ["1384580", "B3XM"], // BOEING 737-10
  ])("types the 737 MAX code %s as %s, not as an NG", (code, typecode) => {
    expect(map.get(code)).toBe(typecode);
  });

  it.each([
    ["1384414", "B738"], // BOEING 737-800
    ["1384529", "B738"], // BOEING 737-89P
    ["1384526", "B739"], // BOEING 737-990
    ["1384517", "B737"], // BOEING 737-7AJ
  ])("keeps the 737 NG code %s as %s", (code, typecode) => {
    expect(map.get(code)).toBe(typecode);
  });

  it.each([
    ["2073303", "T206"], // CESSNA T206H (turbo)
    ["2073357", "T206"], // CESSNA TU206G (turbo)
    ["2073356", "C206"], // CESSNA U206G (normally aspirated)
    ["2073301", "C206"], // CESSNA 206H
    ["2072738", "C82S"], // CESSNA T182T (turbo, fixed gear)
    ["2072735", "C82T"], // CESSNA TR182 (turbo, retractable)
    ["2072734", "C82R"], // CESSNA R182 (retractable)
    ["2072703", "C182"], // CESSNA 182T: the T is the model letter, not a turbo
    ["2072401", "C172"], // CESSNA 172R: the 1996+ Skyhawk, not the 172RG
    ["2072438", "C72R"], // CESSNA 172RG
    ["7104622", "P46T"], // PIPER PA46-500TP Meridian
    ["7104650", "M600"], // PIPER PA-46-600TP
    ["7107573", "M700"], // PIPER PA-46-701TP
    ["7104620", "PA46"], // PIPER PA 46-350P (piston)
    ["7104610", "PA46"], // PIPER PA46R-350T Matrix (piston)
    ["1151603", "BT36"], // BEECH A36TC
    ["7150008", "BT36"], // RAYTHEON B36TC
    ["1151604", "BE36"], // BEECH A36
    ["1390044", "CL30"], // BOMBARDIER BD-100-1A10: the ingest splits 300/350 by serial
    ["1390050", "CL30"], // BOMBARDIER AEROSPACE BD-100-1A10, the same model
    ["4470728", "H500"], // HUGHES 369HS
  ])("maps %s to %s", (code, typecode) => {
    expect(map.get(code)).toBe(typecode);
  });

  // The 2026-12-13 drift triage (backend/README.md, Registry lookup drift).
  // Each pair is a code whose FAA model string names the variant, and a
  // designator DOC 8643 or the FAA characteristics table gives it.
  it.each([
    ["7102817", "P28U"], // PIPER PA-28RT-201T: DOC "PA-28RT-201T Turbo Arrow 4"
    ["7102818", "P28T"], // PIPER PA-28RT-201: unchanged, the non-turbo Arrow 4
    ["7103126", "PAY1"], // PIPER PA-31T1: DOC "PA-31T1-500 Cheyenne 1"
    ["7103127", "PAY2"], // PIPER PA-31T2: unchanged Cheyenne
    ["1152746", "B58T"], // BEECH 58TC: DOC "58TC Baron"
    ["1152909", "BE9T"], // BEECH F90: DOC "90 (F90) King Air"
    ["5870225", "M20P"], // MOONEY M20R: FAA characteristics put the Ovation under M20P
    ["5870220", "M20T"], // MOONEY M20K: FAA characteristics put the Encore under M20T
    ["1385278", "B77L"], // BOEING 777-232LR
    ["3260306", "E35L"], // EMBRAER EMB-135BJ: Legacy 600
    ["3260214", "E45X"], // EMBRAER EMB-145XR
    ["2076603", "C501"], // CESSNA 501: DOC "501 Citation 1SP"
    ["2076605", "C551"], // CESSNA 551: DOC "551 Citation 2SP"
    ["2073460", "C240"], // CESSNA T240: DOC "T240 TTx"
    ["1181420", "B212"], // BELL 212
    ["5460112", "M4"], // MAULE M-4-210C
    ["5460135", "M5"], // MAULE M-5-235C
    ["5460160", "M6"], // MAULE M-6-235
    ["5470414", "M7T"], // MAULE M-7-420AC
    ["21101NN", "CH7A"], // CHAMPION 7ECA: FAA characteristics put the Citabria Aurora 7ECA under CH7A
    ["8850402", "TAYD"], // TAYLORCRAFT DC-65
    ["0141608", "AC6L"], // AERO COMMANDER 680FL
    ["5150000", "COL3"], // LANCAIR LC-40-550FG
    ["5150010", "COL3"], // COLUMBIA AIRCRAFT MFG LC40-550FG
    ["5470210", "M7T"], // MAULE MX-7-420 (ACFTREF engine type 2, turboprop)
    ["138526J", "B77L"], // BOEING 777-2DZLR
    ["1385292", "B77L"], // BOEING 777-2FBLR
  ])("maps the triaged code %s to %s", (code, typecode) => {
    expect(map.get(code)).toBe(typecode);
  });
});
