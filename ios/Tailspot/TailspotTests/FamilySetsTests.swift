//
//  FamilySetsTests.swift
//  TailspotTests
//
//  Covers the make/model FAMILY lens added 2026-06-15 (Sets redesign):
//
//   (a) Rarity consistency — every family entry's rarity must match
//       AircraftTypes.json for its typecode (same contract as the type
//       sets in RarityDivergenceTests, so a re-tier can't silently
//       diverge the Family browser).
//   (b) Precise variant matching — a catch fills EXACTLY its variant
//       slot via the typecode path, with no bleed between look-alike
//       variants (A320 vs A320neo, 777-300 vs 777-300ER).
//   (c) Lens + identity invariants the browser/navigation rely on.
//

import Testing
import Foundation
@testable import Tailspot

@Suite("Family sets")
struct FamilySetsTests {

    private func mk(typecode: String?, model: String? = nil) -> Catch {
        Catch(icao24: "test\(typecode ?? model ?? "x")",
              callsign: nil, model: model, manufacturer: nil,
              caughtAt: Date(), observerLat: 0, observerLon: 0,
              slantDistanceMeters: 0, typecode: typecode)
    }

    private func family(_ id: String) -> CardSet {
        CardSets.families.first { $0.id == id }!
    }
    private func entry(_ familyId: String, _ entryId: String) -> CardSetEntry {
        family(familyId).entries.first { $0.id == entryId }!
    }

    // MARK: (a) Rarity consistency

