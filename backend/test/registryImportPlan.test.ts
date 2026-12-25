/**
 * The registry import planner (src/registry/importPlan.ts): one test per
 * rule and sub-rule, caught and uncaught, plus never-write-null,
 * normalisation and the review decisions. Pure, no database.
 */

import { describe, expect, it } from "vitest";
import { ingestTypecode } from "../src/ingest/faa.js";
import { loadTypecodeMap } from "../src/ingest/typecodeMap.js";
import { checkBrake, inPointsPart } from "../src/registry/importApply.js";
import {
  type CaughtInfo,
  type DriftCoverage,
  type EntryDates,
  type FaaPlane,
  type ImportPlan,
  type OurEntry,
  type TarPlane,
  isUsCivilHex,
  normType,
  planImport,
  regKey,
} from "../src/registry/importPlan.js";
import { type ReviewDecision, parseReviewDecisions } from "../src/registry/reviewDecisions.js";

const NOW = new Date("2026-12-13T12:00:00Z");
const US = "a00001";
const US2 = "a00002";
const HMO = "c013c3";
const N901DM = "ac733a";
const CAUGHT: CaughtInfo = { catches: 3, devices: 2 };

const our = (o: Partial<OurEntry> & { icao24: string }): OurEntry => ({
  registration: null,
  serial: null,
  manufacturerRaw: null,
  modelRaw: null,
  typecode: null,
  source: "faa",
  ...o,
});
const faaRow = (o: Partial<FaaPlane> & { icao24: string }): FaaPlane => ({
  registration: null,
  serial: null,
  code: "1234567",
  manufacturerRaw: null,
  modelRaw: null,
  typecode: null,
  ...o,
});
const tarRow = (o: Partial<TarPlane> & { icao24: string }): TarPlane => ({
  registration: null,
  typecode: null,
  military: false,
  ...o,
});

function plan(o: {
  registry?: OurEntry[];
  faa?: FaaPlane[];
  tar?: TarPlane[];
  caught?: string[];
  decisions?: Map<string, ReviewDecision>;
  covered?: DriftCoverage;
  dates?: Map<string, EntryDates>;
  rarity?: Map<string, string | null>;
  notable?: Set<string>;
}): ImportPlan {
  const byHex = <T extends { icao24: string }>(rows: T[] = []) =>
    new Map(rows.map((r) => [r.icao24, r]));
  return planImport({
    registry: byHex(o.registry),
    faa: byHex(o.faa),
    tar: byHex(o.tar),
    caught: new Map((o.caught ?? []).map((h) => [h, CAUGHT])),
    decisions: o.decisions,
    driftCovered: o.covered,
    entryDates: o.dates,
    rarity: o.rarity,
    notable: o.notable,
    now: NOW,
  });
}

/** A Meridian on file the way the old lookup stored it. */
const meridianOurs = our({
  icao24: N901DM,
  registration: "N901DM",
  manufacturerRaw: "PIPER",
  modelRaw: "PA46-500TP",
  typecode: "PA46",
});
const meridianFaa = faaRow({
  icao24: N901DM,
  registration: "N901DM",
  serial: "4697051",
  code: "7104622",
  manufacturerRaw: "PIPER",
  modelRaw: "PA46-500TP",
  typecode: "P46T",
});

describe("normalisation", () => {
  it("compares typecodes trimmed and uppercased, registrations and serials on letters and digits", () => {
    expect(normType(" b738 ")).toBe("B738");
    expect(normType("  ")).toBeNull();
    expect(regKey("c-fhmo")).toBe("CFHMO");
    expect(regKey("46-97 051")).toBe("4697051");
    expect(regKey(" - ")).toBeNull();
  });

  it("writes nothing when the only difference is case, spaces or punctuation", () => {
    const p = plan({
      registry: [
        our({ icao24: HMO, registration: "C-FHMO", typecode: "BCS3", source: "mictronics" }),
      ],
      tar: [tarRow({ icao24: HMO, registration: "CFHMO", typecode: " bcs3 " })],
    });
    expect(p.actions).toEqual([]);
    expect(p.review).toEqual([]);
  });

  it("treats a serial that differs only in punctuation as the same aircraft", () => {
    const p = plan({
      registry: [{ ...meridianOurs, serial: "46-97051" }],
      faa: [meridianFaa],
    });
    expect(p.actions).toHaveLength(1);
    expect(p.actions[0]).toMatchObject({ kind: "correction", rules: ["3a"], op: "update" });
  });

  it("knows the US civil block from the US military one", () => {
    expect(isUsCivilHex("a00001")).toBe(true);
    expect(isUsCivilHex("adf7c7")).toBe(true);
    expect(isUsCivilHex("ae0123")).toBe(false);
    expect(isUsCivilHex("c013c3")).toBe(false);
  });
});

