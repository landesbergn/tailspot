//
//  SailplaneTests.swift
//  TailspotTests
//
//  The Sailplanes set, the card backs of the models its slots group, and
//  the sailplane trophies: the secret Silent Flight (first glider) and the
//  three Sailplanes levels (5 / 15 / 30 different gliders), whose track
//  stays hidden until that first catch.
//

import Testing
import Foundation
@testable import Tailspot

@Suite("Sailplanes")
@MainActor
struct SailplaneTests {

    private func mk(icao: String = String(UUID().uuidString.prefix(6)).lowercased(),
                    typecode: String?, model: String? = nil, category: String? = nil,
                    at: Date = Date(timeIntervalSince1970: 1_766_000_000)) -> Catch {
        Catch(icao24: icao, callsign: nil, model: model, manufacturer: nil,
              caughtAt: at, observerLat: 0, observerLon: 0,
              slantDistanceMeters: 0, typecode: typecode, category: category)
    }

    private var family: CardSet { CardSets.families.first { $0.id == CardSets.sailplaneFamilyID }! }
    private func slot(_ id: String) -> CardSetEntry { family.entries.first { $0.id == id }! }
    private func ach(_ id: String) -> Achievement { Trophies.roster.first { $0.id == id }! }
    private var track: TrophyTrack { TrophyTracks.all.first { $0.id == "sailplanes" }! }

    // MARK: - The set

    /// The three gliders that started this (2026-12-20): an ASW-20C, an
    /// ASW-24B and a Ventus bT.
    @Test(arguments: [
        ("AS20", "fsp-asw20"), ("AS24", "fsp-asw24"), ("VENT", "fsp-ventus"),
        // Grouped models fill their shared slot.
        ("AS28", "fsp-asw24"), ("AS30", "fsp-ash"), ("A33E", "fsp-as33"),
        ("ARCP", "fsp-duo"), ("VNTE", "fsp-ventus"), ("JANU", "fsp-nimbus"),
        ("DG40", "fsp-dg"), ("LS10", "fsp-ls"), ("JS1J", "fsp-jonker"),
        ("GLID", "fsc-glider"), ("GLIM", "fsc-glider"), ("EB29", "fsc-glider"),
    ])
    func typecodeFillsItsSlotAndNoOther(typecode: String, slotID: String) {
        let filled = family.entries
            .filter { CardSets.matches(catch: mk(typecode: typecode), entry: $0) }
            .map(\.id)
        #expect(filled == [slotID])
    }

    /// The 40 rows `SAILPLANES` adds in tools/generate-aircraft-types.py.
    /// A code added there needs a slot here, or its catches fill nothing.
    private static let generatorRows = [
        "A32P", "A33E", "A33P", "A34E", "ARCE", "ARCP", "AS20", "AS21", "AS22", "AS24",
        "AS25", "AS26", "AS28", "AS29", "AS30", "AS31", "DG1T", "DG40", "DG50", "DG60",
        "DG80", "DISC", "DUOD", "EB29", "G103", "JANU", "JS1J", "JS3E", "JS3J", "LK17",
        "LK7E", "LS10", "LS8", "NIMB", "S12S", "SF27", "SOLI", "TFK2", "VENT", "VNTE",
    ]

    /// Every sailplane row has exactly one slot, and the set claims nothing
    /// but those rows and ICAO's two generic glider designators.
    @Test func setCoversEverySailplaneRowExactlyOnce() {
        let claimed = family.entries.flatMap { e in
            e.exactTypecodes + e.groupedTypecodes + [e.representativeTypecode].compactMap { $0 }
        }
        #expect(Set(claimed).count == claimed.count, "A code sits in two slots")
        #expect(Set(claimed) == CardSets.sailplaneTypecodes)
        #expect(CardSets.sailplaneTypecodes == Set(Self.generatorRows + ["GLID", "GLIM"]))
        for tc in Self.generatorRows {
            #expect(AircraftNaming.table[tc] != nil, "\(tc) has no AircraftTypes.json row")
        }
        #expect(AircraftNaming.table["GLID"] == nil && AircraftNaming.table["GLIM"] == nil)
    }

