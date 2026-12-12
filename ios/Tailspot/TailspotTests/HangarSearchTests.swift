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

    // MARK: Filter sheet

    private typealias Filters = HangarGrouping.SearchFilters
    private typealias Options = HangarGrouping.SearchOptions

    private func options(_ rows: [HangarRow]) -> Options {
        HangarGrouping.searchOptions(for: HangarGrouping.searchIndex(for: rows))
    }

    private func filteredCallsigns(_ filters: Filters, query: String = "") -> [String] {
        HangarGrouping.search(tierFixture, query: query, filters: filters)
            .compactMap { $0.mostRecent.callsign }
    }

    @Test func tierFilterWorksLikeTheTierWord() {
        #expect(filteredCallsigns(Filters(tier: .epic)) == ["RCH872"])
        #expect(filteredCallsigns(Filters(tier: .common)) == ["SWA4244", "N4521C"])
        #expect(filteredCallsigns(Filters()) == ["RCH872", "GEC8160", "SWA4244", "N4521C"])
    }

    @Test func filterCombinesWithTypedText() {
        #expect(filteredCallsigns(Filters(tier: .common), query: "boeing") == ["SWA4244"])
        #expect(filteredCallsigns(Filters(tier: .rare), query: "cessna").isEmpty)
    }

    @Test func notableFilterKeepsOnlyNotableRows() {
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
        #expect(options(r).notableCount == 1)
    }

    @Test func makerFilterMatchesTheWholeMakerName() {
        // fixture: two Boeings (B738, B739) and one Airbus (A321).
        let boeing = HangarGrouping.search(fixture, query: "", filters: Filters(maker: "Boeing"))
        #expect(boeing.compactMap { $0.mostRecent.callsign } == ["SWA4244", "DAL15"])
        let airbus = HangarGrouping.search(fixture, query: "", filters: Filters(maker: "Airbus"))
        #expect(airbus.compactMap { $0.mostRecent.callsign } == ["DAL972"])
        // Exact value, not a substring like typed text.
        #expect(HangarGrouping.search(fixture, query: "", filters: Filters(maker: "Boe")).isEmpty)
    }

    @Test func airlineFilterUsesTheCardsOperatorLabel() {
        let delta = HangarGrouping.search(fixture, query: "", filters: Filters(airline: "Delta Air Lines"))
        #expect(delta.compactMap { $0.mostRecent.callsign } == ["DAL972", "DAL15"])
        // Maker and airline together.
        let both = HangarGrouping.search(
            fixture, query: "", filters: Filters(maker: "Boeing", airline: "Delta Air Lines"))
        #expect(both.compactMap { $0.mostRecent.callsign } == ["DAL15"])
        // A GA callsign with no operator shows "Private" on the card, so
        // that is its airline value.
        let ga = rows([makeCatch(icao: "g1", callsign: "N4521C", typecode: "C172")])
        #expect(HangarGrouping.searchIndex(for: ga).first?.airline == "Private")
    }

    @Test func optionsOnlyOfferWhatTheHangarHolds() {
        // The fixture holds three tiers: epic, rare, common. Rarest first.
        let o = options(tierFixture)
        #expect(o.tiers.map(\.value) == [.epic, .rare, .common])
        #expect(o.tiers.map(\.count) == [1, 1, 2])
        #expect(o.notableCount == 0)
        // One tier only: a tier filter would hide nothing, so none show.
        #expect(options(fixture).tiers.isEmpty)
    }

    @Test func makersAndAirlinesRunMostCaughtFirstWithCounts() {
        let o = options(fixture)
        #expect(o.makers == [.init(value: "Boeing", count: 2), .init(value: "Airbus", count: 1)])
        #expect(o.airlines == [
            .init(value: "Delta Air Lines", count: 2), .init(value: "Southwest Airlines", count: 1),
        ])
        // A Hangar of one maker and one airline offers neither group.
        let one = options(rows([
            makeCatch(icao: "d1", callsign: "DAL1", operatorName: "Delta Air Lines", typecode: "B738"),
            makeCatch(icao: "d2", callsign: "DAL2", operatorName: "Delta Air Lines", typecode: "B739"),
        ]))
        #expect(one.makers.isEmpty)
        #expect(one.airlines.isEmpty)
        #expect(one.isEmpty)
    }

    private func narrowed(_ rows: [HangarRow], _ filters: Filters, query: String = "") -> Options {
        let index = HangarGrouping.searchIndex(for: rows)
        return HangarGrouping.narrowedOptions(
            HangarGrouping.searchOptions(for: index), index: index, query: query, filters: filters)
    }

    @Test func pickingAValueNarrowsTheOtherGroups() {
        // fixture: SWA B738, DAL A321, DAL B739.
        #expect(narrowed(fixture, Filters()) == options(fixture))
        let boeing = narrowed(fixture, Filters(maker: "Boeing"))
        #expect(boeing.airlines == [
            .init(value: "Delta Air Lines", count: 1), .init(value: "Southwest Airlines", count: 1),
        ])
        // Its own group keeps every value, to switch to.
        #expect(boeing.makers == options(fixture).makers)
        // A value with nothing left drops out; the rest re-rank.
        let swa = narrowed(fixture, Filters(airline: "Southwest Airlines"))
        #expect(swa.makers == [.init(value: "Boeing", count: 1)])
        let airbus = narrowed(fixture, Filters(maker: "Airbus"))
        #expect(airbus.airlines == [.init(value: "Delta Air Lines", count: 1)])
    }

    @Test func typedTextNarrowsEveryGroup() {
        let o = narrowed(fixture, Filters(), query: "oakland")
        #expect(o.makers == [.init(value: "Boeing", count: 1)])
        #expect(o.airlines == [.init(value: "Southwest Airlines", count: 1)])
    }

    @Test func pickedValueStaysEvenWithNothingLeft() {
        // Airbus and Southwest never meet, but both stay to be tapped off.
        let o = narrowed(fixture, Filters(maker: "Airbus", airline: "Southwest Airlines"))
        #expect(o.makers == [.init(value: "Airbus", count: 0), .init(value: "Boeing", count: 1)]
            || o.makers == [.init(value: "Boeing", count: 1), .init(value: "Airbus", count: 0)])
        #expect(o.airlines.contains(.init(value: "Southwest Airlines", count: 0)))
        #expect(o.airlines.contains(.init(value: "Delta Air Lines", count: 1)))
        // Tiers narrow too.
        let t = narrowed(tierFixture, Filters(tier: .epic), query: "zzz")
        #expect(t.tiers == [.init(value: .epic, count: 0)])
    }

    @Test func filterTheSheetNoLongerOffersIsDropped() {
        let offered = Options(
            notableCount: 0,
            tiers: [.init(value: .epic, count: 1), .init(value: .common, count: 3)],
            makers: [.init(value: "Boeing", count: 3), .init(value: "Airbus", count: 1)]
        )
        #expect(Filters(notableOnly: true, tier: .rare, maker: "Cessna", airline: "Delta Air Lines")
            .limited(to: offered) == Filters())
        #expect(Filters(notableOnly: true, tier: .epic, maker: "Boeing").limited(to: offered)
            == Filters(tier: .epic, maker: "Boeing"))
    }

    @Test func activeCountIsOnePerGroup() {
        #expect(Filters().activeCount == 0)
        #expect(!Filters().isActive)
        #expect(Filters(notableOnly: true, tier: .epic, maker: "Boeing", airline: "Private").activeCount == 4)
    }

    @Test func sheetShowsTopValuesPlusThePickedOne() {
        let all = (1...9).map { HangarGrouping.FilterOption(value: "Maker \($0)", count: 10 - $0) }
        #expect(HangarFilterSheet.shownValues(all, selected: nil).map(\.value)
            == (1...6).map { "Maker \($0)" })
        // A value picked from the full list still shows as a chip.
        #expect(HangarFilterSheet.shownValues(all, selected: "Maker 9").map(\.value).last == "Maker 9")
        #expect(HangarFilterSheet.shownValues(all, selected: "Maker 2").count == 6)
    }

    @Test func showButtonCountsCatches() {
        #expect(HangarFilterSheet.showTitle(count: 0) == "No catches match")
        #expect(HangarFilterSheet.showTitle(count: 1) == "Show 1 catch")
        #expect(HangarFilterSheet.showTitle(count: 12) == "Show 12 catches")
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