describe("rule 1: a plane not in the registry is inserted", () => {
  it("from the FAA file, with tar1090's type when the FAA model code is unmapped", () => {
    const p = plan({
      faa: [
        faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "X", typecode: null }),
      ],
      tar: [tarRow({ icao24: US, registration: "N1", typecode: "C172" })],
    });
    expect(p.actions).toEqual([
      expect.objectContaining({
        icao24: US,
        kind: "insert",
        rules: ["1-faa"],
        fields: expect.objectContaining({
          registration: "N1",
          serial: "S1",
          typecode: "C172",
          source: "faa",
        }),
      }),
    ]);
  });

  it("from tar1090-db for a plane not in the FAA file", () => {
    const p = plan({ tar: [tarRow({ icao24: HMO, registration: "C-FHMO", typecode: "BCS3" })] });
    expect(p.actions[0]).toMatchObject({
      kind: "insert",
      rules: ["1-tar1090"],
      fields: { registration: "C-FHMO", typecode: "BCS3", source: "tar1090" },
    });
  });

  it("marks a caught hex that was missing, so its catches are re-scored", () => {
    const p = plan({ tar: [tarRow({ icao24: HMO, typecode: "BCS3" })], caught: [HMO] });
    expect(p.actions[0]).toMatchObject({ kind: "insert", caught: true, typeChanged: true });
  });
});

describe("rule 2: a missing type or registration is filled", () => {
  it("fills a US plane's type and registration from the FAA file (caught or not)", () => {
    for (const caught of [[], [US]]) {
      const p = plan({
        registry: [our({ icao24: US, serial: "S1", modelRaw: "M" })],
        faa: [
          faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "M", typecode: "C172" }),
        ],
        caught,
      });
      expect(p.actions[0]).toMatchObject({
        kind: "fill",
        fields: { registration: "N1", typecode: "C172" },
        typeChanged: true,
      });
      expect(p.actions[0].rules.sort()).toEqual(["2-registration", "2-type"]);
    }
  });

  it("fills another country's plane from tar1090-db", () => {
    const p = plan({
      registry: [our({ icao24: HMO, source: "mictronics" })],
      tar: [tarRow({ icao24: HMO, registration: "C-FHMO", typecode: "BCS3" })],
      caught: [HMO],
    });
    expect(p.actions[0]).toMatchObject({
      kind: "fill",
      caught: true,
      fields: { registration: "C-FHMO", typecode: "BCS3" },
    });
    expect(p.review).toEqual([]);
  });
});