    /// Slots match by typecode only. A model string alone must not fill one:
    /// "Discus", "Nimbus" and "Arcus" are words other makers use too.
    @Test func modelTextAloneFillsNothing() {
        for model in ["Discus 2b", "Nimbus 4DM", "Arcus M", "Ventus 2cxT", "ASW 20", "Sailplane"] {
            let c = mk(typecode: nil, model: model)
            #expect(!family.entries.contains { CardSets.matches(catch: c, entry: $0) }, "\(model)")
        }
    }

    @Test func aSlotTakesItsTierFromItsCommonestModel() {
        #expect(slot("fsp-asw20").rarity == .uncommon)
        #expect(slot("fsp-asw24").rarity == .rare)
        #expect(slot("fsp-ventus").rarity == .uncommon)
        // The catch-all has no table row behind it: curated.
        #expect(slot("fsc-glider").representativeTypecode == nil)
        #expect(slot("fsc-glider").rarity == .common)
    }

    @Test func theGenericSlotLeftSportAndClassics() {
        let sport = CardSets.families.first { $0.id == "fam-sport-classics" }!
        #expect(!sport.entries.contains { $0.id == "fsc-glider" })
        #expect(!sport.entries.contains { CardSets.matches(catch: mk(typecode: "GLID"), entry: $0) })
    }

    // MARK: - Card backs

    /// A grouped model is a different aircraft from its slot's namesake, so
    /// its card back is its own article, not the slot's.
    @Test func groupedModelShowsItsOwnArticle() throws {
        let asw24 = try #require(TypeInfoStore.info(for: mk(typecode: "AS24")))
        #expect(asw24.entryId == "fsp-asw24")
        #expect(asw24.wikipediaTitle == "Schleicher ASW 24")

        let asw28 = try #require(TypeInfoStore.info(for: mk(typecode: "AS28")))
        #expect(asw28.entryId == "fsp-asw24")           // still the same slot
        #expect(asw28.wikipediaTitle == "Schleicher ASW 28")
        #expect(asw28.photo != asw24.photo)

        // The DG slot's own article is the maker; a DG-400 reads as a DG-400.
        #expect(TypeInfoStore.info(for: mk(typecode: "DG1T"))?.wikipediaTitle == "DG Flugzeugbau")
        #expect(TypeInfoStore.info(for: mk(typecode: "DG40"))?.wikipediaTitle == "Glaser-Dirks DG-400")
    }

