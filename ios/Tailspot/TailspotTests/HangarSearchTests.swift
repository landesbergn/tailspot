//
//  HangarSearchTests.swift
//  TailspotTests
//
//  HangarGrouping.search — the Catches list's search filter. It must
//  match exactly the text a card shows, so these build rows the same
//  way the list does (group by .recent) and query card-visible fields.
//

import Testing
import Foundation
@testable import Tailspot

@Suite("Hangar search")
@MainActor
struct HangarSearchTests {

    private func makeCatch(
        icao: String,
        callsign: String? = nil,
        operatorName: String? = nil,
        typecode: String? = nil,
        registration: String? = nil,
        placeName: String? = nil,
        originIata: String? = nil,
        destIata: String? = nil,
        caughtAt: Date = Date()
    ) -> Catch {
        let c = Catch(
            icao24: icao,
            callsign: callsign,
            model: nil,
            manufacturer: nil,
            operatorName: operatorName,
            caughtAt: caughtAt,
            observerLat: 0, observerLon: 0,
            slantDistanceMeters: 0,
            typecode: typecode
        )
        c.registration = registration
        c.placeName = placeName
        c.originIata = originIata
        c.destIata = destIata
        return c
    }

    private func rows(_ catches: [Catch]) -> [HangarRow] {
        HangarGrouping.group(catches, by: .recent).first?.rows ?? []
    }

    private var fixture: [HangarRow] {
        let now = Date()
        return rows([
            makeCatch(icao: "a1", callsign: "SWA4244", operatorName: "Southwest Airlines",
                      typecode: "B738", registration: "N8642E", placeName: "Oakland",
                      originIata: "OAK", destIata: "LAX", caughtAt: now),
            makeCatch(icao: "a2", callsign: "DAL972", operatorName: "Delta Air Lines",
                      typecode: "A321", placeName: "Berkeley",
                      caughtAt: now.addingTimeInterval(-60)),
            makeCatch(icao: "a3", callsign: "DAL15", operatorName: "Delta Air Lines",
                      typecode: "B739", placeName: "Denpasar",
                      caughtAt: now.addingTimeInterval(-120)),
        ])
    }

    private func callsigns(_ query: String) -> [String] {
        HangarGrouping.search(fixture, query: query).compactMap { $0.mostRecent.callsign }
    }

    @Test func blankQueryReturnsEverythingInOrder() {
        #expect(callsigns("") == ["SWA4244", "DAL972", "DAL15"])
        #expect(callsigns("   ") == ["SWA4244", "DAL972", "DAL15"])
    }

    @Test func matchesCallsignCaseInsensitively() {
        #expect(callsigns("swa") == ["SWA4244"])
    }

    @Test func matchesAirline() {
        #expect(callsigns("delta") == ["DAL972", "DAL15"])
    }

    @Test func matchesCanonicalModelName() {
        // The card shows "Boeing 737-800" for B738, not the raw typecode.
        #expect(callsigns("737") == ["SWA4244", "DAL15"])
        #expect(callsigns("airbus") == ["DAL972"])
    }

    @Test func matchesTypecodeRegistrationPlaceAndRoute() {
        #expect(callsigns("a321") == ["DAL972"])
        #expect(callsigns("n8642e") == ["SWA4244"])
        #expect(callsigns("berkeley") == ["DAL972"])
        #expect(callsigns("lax") == ["SWA4244"])
    }

    @Test func everyTermMustMatch() {
        #expect(callsigns("delta 737") == ["DAL15"])
        #expect(callsigns("delta oakland").isEmpty)
    }

    /// C-17 is EPIC, 747-400 is RARE, the airliners and the Cessna are COMMON.
    private var tierFixture: [HangarRow] {
        let now = Date()
        return rows([
            makeCatch(icao: "t1", callsign: "RCH872", typecode: "C17", caughtAt: now),
            makeCatch(icao: "t2", callsign: "GEC8160", typecode: "B744",
                      caughtAt: now.addingTimeInterval(-60)),
            makeCatch(icao: "t3", callsign: "SWA4244", typecode: "B738",
                      caughtAt: now.addingTimeInterval(-120)),
            makeCatch(icao: "t4", callsign: "N4521C", typecode: "C172",
                      caughtAt: now.addingTimeInterval(-180)),
        ])
    }

    private func tierCallsigns(_ query: String) -> [String] {
        HangarGrouping.search(tierFixture, query: query).compactMap { $0.mostRecent.callsign }
    }

    @Test func tierNameMatchesThatTier() {
        #expect(tierCallsigns("epic") == ["RCH872"])
        #expect(tierCallsigns("RARE") == ["GEC8160"])
        #expect(tierCallsigns("common") == ["SWA4244", "N4521C"])
        #expect(tierCallsigns("legendary").isEmpty)
    }