describe("rule 3: US planes", () => {
  it("3a: same serial, different type: a correction, caught or not", () => {
    for (const caught of [[], [N901DM]]) {
      const p = plan({
        registry: [{ ...meridianOurs, serial: "4697051" }],
        faa: [meridianFaa],
        caught,
      });
      expect(p.actions).toEqual([
        expect.objectContaining({
          kind: "correction",
          op: "update",
          rules: ["3a"],
          fields: { typecode: "P46T", source: "faa" },
          typeChanged: true,
          caught: caught.length > 0,
        }),
      ]);
      expect(p.review).toEqual([]);
    }
  });

  it("3b: a different serial is a change dated now, with the FAA values", () => {
    for (const caught of [[], [US]]) {
      const p = plan({
        registry: [
          our({ icao24: US, registration: "N1", serial: "OLD", modelRaw: "A", typecode: "C172" }),
        ],
        faa: [
          faaRow({ icao24: US, registration: "N1", serial: "NEW", modelRaw: "B", typecode: null }),
        ],
        tar: [tarRow({ icao24: US, registration: "N1", typecode: "SR22" })],
        caught,
      });
      expect(p.actions).toEqual([
        expect.objectContaining({
          kind: "change",
          op: "change",
          rules: ["3b"],
          at: NOW,
          fields: expect.objectContaining({
            serial: "NEW",
            modelRaw: "B",
            typecode: "SR22",
            source: "faa",
          }),
        }),
      ]);
      expect(p.review).toEqual([]);
    }
  });

  it("3c: no serial yet and the same FAA model: stores the serial and corrects the type (N901DM)", () => {
    for (const caught of [[], [N901DM]]) {
      const p = plan({ registry: [meridianOurs], faa: [meridianFaa], caught });
      expect(p.actions).toEqual([
        expect.objectContaining({
          kind: "correction",
          fields: { serial: "4697051", typecode: "P46T", source: "faa" },
        }),
      ]);
      expect(p.actions[0].rules.sort()).toEqual(["3c-model", "3c-serial"]);
      expect(p.review).toEqual([]);
    }
  });

  it("3c: the N901DM model code maps to P46T under the fixed lookup", () => {
    const map = loadTypecodeMap();
    expect(ingestTypecode("7104622", map, "PA46-500TP", "4697051")).toBe("P46T");
    expect(ingestTypecode("13844FZ", map, "737-8", "43709")).toBe("B38M");
  });

  it("3c: a 737 MAX 8 stored as B738 with the same FAA model is corrected to B38M", () => {
    const p = plan({
      registry: [
        our({
          icao24: "a01820",
          registration: "N105JS",
          manufacturerRaw: "BOEING",
          modelRaw: "737-8",
          typecode: "B738",
        }),
      ],
      faa: [
        faaRow({
          icao24: "a01820",
          registration: "N105JS",
          serial: "43709",
          code: "13844FZ",
          manufacturerRaw: "BOEING",
          modelRaw: "737-8",
          typecode: "B38M",
        }),
      ],
      caught: ["a01820"],
    });
    expect(p.actions[0]).toMatchObject({
      kind: "correction",
      fields: { typecode: "B38M" },
      caught: true,
    });
  });

  it("3c: FAA model differs and the plane is not caught: the FAA values are taken", () => {
    const p = plan({
      registry: [our({ icao24: US, registration: "N1", modelRaw: "OLD MODEL", typecode: "PA28" })],
      faa: [
        faaRow({
          icao24: US,
          registration: "N1",
          serial: "S1",
          modelRaw: "NEW MODEL",
          typecode: "C172",
        }),
      ],
    });
    expect(p.actions[0]).toMatchObject({
      kind: "correction",
      fields: { serial: "S1", modelRaw: "NEW MODEL", typecode: "C172", source: "faa" },
    });
    expect(p.actions[0].rules).toContain("3c-other");
    expect(p.review).toEqual([]);
  });

  it("3c: FAA model differs and the plane is caught: a review line, only undisputed fields written", () => {
    const p = plan({
      registry: [our({ icao24: US, registration: null, modelRaw: "OLD MODEL", typecode: "PA28" })],
      faa: [
        faaRow({
          icao24: US,
          registration: "N1",
          serial: "S1",
          modelRaw: "NEW MODEL",
          typecode: "C172",
        }),
      ],
      caught: [US],
    });
    // The registration was missing: filled. Serial, names and type are in dispute: untouched.
    expect(p.actions).toEqual([
      expect.objectContaining({ kind: "fill", fields: { registration: "N1" } }),
    ]);
    expect(p.review).toEqual([
      expect.objectContaining({
        icao24: US,
        rule: "3c",
        ours: { registration: "N1", typecode: "PA28" },
        theirs: { source: "faa", registration: "N1", typecode: "C172" },
      }),
    ]);
    expect(p.counts["3c-review"]).toBe(1);
  });

  it("3c: a caught row from another source (no FAA names) with a different type goes to review", () => {
    const p = plan({
      registry: [our({ icao24: US, registration: "N1", typecode: "PA28", source: "mictronics" })],
      faa: [
        faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "M", typecode: "C172" }),
      ],
      caught: [US],
    });
    expect(p.actions).toEqual([]);
    expect(p.review[0]).toMatchObject({ rule: "3c" });
  });

  it("3c: caught, names differ but the type agrees: identity unproven, nothing stored", () => {
    const p = plan({
      registry: [our({ icao24: US, modelRaw: "OLD", typecode: "C172" })],
      faa: [
        faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "NEW", typecode: "C172" }),
      ],
      caught: [US],
    });
    // Only the missing registration; no serial, no names.
    expect(p.actions).toHaveLength(1);
    expect(p.actions[0].fields).toEqual({ registration: "N1" });
    expect(p.review).toEqual([]);
    expect(p.counts["3c-unproven"]).toBe(1);
  });

  it("3c: caught, names differ, FAA code unmapped: identity unproven, nothing stored", () => {
    const p = plan({
      registry: [our({ icao24: US, registration: "N1", modelRaw: "OLD", typecode: "C172" })],
      faa: [
        faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "NEW", typecode: null }),
      ],
      caught: [US],
    });
    expect(p.actions).toEqual([]);
    expect(p.review).toEqual([]);
    expect(p.counts["3c-unproven"]).toBe(1);
  });

  it("3c: caught, no names stored: unproven too (a typeless plane still gets its type)", () => {
    const p = plan({
      registry: [our({ icao24: US, registration: "N1" })],
      faa: [
        faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "NEW", typecode: "C172" }),
      ],
      caught: [US],
    });
    expect(p.actions[0].fields).toEqual({ typecode: "C172" });
    expect(p.counts["3c-unproven"]).toBe(1);
  });

  it("3c: after an unproven run, a later map change is a review line, never a 3a correction", () => {
    const ours = our({ icao24: US, registration: "N1", modelRaw: "OLD", typecode: "C172" });
    const faa = faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "NEW" });
    // Run 1: the code is unmapped. Nothing stored (the serial included).
    const first = plan({ registry: [ours], faa: [{ ...faa, typecode: null }], caught: [US] });
    expect(first.actions).toEqual([]);
    // Run 2: the map now gives the code a different type.
    const second = plan({ registry: [ours], faa: [{ ...faa, typecode: "C182" }], caught: [US] });
    expect(second.actions).toEqual([]);
    expect(second.counts["3a"]).toBeUndefined();
    expect(second.review).toEqual([expect.objectContaining({ rule: "3c", icao24: US })]);
  });

  it("3c: uncaught, names differ: serial and names are stored (nothing to protect)", () => {
    const p = plan({
      registry: [our({ icao24: US, registration: "N1", modelRaw: "OLD", typecode: "C172" })],
      faa: [
        faaRow({ icao24: US, registration: "N1", serial: "S1", modelRaw: "NEW", typecode: "C172" }),
      ],
    });
    expect(p.actions[0]).toMatchObject({
      kind: "correction",
      typeChanged: false,
      fields: { serial: "S1", modelRaw: "NEW" },
    });
  });

  it("3c-model: a type difference that only the serial rule makes goes to review", () => {
    // Same names, no stored serial; the code alone gives ours (CL30), the
    // serial rule gives CL35. Equal names do not prove the airframe here.
    const names = { manufacturerRaw: "BOMBARDIER INC", modelRaw: "BD-100-1A10" };
    const faa = faaRow({
      icao24: US,
      registration: "N1",
      serial: "20600",
      ...names,
      typecode: "CL35",
      typecodeWithoutSerial: "CL30",
    });
    const caught = plan({
      registry: [our({ icao24: US, registration: "N1", ...names, typecode: "CL30" })],
      faa: [faa],
      caught: [US],
    });
    expect(caught.actions).toEqual([]);
    expect(caught.review).toEqual([
      expect.objectContaining({
        rule: "3c",
        theirs: expect.objectContaining({ typecode: "CL35" }),
      }),
    ]);
    expect(caught.review[0].why).toMatch(/serial rule/);
    expect(caught.counts["3c-serial-rule"]).toBe(1);
    // A model-code difference not explained by the serial is still corrected.
    const other = plan({
      registry: [our({ icao24: US, registration: "N1", ...names, typecode: "C172" })],
      faa: [faa],
      caught: [US],
    });
    expect(other.actions[0]).toMatchObject({
      kind: "correction",
      rules: expect.arrayContaining(["3c-model"]),
    });
    // Uncaught: corrected, nothing to protect.
    const uncaught = plan({
      registry: [our({ icao24: US, registration: "N1", ...names, typecode: "CL30" })],
      faa: [faa],
    });
    expect(uncaught.actions[0].fields.typecode).toBe("CL35");
  });

  it("an FAA hex on more than one row is ambiguous: nothing planned, counted", () => {
    const p = planImport({
      registry: new Map([[US, our({ icao24: US, typecode: "C172" })]]),
      faa: new Map(),
      tar: new Map([[US, tarRow({ icao24: US, typecode: "B738" })]]),
      caught: new Map([[US, CAUGHT]]),
      faaAmbiguous: new Set([US, US2]),
      now: NOW,
    });
    expect(p.actions).toEqual([]);
    expect(p.review).toEqual([]);
    expect(p.counts["faa-duplicate"]).toBe(2);
  });

  it("3d: an unmapped FAA model code keeps our type (and fills from tar1090 when we have none)", () => {
    const kept = plan({
      registry: [our({ icao24: US, serial: "S1", typecode: "GLID" })],
      faa: [faaRow({ icao24: US, serial: "S1", typecode: null })],
      tar: [tarRow({ icao24: US, typecode: "ASK2" })],
      caught: [US],
    });
    expect(kept.actions).toEqual([]);
    expect(kept.counts["3d"]).toBe(1);
    const filled = plan({
      registry: [our({ icao24: US, serial: "S1" })],
      faa: [faaRow({ icao24: US, serial: "S1", typecode: null })],
      tar: [tarRow({ icao24: US, typecode: "ASK2" })],
    });
    expect(filled.actions[0]).toMatchObject({ kind: "fill", fields: { typecode: "ASK2" } });
  });

  it("3e: a US plane that has left the FAA file is left alone, whatever tar1090 says", () => {
    for (const caught of [[], [US]]) {
      const p = plan({
        registry: [our({ icao24: US, registration: "N1", typecode: "C172" })],
        tar: [tarRow({ icao24: US, registration: "N999", typecode: "B738" })],
        caught,
      });
      expect(p.actions).toEqual([]);
      expect(p.review).toEqual([]);
      expect(p.counts["3e"]).toBe(1);
    }
  });

  it("3e does not cover US military hexes: they follow the tar1090 rules", () => {
    const p = plan({
      registry: [
        our({ icao24: "ae1234", registration: "62-4129", typecode: "C135", source: "mictronics" }),
      ],
      tar: [
        tarRow({ icao24: "ae1234", registration: "62-4129", typecode: "R135", military: true }),
      ],
      caught: ["ae1234"],
    });
    expect(p.review[0]).toMatchObject({ rule: "4b", military: true });
  });

  it("3f: tar1090 disagrees with the FAA type: FAA kept, no review when not caught", () => {
    const p = plan({
      registry: [our({ icao24: US, serial: "S1", typecode: "C172" })],
      faa: [faaRow({ icao24: US, serial: "S1", typecode: "C172" })],
      tar: [tarRow({ icao24: US, typecode: "C72R" })],
    });
    expect(p.actions).toEqual([]);
    expect(p.review).toEqual([]);
    expect(p.counts["3f"]).toBe(1);
  });

  it("3f: caught and not covered by the drift files: a review line on the FAA type", () => {
    const p = plan({
      registry: [our({ icao24: US, serial: "S1", typecode: "C182" })],
      faa: [faaRow({ icao24: US, serial: "S1", code: "2072701", typecode: "C182" })],
      tar: [tarRow({ icao24: US, typecode: "C82S" })],
      caught: [US],
    });
    expect(p.review).toEqual([
      expect.objectContaining({
        rule: "3f",
        ours: { registration: null, typecode: "C182" },
        theirs: { source: "tar1090", registration: null, typecode: "C82S" },
      }),
    ]);
  });

  it("3f: caught but covered by the drift files at model-code level: quiet", () => {
    const covered: DriftCoverage = (code, ours, theirs) =>
      code === "2072701" && ours === "C182" && theirs === "C82S";
    const p = plan({
      registry: [our({ icao24: US, serial: "S1", typecode: "C182" })],
      faa: [faaRow({ icao24: US, serial: "S1", code: "2072701", typecode: "C182" })],
      tar: [tarRow({ icao24: US, typecode: "C82S" })],
      caught: [US],
      covered,
    });
    expect(p.review).toEqual([]);
    expect(p.counts["3f-covered"]).toBe(1);
  });

  it("3f with a correction: the FAA type is written and the line shows it as ours", () => {
    const p = plan({
      registry: [{ ...meridianOurs, serial: "4697051" }],
      faa: [meridianFaa],
      tar: [tarRow({ icao24: N901DM, registration: "N901DM", typecode: "PA46" })],
      caught: [N901DM],
    });
    expect(p.actions[0]).toMatchObject({ kind: "correction", fields: { typecode: "P46T" } });
    expect(p.review[0]).toMatchObject({ rule: "3f", ours: { typecode: "P46T" } });
  });
});