    @Test func everyFamilyEntryRarityMatchesCatalog() {
        for set in CardSets.families {
            for e in set.entries {
                guard let tc = e.representativeTypecode else {
                    #expect(e.matchesUnidentified || !e.exactTypecodes.isEmpty,
                            "Only explicit fallbacks or special designators may omit a catalog typecode (entry '\(e.id)')")
                    continue
                }
                guard let table = AircraftNaming.rarity(forTypecode: tc) else {
                    Issue.record("Family entry '\(e.id)': typecode '\(tc)' missing from AircraftTypes.json")
                    continue
                }
                #expect(e.rarity == table,
                        "Family entry '\(e.id)' (\(tc)): rarity \(e.rarity.rawValue) != catalog \(table.rawValue)")
            }
        }
    }

    // MARK: (b) Precise variant matching

    @Test func typecodeFillsExactVariant_737() {
        let catch738 = mk(typecode: "B738")
        #expect(CardSets.matches(catch: catch738, entry: entry("fam-737", "f737-800")))
        #expect(!CardSets.matches(catch: catch738, entry: entry("fam-737", "f737-700")))
        #expect(!CardSets.matches(catch: catch738, entry: entry("fam-737", "f737-max8")))
    }

    @Test func neoDoesNotBleedIntoClassicSlot() {
        // The whole reason the classic A32x slots are typecode-only.
        let neo = mk(typecode: "A20N", model: "A320neo")
        #expect(CardSets.matches(catch: neo, entry: entry("fam-a320", "fa320neo")))
        #expect(!CardSets.matches(catch: neo, entry: entry("fam-a320", "fa320")),
                "An A320neo must NOT fill the classic A320 slot")
        let classic = mk(typecode: "A320", model: "A320")
        #expect(CardSets.matches(catch: classic, entry: entry("fam-a320", "fa320")))
        #expect(!CardSets.matches(catch: classic, entry: entry("fam-a320", "fa320neo")))
    }

    @Test func eJetE2DoesNotBleedIntoClassicSlot() {
        let e190e2 = mk(typecode: "E290", model: "E190-E2")
        #expect(CardSets.matches(catch: e190e2, entry: entry("fam-ejet", "fe190-e2")))
        #expect(!CardSets.matches(catch: e190e2, entry: entry("fam-ejet", "fe190")))

        let e195e2 = mk(typecode: "E295", model: "E195-E2")
        #expect(CardSets.matches(catch: e195e2, entry: entry("fam-ejet", "fe195-e2")))
        #expect(!CardSets.matches(catch: e195e2, entry: entry("fam-ejet", "fe195")))

        let classic = mk(typecode: "E195", model: "195")
        #expect(CardSets.matches(catch: classic, entry: entry("fam-ejet", "fe195")))
        #expect(!CardSets.matches(catch: classic, entry: entry("fam-ejet", "fe195-e2")))
    }

    @Test(arguments: [
        ("EPIC", "fam-turboprop-singles", "ftp-epic"),
        ("A306", "fam-a300", "fa300"),
        ("C210", "fam-cessna", "fc210"),
        ("H500", "fam-heli", "fh-h500"),
        ("SB91", "fam-vintage", "fv-safir"),
    ])
    func newlyCaughtTypesFillTheirIntendedFamily(typecode: String, familyId: String, entryId: String) {
        #expect(CardSets.matches(catch: mk(typecode: typecode), entry: entry(familyId, entryId)))
    }

    @Test func p2012LivesWithCommutersNotTecnamLightAircraft() {
        let traveller = mk(typecode: "P212")
        #expect(CardSets.matches(catch: traveller, entry: entry("fam-commuter-props", "fcp-p2012")))
        #expect(!CardSets.matches(catch: traveller, entry: entry("fam-sport-classics", "fsc-tecnam")))

        let trainer = mk(typecode: "SIRA")
        #expect(CardSets.matches(catch: trainer, entry: entry("fam-sport-classics", "fsc-tecnam")))
        #expect(!CardSets.matches(catch: trainer, entry: entry("fam-commuter-props", "fcp-p2012")))
    }

    @Test func recentPublicTypecodesStayInTheirNarrowFamilySlots() {
        let flightDesign = entry("fam-sport-classics", "fsc-flight-design-ct")
        #expect(CardSets.matches(catch: mk(typecode: "FDCT"), entry: flightDesign))
        #expect(!CardSets.matches(catch: mk(typecode: "FD2E"), entry: flightDesign))

        let skyleader = entry("fam-sport-classics", "fsc-skyleader600")
        #expect(CardSets.matches(catch: mk(typecode: "J600"), entry: skyleader))
        #expect(!CardSets.matches(catch: mk(typecode: "J400"), entry: skyleader))

        let metro = entry("fam-commuter-props", "fcp-metro")
        #expect(CardSets.matches(catch: mk(typecode: "SW4"), entry: metro))
        #expect(!CardSets.matches(catch: mk(typecode: "SW3"), entry: metro))

        let tampico = entry("fam-sport-classics", "fsc-tampico")
        #expect(CardSets.matches(catch: mk(typecode: "TAMP"), entry: tampico))
        #expect(!CardSets.matches(catch: mk(typecode: "TBM7"), entry: tampico))
    }

    @Test func citationXNameDoesNotBleedIntoXLS() {
        let topCitation = entry("fam-citation", "fc-longitude")
        #expect(CardSets.matches(catch: mk(typecode: "C750"), entry: topCitation))
        #expect(!CardSets.matches(catch: mk(typecode: "C56X"), entry: topCitation),
                "Citation XLS must not fill the Citation X / Longitude slot")
    }

    @Test func unidentifiedCatchHasAnHonestFallbackSet() {
        let unknown = mk(typecode: nil, model: nil)
        let fallback = entry("fam-unidentified", "fu-unidentified")
        #expect(CardSets.matches(catch: unknown, entry: fallback))

        #expect(!CardSets.matches(catch: mk(typecode: "B738"), entry: fallback))
        #expect(!CardSets.matches(catch: mk(typecode: nil, model: "Zorpjet 9000"), entry: fallback),
                "A named-but-unmapped model should be curated, not hidden in the unidentified slot")
    }

    /// ICAO's generic glider designators (unpowered and motor) land in the
    /// Sailplanes set's catch-all slot, by exact code only.
    @Test func genericGliderDesignatorsMatchExactly() {
        let other = entry("fam-sailplanes", "fsc-glider")
        #expect(CardSets.matches(catch: mk(typecode: "GLID", model: "DG 300"), entry: other))
        #expect(CardSets.matches(catch: mk(typecode: "GLIM", model: "DG 300"), entry: other))
        #expect(!CardSets.matches(catch: mk(typecode: "ULAC", model: "DG 300"), entry: other))
        #expect(!CardSets.matches(catch: mk(typecode: nil, model: "Sailplane"), entry: other))
    }

    @Test func genericUltralightDesignatorMatchesExactly() {
        let ultralight = entry("fam-sport-classics", "fsc-ultralight")
        #expect(CardSets.matches(catch: mk(typecode: "ULAC"), entry: ultralight))
        #expect(!CardSets.matches(catch: mk(typecode: "UHEL"), entry: ultralight))
    }

    @Test func sharedT18DesignatorUsesS18ModelIdentity() {
        let s18 = entry("fam-sport-classics", "fsc-s18")
        #expect(CardSets.matches(catch: mk(typecode: "T18", model: "S-18"), entry: s18))
        #expect(!CardSets.matches(catch: mk(typecode: "T18", model: "T-18 Tiger"), entry: s18))
    }

    @Test func douglasFamilyTree() {
        // Any MD-80 variant fills the ONE MD-80 series slot — the old
        // per-variant tokens silently orphaned MD-81/83/87 catches.
        for tc in ["MD81", "MD82", "MD83", "MD87", "MD88"] {
            let mad = mk(typecode: tc, model: "MD-\(tc.dropFirst(2))")
            #expect(CardSets.matches(catch: mad, entry: entry("fam-md", "fmd80")),
                    "\(tc) must fill the MD-80 series slot")
            #expect(!CardSets.matches(catch: mad, entry: entry("fam-md", "fmd90")))
        }
        // The tri-jets live in the Heavies family, not the narrow-body tree.
        let md11 = mk(typecode: "MD11", model: "MD-11")
        #expect(CardSets.matches(catch: md11, entry: entry("fam-md-heavies", "fmd11")))
        #expect(!CardSets.matches(catch: md11, entry: entry("fam-md", "fmd80")),
                "An MD-11 must NOT fill the MD-80 slot")
        let dc10 = mk(typecode: "DC10", model: "DC-10")
        #expect(CardSets.matches(catch: dc10, entry: entry("fam-md-heavies", "fdc10")))
        // A DC-9 fills its slot via typecode or model, and never the MD-80's.
        let dc9 = mk(typecode: "DC95", model: "DC-9-50")
        #expect(CardSets.matches(catch: dc9, entry: entry("fam-md", "fdc9")))
        #expect(!CardSets.matches(catch: dc9, entry: entry("fam-md", "fmd80")))
    }

    @Test func b77wDoesNotBleedInto777_300() {
        let er = mk(typecode: "B77W", model: "777-300ER")
        #expect(CardSets.matches(catch: er, entry: entry("fam-777", "f777-300er")))
        #expect(!CardSets.matches(catch: er, entry: entry("fam-777", "f777-300")),
                "A 777-300ER must NOT fill the 777-300 slot")
    }

    // MARK: (b2) Catalog-wide one-slot invariant

    /// Typecodes that are DELIBERATELY allowed to fill more than one family
    /// slot, keyed by typecode → the exact slot ids it may fill. Keep this
    /// tiny and justify every line: each extra slot is progress the user
    /// earns twice from one catch.
    private static let intendedMultiSlot: [String: Set<String>] = [:]

    /// Every typecode in the bundled catalog (AircraftTypes.json) fills AT
    /// MOST ONE slot across ALL families, unless `intendedMultiSlot` says
    /// otherwise. A substring token like "206", "at-6" or "a220" happily
    /// matches a different airframe's canonical name, and that bleed is
    /// silent: one catch quietly fills two slots, so a family can read
    /// "complete" before the user has caught every variant (and the derived
    /// Set Collector / Set Master trophies follow it). This simulates a
    /// typecode-only catch of every catalog aircraft against every slot.
    @Test func everyCatalogTypecodeFillsAtMostOneSlot() {
        let slots = CardSets.families.flatMap { set in set.entries.map { (set.id, $0) } }
        var offenders: [String] = []
        for tc in AircraftNaming.table.keys.sorted() {
            let key = CardSets.matchKey(for: mk(typecode: tc))
            let hits = slots.filter { CardSets.matches(key: key, entry: $0.1) }
            guard hits.count > 1 else { continue }
            let hitIds = Set(hits.map(\.1.id))
            if let allowed = Self.intendedMultiSlot[tc], hitIds.isSubset(of: allowed) { continue }
            offenders.append("\(tc) → " + hits.map { "\($0.0)/\($0.1.id)" }.joined(separator: ", "))
        }
        #expect(offenders.isEmpty,
                "Typecodes filling more than one family slot:\n\(offenders.joined(separator: "\n"))")
    }

    /// Catalog typecodes that DELIBERATELY fill a slot whose representative
    /// airframe has a different maker in AircraftTypes.json, keyed by
    /// typecode → the slot id. Every line is the same airframe line under a
    /// successor, licensee or converter name, not a look-alike.
    private static let intendedCrossMakeFills: [String: String] = [
        "C02T": "fc402",       // AJI Turbo Star 402: turboprop conversion of the Cessna 402
        "C30J": "fm-c130",     // Lockheed Martin C-130J: the current Hercules
        "CHIF": "fpa23",       // Pawnee Chief: a PA-25 Pawnee derivative
        "DC3T": "fv-dc3",      // turbine-converted DC-3 airframes
        "DG40": "fsp-dg",      // Glaser-Dirks DG-400: the firm DG Flugzeugbau succeeded
        "DG50": "fsp-dg",      // Glaser-Dirks DG-500
        "DG60": "fsp-dg",      // Glaser-Dirks DG-600
        "F18H": "fm-hornet",   // McDonnell Douglas F/A-18 Hornet, before Boeing
        "H25A": "fcb-hawker",  // Hawker Siddeley HS-125, the Hawker 800's ancestor
        "LJ28": "fcb-learjet", // Gates Learjet 28
        "LS10": "fsp-ls",      // LS10: Rolladen-Schneider's design, finished and built by DG
        "P18T": "fv-cub",      // turbine Super Cub conversion
        "P25B": "fpa23",       // Laviasa Puelche: licence-built two-seat PA-25
        "P28U": "fpa28",       // Aicsa: licence-built PA-28 Turbo Arrow
        "TBM7": "ftp-tbm",     // Socata TBM 700, before Daher
        "TBM8": "ftp-tbm",     // Socata TBM 850, before Daher
        "TRIS": "fcp-islander", // BN-2A Mk3 Trislander: the three-engine Islander
    ]

    /// The one-slot invariant above can't see a catalog typecode that fills
    /// exactly ONE slot, in the wrong family: a Beagle B-206 ("206") quietly
    /// filled the Cessna 206 / 207 slot and an AH-64 ("apache") the Piper
    /// Apache. So every slot a catalog typecode fills must share the catalog
    /// make of that slot's representative typecode, unless
    /// `intendedCrossMakeFills` says otherwise.
    @Test func everyCatalogTypecodeFillsOnlyItsOwnMakersSlots() {
        let slots = CardSets.families.flatMap { set in set.entries.map { (set.id, $0) } }
        var offenders: [String] = []
        for tc in AircraftNaming.table.keys.sorted() {
            guard let make = AircraftNaming.table[tc]?.make else { continue }
            let key = CardSets.matchKey(for: mk(typecode: tc))
            for (familyId, slot) in slots where CardSets.matches(key: key, entry: slot) {
                guard let rep = slot.representativeTypecode,
                      let slotMake = AircraftNaming.table[rep]?.make,
                      slotMake.caseInsensitiveCompare(make) != .orderedSame
                else { continue }
                if Self.intendedCrossMakeFills[tc] == slot.id { continue }
                offenders.append("\(tc) (\(make)) → \(familyId)/\(slot.id) (\(slotMake))")
            }
        }
        #expect(offenders.isEmpty,
                "Typecodes filling another maker's slot:\n\(offenders.joined(separator: "\n"))")
    }

    /// The leak fixes are exclusions, not token removals — the airframes
    /// each slot is FOR must still land in it.
    @Test(arguments: [
        ("C206", "fam-cessna", "fc206"),
        ("T206", "fam-cessna", "fc206"),
        ("C207", "fam-cessna", "fc206"),
        ("B772", "fam-777", "f777-200"),
        ("BCS3", "fam-a220", "fa220-300"),
        ("B06", "fam-heli", "fh-b206"),
        ("C402", "fam-cessna", "fc402"),
        ("C02T", "fam-cessna", "fc402"),
        ("GALX", "fam-gulfstream", "fg-280"),
        ("PA25", "fam-piper", "fpa23"),
        ("H25B", "fam-classic-biz", "fcb-hawker"),
        ("BE40", "fam-classic-biz", "fcb-beechjet"),
        ("H47", "fam-military", "fm-ch47"),
    ])
    func leakFixesKeepTheIntendedSlot(typecode: String, familyId: String, entryId: String) {
        #expect(CardSets.matches(catch: mk(typecode: typecode), entry: entry(familyId, entryId)))
    }

    @Test(arguments: [
        ("B06", "fam-cessna", "fc206"),
        ("B06T", "fam-cessna", "fc206"),
        ("AT6T", "fam-vintage", "fv-t6"),
        ("IA63", "fam-vintage", "fv-t6"),
        ("B77L", "fam-777", "f777-200"),
        ("B350", "fam-beech", "fbe20"),
        ("BCS1", "fam-a220", "fa220-300"),
        ("C207", "fam-cessna", "fc185"),
        ("CRJX", "fam-crj", "fcrj100"),
        ("BASS", "fam-cessna", "fc206"),
        ("A4", "fam-cessna", "fc172"),
        ("H64", "fam-piper", "fpa23"),
        ("DH60", "fam-military", "fm-uh60"),
        ("HA4T", "fam-classic-biz", "fcb-beechjet"),
        ("G200", "fam-gulfstream", "fg-280"),
    ])
    func knownLeaksStayOutOfTheWrongSlot(typecode: String, familyId: String, entryId: String) {
        #expect(!CardSets.matches(catch: mk(typecode: typecode), entry: entry(familyId, entryId)),
                "\(typecode) must not fill \(familyId)/\(entryId)")
    }

    @Test func familyProgressCountsDistinctVariants() {
        let a320 = family("fam-a320")
        let caught = [mk(typecode: "A320"), mk(typecode: "A21N"), mk(typecode: "A20N")]
        let p = CardSets.progress(of: a320, against: caught)
        #expect(p.total == a320.entries.count)
        #expect(p.caught == 3, "A320 + A321neo + A320neo fill three distinct slots")
    }

    // MARK: (c) Lens + identity invariants

    @Test func familyRosterIsMeaningful() {
        #expect(CardSets.families.count >= 10, "expected a meaningful roster of families")
    }

    /// The empty Hangar previews real families (the same ones the Sets tab
    /// shows after the first catch), never the legacy type sets — which
    /// included a Heritage set whose retired aircraft can't be caught.
    @Test func emptyHangarPreviewsRealFamilies() {
        let preview = HangarView.previewFamilies
        #expect(preview.map(\.id) == HangarView.previewFamilyIDs,
                "every previewed family id must resolve in CardSets.families")
        let familyIDs = Set(CardSets.families.map(\.id))
        for set in preview {
            #expect(familyIDs.contains(set.id))
            #expect(!set.entries.isEmpty)
        }
        #expect(!preview.contains { $0.type == .heritage })
    }

    @Test func allSetIDsAreUnique() {
        // Navigation/identity rely on stable, unique set ids across both lenses.
        let ids = (CardSets.all + CardSets.families).map(\.id)
        #expect(Set(ids).count == ids.count, "duplicate CardSet id across lenses")
    }

    @Test func entryIDsUniqueWithinEachFamily() {
        for set in CardSets.families {
            let ids = set.entries.map(\.id)
            #expect(Set(ids).count == ids.count, "duplicate entry id in family '\(set.id)'")
            #expect(!set.entries.isEmpty, "family '\(set.id)' has no entries")
        }
    }

    // MARK: (d) Keyed overload equivalence

    /// The precomputed-key path (`matchKeys` + `matches(key:entry:)` +
    /// `status/progress(...againstKeys:)`) is a perf restructure only — it must
    /// produce BIT-FOR-BIT the same result as the legacy `[Catch]` path. This
    /// exercises a deliberately mixed fixture across BOTH lenses: precise
    /// typecode catches, catches whose canonical name differs from the raw
    /// model, token-only catches with no typecode, an unknown typecode that
    /// falls through to the token path, an all-nil catch, and a catch that
    /// matches nothing.
    @Test func keyedOverloadMatchesLegacyPath() {
        let catches: [Catch] = [
            mk(typecode: "B738", model: "738"),        // precise + canonical-token ("737-800")
            mk(typecode: "A20N", model: "A320neo"),    // precise neo (no classic bleed)
            mk(typecode: "A320", model: "A320"),       // precise classic
            mk(typecode: nil,   model: "Boeing 747-8"),// token-only, no typecode
            mk(typecode: nil,   model: "cessna 172"),  // token-only GA
            mk(typecode: "ZZZZ", model: "SR22"),       // unknown typecode → token path
            mk(typecode: nil,   model: nil),           // all-nil → explicit unidentified slot
            mk(typecode: nil,   model: "Zorpjet 9000"),// matches nothing
        ]
        let keys = CardSets.matchKeys(for: catches)
        #expect(keys.count == catches.count)

        let lenses = CardSets.all + CardSets.families

        // (1) Per-(catch, entry) pair: the keyed matcher agrees with the legacy
        // per-catch matcher everywhere.
        for set in lenses {
            for entry in set.entries {
                for (i, c) in catches.enumerated() {
                    #expect(CardSets.matches(key: keys[i], entry: entry)
                            == CardSets.matches(catch: c, entry: entry),
                            "keyed matcher diverged for entry '\(entry.id)' / catch #\(i)")
                }
            }
        }

        // (2) Per-set: keyed status + progress equal the legacy path (same slot
        // statuses, including the SAME filling-example instance, and the same
        // caught/total counts).
        for set in lenses {
            let keyedStatus = CardSets.status(of: set, againstKeys: keys).map(\.1)
            let legacyStatus = CardSets.status(of: set, against: catches).map(\.1)
            #expect(keyedStatus == legacyStatus, "status diverged for set '\(set.id)'")

            let keyedProgress = CardSets.progress(of: set, againstKeys: keys)
            let legacyProgress = CardSets.progress(of: set, against: catches)
            #expect(keyedProgress == legacyProgress, "progress diverged for set '\(set.id)'")
        }
    }
}
