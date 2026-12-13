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
});