describe("rule 4: other planes, from tar1090-db", () => {
  it("4a: a new registration is a change dated now; not caught, no review line", () => {
    const p = plan({
      registry: [
        our({ icao24: "400001", registration: "G-ABCD", typecode: "C172", source: "mictronics" }),
      ],
      tar: [tarRow({ icao24: "400001", registration: "G-WXYZ", typecode: "PA28" })],
    });
    expect(p.actions[0]).toMatchObject({
      kind: "change",
      rules: ["4a"],
      at: NOW,
      fields: { registration: "G-WXYZ", typecode: "PA28", source: "tar1090" },
    });
    expect(p.review).toEqual([]);
  });

  it("4a: caught, the change is applied and listed as information", () => {
    const p = plan({
      registry: [
        our({ icao24: "400001", registration: "G-ABCD", typecode: "C172", source: "mictronics" }),
      ],
      tar: [tarRow({ icao24: "400001", registration: "G-WXYZ", typecode: "PA28" })],
      caught: ["400001"],
    });
    expect(p.actions[0]).toMatchObject({ kind: "change", caught: true });
    expect(p.review[0]).toMatchObject({ rule: "4a", info: true, changedAt: NOW });
  });

  it("4b: same registration, different type, not caught: a correction", () => {
    const p = plan({
      registry: [
        our({ icao24: HMO, registration: "C-FHMO", typecode: "B06", source: "mictronics" }),
      ],
      tar: [tarRow({ icao24: HMO, registration: "C-FHMO", typecode: "BCS3" })],
    });
    expect(p.actions[0]).toMatchObject({
      kind: "correction",
      rules: ["4b"],
      fields: { typecode: "BCS3", source: "tar1090" },
    });
  });

  it("4b: C-FHMO caught: a review line, nothing written", () => {
    const p = plan({
      registry: [
        our({ icao24: HMO, registration: "C-FHMO", typecode: "B06", source: "mictronics" }),
      ],
      tar: [tarRow({ icao24: HMO, registration: "C-FHMO", typecode: "BCS3" })],
      caught: [HMO],
    });
    expect(p.actions).toEqual([]);
    expect(p.review).toEqual([
      expect.objectContaining({
        icao24: HMO,
        rule: "4b",
        info: false,
        ours: { registration: "C-FHMO", typecode: "B06" },
        theirs: { source: "tar1090", registration: "C-FHMO", typecode: "BCS3" },
      }),
    ]);
  });
});

