//
//  CatalogSetInvariantsTests.swift
//  TailspotTests
//
//  Whole-catalog invariants between AircraftTypes.json and the family sets
//  (`CardSets.families`). Each one walks every catalog row or every slot, so
//  it fails on the NEXT instance of a past mistake, not only on the airframe
//  that was fixed. The lists below are reviewed exceptions: a line may be
//  removed when the data is fixed, and a stale line fails the test, so the
//  lists can only shrink.
//
//  The slot matcher lives in Swift (`CardSets.matches`), which is why these
//  are here and not in tools/test_catalog_invariants.py.
//

import Testing
import Foundation
@testable import Tailspot

@Suite("Catalog and set invariants")
struct CatalogSetInvariantsTests {

    private static let slots: [(family: String, entry: CardSetEntry)] =
        CardSets.families.flatMap { set in set.entries.map { (set.id, $0) } }

    /// A catch that carries nothing but its typecode: what the backend's
    /// registry gives the app for almost every plane.
    private static func typecodeOnlyCatch(_ tc: String) -> Catch {
        Catch(icao24: "inv\(tc.lowercased())", callsign: nil, model: nil, manufacturer: nil,
              caughtAt: Date(timeIntervalSince1970: 0), observerLat: 0, observerLon: 0,
              slantDistanceMeters: 0, typecode: tc)
    }

    /// Catalog typecode → ids of the slots a typecode-only catch fills.
    private static let slotsByTypecode: [String: [String]] = {
        var out: [String: [String]] = [:]
        for tc in AircraftNaming.table.keys {
            let key = CardSets.matchKey(for: typecodeOnlyCatch(tc))
            out[tc] = slots.filter { CardSets.matches(key: key, entry: $0.entry) }.map(\.entry.id)
        }
        return out
    }()

    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()

    /// tools/data/caught-airframes-by-typecode.csv: the census of types real
    /// players have caught, which the tier generator reads too.
    private static func caughtCensus() throws -> [String] {
        let url = repoRoot.appendingPathComponent("tools/data/caught-airframes-by-typecode.csv")
        let text = try String(contentsOf: url, encoding: .utf8)
        return text.split(whereSeparator: \.isNewline).dropFirst()
            .compactMap { $0.split(separator: ",").first.map(String.init) }
            .filter { !$0.isEmpty }
    }

    // MARK: Caught types have a slot

    /// Caught types that deliberately fill no family slot today.
    private static let caughtTypesWithNoSlot: [String: String] = [
        // Shared designators: the slot exists, and takes the catch's own
        // model text only (`ambiguousTypecode`), never the typecode.
        "RV6": "Van's RV-6 and the AIEP Air Beetle share the code",
        "T18": "Thorp T-18 and the Sunderland S-18 share the code",
        "FOX": "Denney Kitfox catches carry the Skyfox CA-25's code",
        // KNOWN GAPS, found 2026-12-26 and not fixed here: types players
        // have caught that fill no family slot. Add a slot (or a token to
        // an existing one), then delete the line.
        "C340": "Cessna 340",
        "CC19": "CubCrafters XCub",
        "CRUZ": "CSA PiperSport / SportCruiser",
        "EVSS": "Evektor SportStar",
        "F70": "Fokker 70",
        "GLAS": "Glasair",
        "GLSP": "Glastar Sportsman 2+2",
        "HA4T": "Hawker 4000",
        "NAVI": "Navion",
        "O1": "Cessna O-1 Bird Dog",
        "ONEX": "Sonex Onex",
        "PTS1": "Pitts S-1 Special",
        "S108": "Stinson 108",
        "TL20": "TL Ultralight TL-96 Star",
        "TLEG": "Turbine Legend",
        "VR7": "Vashon Ranger R7",
        "W3": "PZL W-3 Sokol",
    ]

    /// Census codes that are not aircraft rows at all (generic buckets, a
    /// registry typo). The Python catalog test owns that list; here they are
    /// only skipped.
    private static func isCatalogRow(_ tc: String) -> Bool { AircraftNaming.table[tc] != nil }