    @Test func tierCombinesWithText() {
        #expect(tierCallsigns("common boeing") == ["SWA4244"])
        #expect(tierCallsigns("rare cessna").isEmpty)
    }

    @Test func commonDoesNotMatchUncommon() {
        // A109 (Agusta helicopter) is UNCOMMON. A tier term is an exact tier
        // match, never a substring of another tier's name.
        let r = rows([makeCatch(icao: "u1", callsign: "X1", typecode: "A109")])
        #expect(r.first?.rarity == .uncommon)
        #expect(HangarGrouping.search(r, query: "common").isEmpty)
        #expect(HangarGrouping.search(r, query: "uncommon").count == 1)
    }

    @Test func partialTierWordIsPlainText() {
        // "epi" isn't a tier name, so it's an ordinary substring search.
        #expect(tierCallsigns("epi").isEmpty)
    }

    @Test func ignoresDiacritics() {
        let r = rows([makeCatch(icao: "b1", callsign: "AFR83", placeName: "Montréal")])
        #expect(HangarGrouping.search(r, query: "montreal").count == 1)
    }

    // MARK: Filter chips

    private typealias Filters = HangarGrouping.SearchFilters

    private func chipCallsigns(_ filters: Filters, query: String = "") -> [String] {
        HangarGrouping.search(tierFixture, query: query, filters: filters)
            .compactMap { $0.mostRecent.callsign }
    }

    @Test func tierChipFiltersLikeTheTierWord() {
        #expect(chipCallsigns(Filters(tier: .epic)) == ["RCH872"])
        #expect(chipCallsigns(Filters(tier: .common)) == ["SWA4244", "N4521C"])
        #expect(chipCallsigns(Filters()) == ["RCH872", "GEC8160", "SWA4244", "N4521C"])
    }

    @Test func chipCombinesWithTypedText() {
        #expect(chipCallsigns(Filters(tier: .common), query: "boeing") == ["SWA4244"])
        #expect(chipCallsigns(Filters(tier: .rare), query: "cessna").isEmpty)
    }

    @Test func notableChipKeepsOnlyNotableRows() {
        let now = Date()
        let star = makeCatch(icao: "n1", callsign: "DAL8935", typecode: "B752", caughtAt: now)
        star.setNotable(NotablePlane(kind: "team", label: "Team plane", name: "Golden State Warriors"))
        let r = rows([
            star,
            makeCatch(icao: "n2", callsign: "SWA4244", typecode: "B738",
                      caughtAt: now.addingTimeInterval(-60)),
        ])
        #expect(HangarGrouping.search(r, query: "", filters: Filters(notableOnly: true))
            .map(\.icao24) == ["n1"])
        // Notable plus a tier it isn't in: nothing.
        #expect(HangarGrouping.search(r, query: "", filters: Filters(notableOnly: true, tier: .epic)).isEmpty)
        #expect(HangarGrouping.searchChips(for: HangarGrouping.searchIndex(for: r)).notable)
    }

    @Test func chipsOnlyOfferWhatTheHangarHolds() {
        // The fixture holds three tiers: epic, rare, common. Rarest first.
        let chips = HangarGrouping.searchChips(for: HangarGrouping.searchIndex(for: tierFixture))
        #expect(chips.tiers == [.epic, .rare, .common])
        #expect(!chips.notable)
        // One tier only: a tier chip would filter nothing, so none show.
        let oneTier = HangarGrouping.searchChips(for: HangarGrouping.searchIndex(for: fixture))
        #expect(oneTier.isEmpty)
    }

    @Test func filterWithoutItsChipIsDropped() {
        let chips = HangarGrouping.SearchChips(notable: false, tiers: [.epic, .common])
        #expect(Filters(notableOnly: true, tier: .rare).limited(to: chips) == Filters())
        #expect(Filters(notableOnly: true, tier: .epic).limited(to: chips) == Filters(tier: .epic))
    }

    @Test func emptyMessageNamesTheFilters() {
        #expect(HangarRecentView.emptyMessage(query: "", filtered: true)
            == "No catches match these filters")
        #expect(HangarRecentView.emptyMessage(query: "zzz", filtered: true)
            == "No catches match \u{201C}zzz\u{201D} with these filters")
        #expect(HangarRecentView.emptyMessage(query: "zzz") == "No catches match \u{201C}zzz\u{201D}")
        // The filters line needs a filter.
        #expect(HangarRecentView.emptyMessage(query: "") == "No catches match \u{201C}\u{201D}")
    }

    @Test func noMatchReturnsEmpty() {
        #expect(callsigns("zzz").isEmpty)
    }
}