describe("never writes null over a value", () => {
  it("a blank source field leaves ours alone, for every rule that updates in place", () => {
    const p = plan({
      registry: [
        our({
          icao24: US,
          registration: "N1",
          serial: "S1",
          manufacturerRaw: "A",
          modelRaw: "B",
          typecode: "C172",
        }),
        our({
          icao24: US2,
          registration: "N2",
          modelRaw: "B",
          typecode: "C172",
          source: "mictronics",
        }),
        our({ icao24: HMO, registration: "C-FHMO", typecode: "B06", source: "mictronics" }),
      ],
      faa: [
        faaRow({ icao24: US, serial: "S1" }),
        faaRow({ icao24: US2, serial: "S2", modelRaw: "B" }),
      ],
      tar: [tarRow({ icao24: HMO, registration: "C-FHMO" }), tarRow({ icao24: US2 })],
      caught: [US, US2, HMO],
    });
    for (const a of p.actions) {
      expect(a.op).toBe("update");
      for (const v of Object.values(a.fields)) expect(v).not.toBeNull();
    }
    expect(p.actions.map((a) => a.icao24)).toEqual([US2]); // only the serial
    expect(p.actions[0].fields).toEqual({ serial: "S2" });
  });
});

describe("rule 5: review decisions", () => {
  const hmoLine = {
    ours: { registration: "C-FHMO", typecode: "B06" },
    theirs: { source: "tar1090", registration: "C-FHMO", typecode: "BCS3" },
    reason: "Caught as ACA573",
    by: "test",
    at: "2026-12-14",
  };
  const decide = (extra: Record<string, unknown>) =>
    parseReviewDecisions(JSON.stringify({ _comment: "x", [HMO]: { ...hmoLine, ...extra } }));
  const hmoOurs = our({
    icao24: HMO,
    registration: "C-FHMO",
    typecode: "B06",
    source: "mictronics",
  });
  const hmoTar = tarRow({ icao24: HMO, registration: "C-FHMO", typecode: "BCS3" });

  it("keep_ours: nothing written, no line, the decision is quiet", () => {
    const p = plan({
      registry: [hmoOurs],
      tar: [hmoTar],
      caught: [HMO],
      decisions: decide({ answer: "keep_ours" }),
    });
    expect(p.actions).toEqual([]);
    expect(p.review).toEqual([]);
    expect(p.decisions).toEqual([expect.objectContaining({ state: "quiet" })]);
  });

  it("take_theirs: applied as a correction, logged as a decision", () => {
    const p = plan({
      registry: [hmoOurs],
      tar: [hmoTar],
      caught: [HMO],
      decisions: decide({ answer: "take_theirs" }),
    });
    expect(p.actions).toEqual([
      expect.objectContaining({
        kind: "decision",
        op: "update",
        caught: true,
        fields: { typecode: "BCS3", source: "tar1090" },
        typeChanged: true,
      }),
    ]);
    expect(p.decisions[0].state).toBe("applied");
    // Once applied, the next run is quiet.
    const again = plan({
      registry: [{ ...hmoOurs, typecode: "BCS3" }],
      tar: [hmoTar],
      caught: [HMO],
      decisions: decide({ answer: "take_theirs" }),
    });
    expect(again.actions).toEqual([]);
    expect(again.review).toEqual([]);
    expect(again.decisions[0].state).toBe("quiet");
  });

  it("take_theirs_as_change: a change at changeDate; quiet once applied", () => {
    const decisions = decide({
      answer: "take_theirs_as_change",
      changeDate: "2026-05-01T00:00:00Z",
    });
    const p = plan({ registry: [hmoOurs], tar: [hmoTar], caught: [HMO], decisions });
    expect(p.actions).toEqual([
      expect.objectContaining({
        kind: "decision",
        op: "change",
        at: new Date("2026-05-01T00:00:00Z"),
        fields: { registration: "C-FHMO", typecode: "BCS3", source: "tar1090" },
      }),
    ]);
    const after = plan({
      registry: [{ ...hmoOurs, typecode: "BCS3", source: "tar1090" }],
      tar: [hmoTar],
      caught: [HMO],
      decisions,
      dates: new Map([
        [
          HMO,
          {
            validFrom: new Date("2026-05-01T00:00:00Z"),
            previous: { registration: "C-FHMO", typecode: "B06" },
          },
        ],
      ]),
    });
    expect(after.actions).toEqual([]);
    expect(after.decisions[0].state).toBe("quiet");
  });

  it("take_theirs_as_change on a change already dated by the import: back-dates it", () => {
    const decisions = parseReviewDecisions(
      JSON.stringify({
        "400001": {
          ours: { registration: "G-ABCD", typecode: "C172" },
          theirs: { source: "tar1090", registration: "G-WXYZ", typecode: "PA28" },
          answer: "take_theirs_as_change",
          changeDate: "2026-10-01T00:00:00Z",
          reason: "Re-registered in October",
          by: "test",
          at: "2026-12-14",
        },
      }),
    );
    const p = plan({
      registry: [
        our({ icao24: "400001", registration: "G-WXYZ", typecode: "PA28", source: "tar1090" }),
      ],
      tar: [tarRow({ icao24: "400001", registration: "G-WXYZ", typecode: "PA28" })],
      caught: ["400001"],
      decisions,
      dates: new Map([
        ["400001", { validFrom: NOW, previous: { registration: "G-ABCD", typecode: "C172" } }],
      ]),
    });
    expect(p.actions).toEqual([
      expect.objectContaining({ op: "backdate", at: new Date("2026-10-01T00:00:00Z") }),
    ]);
  });

  it("a stale decision brings its line back", () => {
    // tar1090 now says something else: the keep_ours was made on BCS3.
    const p = plan({
      registry: [hmoOurs],
      tar: [{ ...hmoTar, typecode: "BCS1" }],
      caught: [HMO],
      decisions: decide({ answer: "keep_ours" }),
    });
    expect(p.decisions[0].state).toBe("stale");
    expect(p.review).toEqual([
      expect.objectContaining({
        rule: "4b",
        staleDecision: expect.objectContaining({ answer: "keep_ours" }),
      }),
    ]);
  });

  it("a stale decision with no disagreement left is reported as obsolete", () => {
    const p = plan({
      registry: [{ ...hmoOurs, typecode: "BCS1" }],
      tar: [{ ...hmoTar, typecode: "BCS1" }],
      caught: [HMO],
      decisions: decide({ answer: "keep_ours" }),
    });
    expect(p.review).toEqual([]);
    expect(p.decisions[0].state).toBe("obsolete");
  });

  it("a US decision answered from tar1090 goes stale when the FAA type changes", () => {
    const decisions = parseReviewDecisions(
      JSON.stringify({
        [US]: {
          ours: { registration: null, typecode: "C182" },
          theirs: { source: "tar1090", registration: null, typecode: "C82S" },
          answer: "keep_ours",
          reason: "182S is normally aspirated",
          by: "test",
          at: "2026-12-14",
        },
      }),
    );
    const base = {
      registry: [our({ icao24: US, serial: "S1", typecode: "C182" })],
      tar: [tarRow({ icao24: US, typecode: "C82S" })],
      caught: [US],
      decisions,
    };
    const quiet = plan({ ...base, faa: [faaRow({ icao24: US, serial: "S1", typecode: "C182" })] });
    expect(quiet.review).toEqual([]);
    const moved = plan({ ...base, faa: [faaRow({ icao24: US, serial: "S1", typecode: "C82T" })] });
    expect(moved.decisions[0].state).toBe("stale");
    expect(moved.actions[0]).toMatchObject({ fields: { typecode: "C82T" } });
  });

  it("a change dated in the future is not applied", () => {
    const p = plan({
      registry: [hmoOurs],
      tar: [hmoTar],
      caught: [HMO],
      decisions: decide({ answer: "take_theirs_as_change", changeDate: "2027-06-01T00:00:00Z" }),
    });
    expect(p.actions).toEqual([]);
    expect(p.decisions[0]).toMatchObject({ state: "stale", why: expect.stringMatching(/future/) });
    expect(p.review[0]).toMatchObject({ rule: "4b" });
  });

  it("a decision in force still yields to a new FAA serial: the change wins, the decision is stale", () => {
    const line = {
      ours: { registration: "N1", typecode: "C172" },
      theirs: { source: "faa", registration: "N1", typecode: "C182" },
      answer: "keep_ours",
      reason: "checked",
      by: "test",
      at: "2026-12-14",
    };
    const decisions = parseReviewDecisions(JSON.stringify({ [US]: line }));
    const ours = our({ icao24: US, registration: "N1", serial: "OLD1", typecode: "C172" });
    // The decision alone: quiet, nothing written.
    const quiet = plan({
      registry: [ours],
      faa: [faaRow({ icao24: US, registration: "N1", serial: "OLD1", typecode: "C182" })],
      caught: [US],
      decisions,
    });
    expect(quiet.actions).toEqual([]);
    expect(quiet.decisions[0].state).toBe("quiet");
    // A new serial: another airframe, a 3b change.
    const p = plan({
      registry: [ours],
      faa: [faaRow({ icao24: US, registration: "N1", serial: "NEW2", typecode: "C182" })],
      caught: [US],
      decisions,
    });
    expect(p.actions).toEqual([
      expect.objectContaining({ kind: "change", rules: ["3b"], icao24: US }),
    ]);
    expect(p.decisions).toEqual([expect.objectContaining({ state: "stale" })]);
    expect(p.decisions[0].why).toMatch(/different serial/);
  });

  it("a changeDate without Z or an offset is refused with a clear message", () => {
    const change = { ...hmoLine, answer: "take_theirs_as_change" };
    for (const bad of ["2026-05-01", "2026-05-01T00:00:00", "May 1 2026"]) {
      expect(() =>
        parseReviewDecisions(JSON.stringify({ [HMO]: { ...change, changeDate: bad } })),
      ).toThrow(/Z or an offset/);
    }
    for (const ok of ["2026-05-01T00:00:00Z", "2026-05-01T08:00:00+08:00", "2026-05-01T00:00Z"]) {
      const d = parseReviewDecisions(JSON.stringify({ [HMO]: { ...change, changeDate: ok } }));
      expect(d.get(HMO)?.changeDate?.toISOString()).toBe("2026-05-01T00:00:00.000Z");
    }
  });

  describe("unattended answers (by claude-auto)", () => {
    const RARITY = new Map<string, string | null>([
      ["B06", "common"],
      ["BCS3", "uncommon"],
      ["B738", "common"],
      ["B38M", "common"],
    ]);
    const auto = { by: "claude-auto" };

    it("a tier-crossing answer is held: nothing written, the line stays", () => {
      const p = plan({
        registry: [hmoOurs],
        tar: [hmoTar],
        caught: [HMO],
        decisions: decide({ answer: "take_theirs", ...auto }),
        rarity: RARITY,
      });
      expect(p.actions).toHaveLength(0);
      expect(p.review).toEqual([expect.objectContaining({ icao24: HMO, owner: "tier" })]);
      expect(p.decisions).toEqual([
        expect.objectContaining({
          state: "held",
          why: expect.stringMatching(/another tier/),
        }),
      ]);
    });

    it("the same answer by a person applies", () => {
      const p = plan({
        registry: [hmoOurs],
        tar: [hmoTar],
        caught: [HMO],
        decisions: decide({ answer: "take_theirs" }),
        rarity: RARITY,
      });
      expect(p.decisions[0].state).toBe("applied");
    });

    it("a type the tier table does not know is held", () => {
      const p = plan({
        registry: [hmoOurs],
        tar: [hmoTar],
        caught: [HMO],
        decisions: decide({ answer: "take_theirs", ...auto }),
        rarity: new Map([["B06", "common"]]),
      });
      expect(p.decisions[0]).toMatchObject({
        state: "held",
        why: expect.stringMatching(/no tier/),
      });
    });

    it("keep_ours is not held for a tier, but is held on a military or notable airframe", () => {
      const keep = decide({ answer: "keep_ours", ...auto });
      const quiet = plan({
        registry: [hmoOurs],
        tar: [hmoTar],
        caught: [HMO],
        decisions: keep,
        rarity: RARITY,
      });
      expect(quiet.decisions[0].state).toBe("quiet");
      const mil = plan({
        registry: [hmoOurs],
        tar: [{ ...hmoTar, military: true }],
        caught: [HMO],
        decisions: keep,
        rarity: RARITY,
      });
      expect(mil.decisions[0]).toMatchObject({
        state: "held",
        why: expect.stringMatching(/military/),
      });
      expect(mil.review).toHaveLength(1);
      const notable = plan({
        registry: [hmoOurs],
        tar: [hmoTar],
        caught: [HMO],
        decisions: keep,
        rarity: RARITY,
        notable: new Set([HMO]),
      });
      expect(notable.decisions[0]).toMatchObject({
        state: "held",
        why: expect.stringMatching(/notable/),
      });
    });

    it("a same-tier answer applies and the brake counts it", () => {
      const ours = our({
        icao24: HMO,
        registration: "C-FHMO",
        typecode: "B738",
        source: "mictronics",
      });
      const tar = tarRow({ icao24: HMO, registration: "C-FHMO", typecode: "B38M" });
      const line = {
        ...hmoLine,
        ours: { registration: "C-FHMO", typecode: "B738" },
        theirs: { source: "tar1090", registration: "C-FHMO", typecode: "B38M" },
        answer: "take_theirs",
      };
      const by = (who: string) =>
        plan({
          registry: [ours],
          tar: [tar],
          caught: [HMO],
          decisions: parseReviewDecisions(JSON.stringify({ [HMO]: { ...line, by: who } })),
          rarity: RARITY,
        });
      expect(by("claude-auto").decisions[0].state).toBe("applied");
      expect(checkBrake(by("claude-auto")).caughtPlanes).toBe(1);
      expect(checkBrake(by("noah")).caughtPlanes).toBe(0);
    });
  });

  it("refuses a malformed decisions file", () => {
    expect(() =>
      parseReviewDecisions(JSON.stringify({ [HMO]: { ...hmoLine, answer: "maybe" } })),
    ).toThrow(/answer/);
    expect(() =>
      parseReviewDecisions(
        JSON.stringify({ [HMO]: { ...hmoLine, answer: "take_theirs_as_change" } }),
      ),
    ).toThrow(/changeDate/);
    expect(() =>
      parseReviewDecisions(JSON.stringify({ C013C3: { ...hmoLine, answer: "keep_ours" } })),
    ).toThrow(/lowercase/);
    expect(parseReviewDecisions('{"_comment": "empty"}').size).toBe(0);
  });

  it("refuses a by that is nearly the unattended label", () => {
    const withBy = (by: string) =>
      parseReviewDecisions(JSON.stringify({ [HMO]: { ...hmoLine, answer: "keep_ours", by } }));
    for (const by of ["claude-auto ", "Claude-auto", "claude-auto (unattended)", "claudeauto"]) {
      expect(() => withBy(by)).toThrow(/"by"/);
    }
    for (const by of ["claude-auto", "claude", "noah", "test"]) {
      expect(withBy(by).get(HMO)?.by).toBe(by);
    }
  });
});