    // Past bugs: 49 of 155 caught types filled no set (feat/sets-coverage,
    // 2026-08-24), Praetor 500 / E175 (#176), EC20, GAZL, AW119 (#312),
    // Bell 505 (#231/#240). SetsCoverageTests pins a hand-kept list; this
    // reads the census file, so a refresh of it brings the new types along.
    @Test func everyCaughtCatalogTypeFillsAFamilySlot() throws {
        let census = try Self.caughtCensus()
        #expect(census.count > 100, "the caught census did not load")
        var orphans: [String] = []
        for tc in census.sorted() where Self.isCatalogRow(tc) {
            let filled = !(Self.slotsByTypecode[tc] ?? []).isEmpty
            if Self.caughtTypesWithNoSlot[tc] != nil {
                #expect(!filled, "\(tc) fills a slot now: remove it from caughtTypesWithNoSlot")
            } else if !filled {
                let n = AircraftNaming.table[tc]
                orphans.append("\(tc) (\(n?.make ?? "?") \(n?.model ?? "?"))")
            }
        }
        #expect(orphans.isEmpty,
                "Caught types that fill no family slot:\n\(orphans.joined(separator: "\n"))")
    }

    // MARK: Every slot can be filled

    /// Slots no catalog typecode fills, each with the reason it is still a
    /// real slot (matched by the catch's own model text, or by airframe).
    private static let slotsNoCatalogTypecodeFills: [String: String] = [
        "fsc-s18": "shared T18 designator: filled by the catch's own model text",
        "fsc-air-beetle": "shared RV6 designator: filled by the catch's own model text",
        "fsc-skyfox": "shared FOX designator: filled by the catch's own model text",
    ]

    // Past bugs: the VC-25 slot the current Air Force One could not fill
    // (#487); a slot nobody can fill also blocks its family's set trophies.
    @Test func everySlotIsFilledByAtLeastOneCatalogTypecode() {
        let filledSlots = Set(Self.slotsByTypecode.values.joined())
        var unfillable: [String] = []
        for (family, entry) in Self.slots {
            if entry.matchesUnidentified || !entry.exactTypecodes.isEmpty { continue }
            let filled = filledSlots.contains(entry.id)
            if Self.slotsNoCatalogTypecodeFills[entry.id] != nil {
                #expect(!filled, "\(entry.id) is fillable now: remove it from slotsNoCatalogTypecodeFills")
            } else if !filled {
                unfillable.append("\(family)/\(entry.id) (\(entry.canonicalName))")
            }
        }
        #expect(unfillable.isEmpty,
                "Slots no catalog typecode can fill:\n\(unfillable.joined(separator: "\n"))")
    }

    // MARK: Slot rules name real things

    /// Typecodes a slot may name although AircraftTypes.json has no row:
    /// ICAO's generic designators, which stay out of the catalog on purpose.
    private static let designatorsWithNoCatalogRow: Set<String> = ["GLID", "GLIM", "ULAC"]

    // Past bugs: dead overrides and rules that matched nothing (#406), the
    // ten Hughes 369 codes that fell out after a rename (2026-12-13). A slot
    // rule that names a typecode the catalog no longer has does nothing,
    // silently.
    @Test func everyTypecodeASlotNamesIsACatalogRow() {
        var dead: [String] = []
        for (family, entry) in Self.slots {
            let named = entry.exactTypecodes + entry.groupedTypecodes + entry.excludedTypecodes
                + [entry.representativeTypecode].compactMap { $0 }
            for tc in named where AircraftNaming.table[tc] == nil
                && !Self.designatorsWithNoCatalogRow.contains(tc) {
                dead.append("\(family)/\(entry.id) names \(tc)")
            }
        }
        #expect(dead.isEmpty, "Slot rules naming typecodes with no catalog row:\n\(dead.joined(separator: "\n"))")
        for tc in Self.designatorsWithNoCatalogRow {
            #expect(AircraftNaming.table[tc] == nil, "\(tc) has a row now: remove it from designatorsWithNoCatalogRow")
        }
    }

    // Past bug: the VC-25 slot lists airframes by hex, and only hexes in
    // `AircraftNaming.legendaryAirframes` are ever looked up (#487).
    @Test func everyAirframeASlotListsCanMatch() {
        for (_, entry) in Self.slots {
            for hex in entry.airframes {
                #expect(hex == hex.lowercased(), "\(entry.id): \(hex) must be lowercase to match")
                #expect(AircraftNaming.legendaryAirframes.contains(hex),
                        "\(entry.id): \(hex) is not a listed airframe, so it can never fill the slot")
            }
        }
    }

    // MARK: Caught types have a card back

    /// Caught types whose card back has no article today.
    private static let caughtTypesWithNoArticle: [String: String] = [
        // Shared designators: a typecode-only catch reaches no slot, and a
        // typecode record would describe the wrong aircraft half the time.
        "RV6": "Van's RV-6 / AIEP Air Beetle",
        "T18": "Thorp T-18 / Sunderland S-18",
        "FOX": "Denney Kitfox / Skyfox CA-25",
        // KNOWN GAPS, found 2026-12-26 and not fixed here: caught types
        // whose card back shows no description. Most also have no slot
        // (see caughtTypesWithNoSlot). Delete the line when it has one.
        "C340": "Cessna 340",
        "CC19": "CubCrafters XCub",
        "CRUZ": "CSA PiperSport / SportCruiser",
        "F70": "Fokker 70",
        "GLSP": "Glastar Sportsman 2+2",
        "HROC": "Harmon Rocket",
        "NAVI": "Navion",
        "O1": "Cessna O-1 Bird Dog",
        "PTS1": "Pitts S-1 Special",
    ]

    // Past bug: card backs for types outside the family sets had no
    // description (claude/missing-back-description, 2026-11-10).
    // TypeInfoTests checks every SLOT has a record; this checks every caught
    // TYPE reaches one, through its slot or its own typecode record.
    @Test func everyCaughtCatalogTypeHasACardBackArticle() throws {
        var blank: [String] = []
        for tc in try Self.caughtCensus().sorted() where Self.isCatalogRow(tc) {
            let has = TypeInfoStore.info(for: Self.typecodeOnlyCatch(tc))?.wikipediaTitle != nil
            if Self.caughtTypesWithNoArticle[tc] != nil {
                #expect(!has, "\(tc) has an article now: remove it from caughtTypesWithNoArticle")
            } else if !has {
                let n = AircraftNaming.table[tc]
                blank.append("\"\(tc)\": \"\(n?.make ?? "?") \(n?.model ?? "?")\",")
            }
        }
        #expect(blank.isEmpty,
                "Caught types with no card-back article (re-run tools/generate-type-info.py):\n\(blank.joined(separator: "\n"))")
    }
}