    @Test func everyGroupedModelHasItsOwnRecord() {
        for entry in family.entries {
            for tc in entry.groupedTypecodes {
                #expect(TypeInfoStore.info(forTypecode: tc)?.wikipediaTitle != nil,
                        "\(tc) has no typecode record: re-run tools/generate-type-info.py --only-family fam-sailplanes")
            }
        }
    }

    /// The generic designators have no record of their own and fall back to
    /// the slot's general article.
    @Test func genericGliderFallsBackToTheSlotArticle() {
        #expect(TypeInfoStore.info(for: mk(typecode: "GLID"))?.wikipediaTitle == "Glider (sailplane)")
    }

    // MARK: - What counts as a sailplane

    @Test func sailplaneIsATypecodeInTheSetOrTheGliderCategory() {
        #expect(Trophies.isSailplane(typecode: "AS20", category: nil))
        #expect(Trophies.isSailplane(typecode: " vent ", category: nil))
        #expect(Trophies.isSailplane(typecode: "GLID", category: nil))
        #expect(Trophies.isSailplane(typecode: "GLIM", category: nil))
        // The airframe says so itself (emitter category B1), type unknown.
        #expect(Trophies.isSailplane(typecode: nil, category: "B1"))
        #expect(Trophies.isSailplane(typecode: "ZZZZ", category: "b1"))
        // Not sailplanes: a Cessna, a helicopter, an ultralight, nothing.
        #expect(!Trophies.isSailplane(typecode: "C172", category: "A1"))
        #expect(!Trophies.isSailplane(typecode: "R44", category: "A7"))
        #expect(!Trophies.isSailplane(typecode: "ULAC", category: "B4"))
        #expect(!Trophies.isSailplane(typecode: nil, category: nil))
        #expect(!Trophies.isSailplane(typecode: "", category: ""))
    }

    @Test func inputsCountDistinctSailplaneAirframes() {
        let day2 = Date(timeIntervalSince1970: 1_766_100_000)
        let catches = [
            mk(icao: "a1b2c3", typecode: "AS20"),
            mk(icao: "a1b2c3", typecode: "AS20", at: day2),   // same glider again
            mk(icao: "a4d5e6", typecode: "VENT"),
            mk(icao: "a7f8a9", typecode: nil, category: "B1"),
            mk(icao: "ab0000", typecode: "C172"),
        ]
        #expect(Trophies.inputs(from: catches).sailplaneAirframes == 3)
        #expect(Trophies.inputs(from: [mk(typecode: "B738")]).sailplaneAirframes == 0)
    }

    // MARK: - Trophies

    @Test func silentFlightIsASecretFeatEarnedByTheFirstSailplane() {
        let feat = ach("sailplane")
        #expect(feat.title == "Silent Flight")
        #expect(feat.secret)
        #expect(TrophyTracks.track(forAchievementID: "sailplane") == nil)
        #expect(!feat.isEarned(inputs: Trophies.inputs(from: [mk(typecode: "C172")])))
        #expect(feat.isEarned(inputs: Trophies.inputs(from: [mk(typecode: "AS24")])))
        #expect(feat.isEarned(inputs: Trophies.inputs(from: [mk(typecode: nil, category: "B1")])))
    }

    @Test func theLadderIsFiveFifteenThirtyDifferentSailplanes() {
        #expect(track.levelIDs == ["soaring", "soaring2", "soaring3"])
        #expect(track.levelIDs.map { ach($0).threshold } == [5, 15, 30])
        #expect(track.levelIDs.allSatisfy { !ach($0).secret })
        #expect(TrophyTracks.displayTitle(for: ach("soaring2")) == "Sailplanes Level 2")
        #expect(track.goalCopy(5) == "Catch 5 different sailplanes")
        #expect(track.remainingCopy(1) == "1 new sailplane to go")
        #expect(track.remainingCopy(2) == "2 new sailplanes to go")

        func gliders(_ n: Int) -> [Catch] { (0..<n).map { mk(icao: "a\($0)", typecode: "DISC") } }
        #expect(!ach("soaring").isEarned(inputs: Trophies.inputs(from: gliders(4))))
        #expect(ach("soaring").isEarned(inputs: Trophies.inputs(from: gliders(5))))
        // The same glider five times is one sailplane.
        let repeats = (0..<5).map { mk(icao: "a00001", typecode: "DISC",
                                       at: Date(timeIntervalSince1970: 1_766_000_000 + Double($0) * 90_000)) }
        #expect(!ach("soaring").isEarned(inputs: Trophies.inputs(from: repeats)))
    }

    /// A visible "Sailplanes 0 of 5" would give Silent Flight away, so the
    /// track is absent (tab, chases, almost-there cards) until the first
    /// sailplane, and present from then on.
    @Test func theTrackStaysHiddenUntilTheFirstSailplane() {
        #expect(track.hiddenUntilStarted)
        #expect(TrophyTracks.all.filter(\.hiddenUntilStarted).map(\.id) == ["sailplanes"])

        let none = Trophies.inputs(from: [mk(typecode: "B738"), mk(typecode: "C172")])
        let before = TrophyTabContent.make(inputs: none)
        #expect(!before.tracks.contains { $0.track.id == "sailplanes" })
        #expect(!before.chases.contains { $0.chase.track?.id == "sailplanes" })
        #expect(before.feats.first { $0.id == "sailplane" }?.masked == true)

        let one = Trophies.inputs(from: [mk(typecode: "B738"), mk(typecode: "AS20")])
        let after = TrophyTabContent.make(inputs: one)
        let state = after.tracks.first { $0.track.id == "sailplanes" }
        #expect(state?.level == 0)
        #expect(state?.progress == 1)
        #expect(state?.nextGoal == 5)
        #expect(after.feats.first { $0.id == "sailplane" }?.earned == true)
    }

    /// Four gliders in, the fifth is "1 to go"; the catch that first reveals
    /// the track never also raises an almost-there card for it.
    @Test func almostThereCardWaitsForARevealedTrack() {
        func inputs(_ n: Int) -> TrophyProgressInputs {
            Trophies.inputs(from: (0..<n).map { mk(icao: "b\($0)", typecode: "DISC") })
        }
        #expect(TrophyNearMiss.find(before: inputs(0), after: inputs(1)) == nil)
        let near = TrophyNearMiss.find(before: inputs(3), after: inputs(4))
        #expect(near?.track.id == "sailplanes")
        #expect(near?.remaining == 1)
    }
}