describe("the brake", () => {
  const hexes = Array.from({ length: 300 }, (_, i) => (0xa10000 + i).toString(16));

  it("a bad release that fills types on hundreds of caught typeless planes trips it", () => {
    const p = plan({
      registry: hexes.map((h) => our({ icao24: h, registration: `N${h}` })),
      faa: hexes.map((h) => faaRow({ icao24: h, registration: `N${h}`, typecode: "B738" })),
      caught: hexes,
    });
    expect(p.actions).toHaveLength(300);
    expect(p.actions.every((a) => a.kind === "fill" && a.caught && a.typeChanged)).toBe(true);
    const brake = checkBrake(p);
    expect(brake.caughtPlanes).toBe(300);
    expect(brake.tripped).toBe(true);
    expect(brake.reasons[0]).toMatch(/move points on 300 caught planes/);
    expect(p.actions.every(inPointsPart)).toBe(true);
  });

  it("counts caught inserts and changes, not serial fills or uncaught planes or decisions", () => {
    const p = plan({
      registry: [
        our({ icao24: US, registration: "N1", serial: "A", typecode: "C172" }),
        our({
          icao24: US2,
          registration: "N2",
          typecode: "C172",
          manufacturerRaw: "X",
          modelRaw: "Y",
        }),
      ],
      faa: [
        faaRow({ icao24: US, registration: "N1", serial: "B", typecode: "C172" }), // 3b change
        faaRow({
          icao24: US2,
          registration: "N2",
          serial: "S2",
          manufacturerRaw: "X",
          modelRaw: "Y",
          typecode: "C172",
        }), // serial fill
        faaRow({ icao24: "a00003", registration: "N3", typecode: "C172" }), // insert, caught
        faaRow({ icao24: "a00004", registration: "N4", typecode: "C172" }), // insert, uncaught
      ],
      caught: [US, US2, "a00003"],
    });
    expect(checkBrake(p).caughtPlanes).toBe(2);
    const part = new Map(p.actions.map((a) => [a.icao24, inPointsPart(a)]));
    expect(Object.fromEntries(part)).toEqual({
      [US]: true,
      [US2]: false,
      a00003: true,
      a00004: false,
    });
  });
});
