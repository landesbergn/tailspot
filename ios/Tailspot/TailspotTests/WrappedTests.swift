//
//  WrappedTests.swift
//  TailspotTests
//
//  Pins Tailspot Wrapped (Wrapped.swift): the season, which catches belong
//  to the year, what counts as new, the rankings, the records, the longest
//  route, and which pages a year gets. `Wrapped.build` is fed hand-made rows;
//  `WrappedRow.rows` is fed real Catch objects with frozen day keys, so no
//  test depends on the wall clock or the device zone.
//

import Testing
import Foundation
@testable import Tailspot

@Suite("Wrapped")
@MainActor
struct WrappedTests {

    private static func noonUTC(_ key: String) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        let p = key.split(separator: "-").compactMap { Int($0) }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))!
    }

    private func row(
        _ day: String,
        hour: Int = 12,
        icao: String? = nil,
        typecode: String? = "B738",
        typeName: String? = "Boeing 737-800",
        operatorName: String? = "Southwest Airlines",
        rarity: Rarity = .common,
        title: String = "SWA1",
        origin: String? = nil,
        dest: String? = nil,
        altitude: Double? = nil,
        speed: Double? = nil,
        slant: Double = 3000,
        country: String? = nil,
        place: String? = nil,
        photo: String? = nil,
        newAirframe: Bool = true,
        newType: Bool = false
    ) -> WrappedRow {
        WrappedRow(
            dayKey: day,
            caughtAt: Self.noonUTC(day).addingTimeInterval(Double(hour - 12) * 3600),
            icao24: icao ?? UUID().uuidString.prefix(6).lowercased(),
            typecode: typecode, typeName: typeName, operatorName: operatorName,
            rarity: rarity, points: 10, title: title,
            originIcao: origin, destIcao: dest, originDisplay: origin, destDisplay: dest,
            altitudeMeters: altitude, velocityMps: speed, slantMeters: slant,
            country: country, placeName: place, photoFilename: photo,
            focusX: nil, focusY: nil, isNewAirframe: newAirframe, isNewType: newType
        )
    }

    private func catchRow(_ day: String, icao: String, typecode: String? = nil, callsign: String = "SWA12") -> Catch {
        let c = Catch(icao24: icao, callsign: callsign, model: nil, manufacturer: nil,
                      photoFilename: nil, caughtAt: Self.noonUTC(day), observerLat: 37.87,
                      observerLon: -122.27, slantDistanceMeters: 2000, typecode: typecode)
        c.caughtDayKey = day
        return c
    }

    // MARK: - Season

    @Test func seasonIsDecemberForThisYearAndJanuaryForLast() {
        #expect(WrappedSeason.year(todayKey: "2026-12-01") == 2026)
        #expect(WrappedSeason.year(todayKey: "2026-12-31") == 2026)
        #expect(WrappedSeason.year(todayKey: "2027-01-01") == 2026)
        #expect(WrappedSeason.year(todayKey: "2027-01-31") == 2026)
        #expect(WrappedSeason.year(todayKey: "2027-02-01") == nil)
        #expect(WrappedSeason.year(todayKey: "2026-11-30") == nil)
        #expect(WrappedSeason.year(todayKey: "garbage") == nil)
    }

    @Test func entryPointsNeedTheMinimumCatchesInTheYear() {
        let two = [catchRow("2026-03-01", icao: "a"), catchRow("2026-04-01", icao: "b"),
                   catchRow("2025-12-31", icao: "c")]
        #expect(!WrappedSeason.hasWrapped(year: 2026, catches: two))
        let three = two + [catchRow("2026-12-21", icao: "d")]
        #expect(WrappedSeason.hasWrapped(year: 2026, catches: three))
    }

    @Test func bannerHidesOnlyForTheClosedYear() {
        #expect(WrappedPresentation.shouldShowBanner(year: 2026, dismissedYear: 0))
        #expect(!WrappedPresentation.shouldShowBanner(year: 2026, dismissedYear: 2026))
        #expect(WrappedPresentation.shouldShowBanner(year: 2027, dismissedYear: 2026))
        #expect(!WrappedPresentation.shouldShowBanner(year: nil, dismissedYear: 0))
    }

    // MARK: - Rows from the Hangar

    @Test func rowsFollowTheFrozenDayKeyNotTheTimestamp() {
        // Caught at noon UTC on Jan 1, but frozen as Dec 31 local: last year.
        let c = catchRow("2027-01-01", icao: "abc123")
        c.caughtDayKey = "2026-12-31"
        let rows = WrappedRow.rows(year: 2026, from: [c])
        #expect(rows.count == 1)
        #expect(WrappedRow.rows(year: 2027, from: [c]).isEmpty)
    }

    @Test func newMeansNewToTheWholeHangar() {
        let old = catchRow("2025-06-01", icao: "AAA111", typecode: "B738")
        let again = catchRow("2026-02-01", icao: "aaa111", typecode: "b738")
        let fresh = catchRow("2026-03-01", icao: "bbb222", typecode: "A388")
        let freshAgain = catchRow("2026-04-01", icao: "bbb222", typecode: "A388")
        let rows = WrappedRow.rows(year: 2026, from: [freshAgain, old, again, fresh])
        #expect(rows.count == 3)
        let byDay = Dictionary(uniqueKeysWithValues: rows.map { ($0.dayKey, $0) })
        #expect(byDay["2026-02-01"]?.isNewAirframe == false)
        #expect(byDay["2026-02-01"]?.isNewType == false)
        #expect(byDay["2026-03-01"]?.isNewAirframe == true)
        #expect(byDay["2026-03-01"]?.isNewType == true)
        #expect(byDay["2026-04-01"]?.isNewAirframe == false)
        #expect(byDay["2026-02-01"]?.typecode == "B738")
    }

    @Test func privateFlightsHaveNoOperator() {
        let ga = catchRow("2026-05-01", icao: "ccc333", callsign: "N172SP")
        let airline = catchRow("2026-05-02", icao: "ddd444", callsign: "UAL837")
        let rows = WrappedRow.rows(year: 2026, from: [ga, airline])
        #expect(rows.first { $0.icao24 == "ccc333" }?.operatorName == nil)
        #expect(rows.first { $0.icao24 == "ddd444" }?.operatorName != nil)
    }

    // MARK: - Build

    @Test func fewerThanTheMinimumBuildsNothing() {
        #expect(Wrapped.build(year: 2026, rows: [row("2026-01-01"), row("2026-01-02")]) == nil)
        #expect(Wrapped.build(year: 2026, rows: [row("2026-01-01"), row("2026-01-02"), row("2026-01-03")]) != nil)
    }

    @Test func countsMonthsDaysAndTheBusiestDay() throws {
        let rows = [
            row("2026-01-05"), row("2026-01-05", hour: 14), row("2026-01-06"),
            row("2026-08-14"), row("2026-08-14", hour: 9), row("2026-08-15"),
            row("2026-12-20"),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.catchCount == 7)
        #expect(w.monthCounts == [3, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 1])
        #expect(w.activeDays == 5)
        #expect(w.activeMonths == 3)
        // A tie goes to the earlier month and the earlier day.
        #expect(w.busiestMonth == 0)
        #expect(w.busiestDayKey == "2026-01-05")
        #expect(w.busiestDayCount == 2)
    }

    @Test func longestRunCrossesMonthBoundaries() {
        let days: Set<String> = ["2026-01-30", "2026-01-31", "2026-02-01", "2026-02-02",
                                 "2026-03-10", "2026-03-11"]
        #expect(Wrapped.longestRun(days) == 4)
        #expect(Wrapped.longestRun([]) == 0)
        #expect(Wrapped.longestRun(["2026-05-05"]) == 1)
    }

    @Test func boardsRankByCountThenName() throws {
        var rows: [WrappedRow] = []
        for i in 0..<4 { rows.append(row("2026-02-0\(i + 1)", typecode: "B738", typeName: "Boeing 737-800")) }
        for i in 0..<2 { rows.append(row("2026-03-0\(i + 1)", typecode: "A320", typeName: "Airbus A320", operatorName: "Alaska Airlines")) }
        for i in 0..<2 { rows.append(row("2026-04-0\(i + 1)", typecode: "A21N", typeName: nil, operatorName: nil)) }
        rows.append(row("2026-05-01", typecode: nil, typeName: nil, operatorName: "Delta Air Lines"))
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.topTypes.map(\.name) == ["Boeing 737-800", "A21N", "Airbus A320"])
        #expect(w.topTypes.first?.count == 4)
        #expect(w.types == 3)
        #expect(w.topOperators.map(\.name) == ["Southwest Airlines", "Alaska Airlines", "Delta Air Lines"])
        #expect(w.operators == 3)
        #expect(w.privateCount == 2)
    }

    @Test func boardsStopAtFive() throws {
        let rows = (1...7).map { i in
            row("2026-06-0\(i)", typecode: "T\(i)", typeName: "Type \(i)", operatorName: "Airline \(i)")
        }
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.topTypes.count == 5)
        #expect(w.topOperators.count == 5)
        #expect(w.types == 7)
    }

    @Test func tiersAndTheRarestCatch() throws {
        let rows = [
            row("2026-01-01", rarity: .common, title: "SWA1"),
            row("2026-02-01", rarity: .epic, title: "EPIC1"),
            row("2026-03-01", rarity: .epic, title: "EPIC2", photo: "x.jpg"),
            row("2026-04-01", rarity: .rare, title: "RARE1"),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.count(.common) == 1)
        #expect(w.count(.epic) == 2)
        #expect(w.aboveCommon == 3)
        #expect(w.topTier == .epic)
        // Same tier: the one with a photo wins.
        #expect(w.rarest.title == "EPIC2")
        #expect(w.firstCatch.title == "SWA1")
    }

    @Test func recordsIgnoreMissingReadings() throws {
        let rows = [
            row("2026-01-01", title: "LOW", altitude: 300, speed: 0, slant: 0),
            row("2026-01-02", title: "HIGH", altitude: 12_500, speed: 250, slant: 9000),
            row("2026-01-03", title: "NEAR", altitude: nil, speed: nil, slant: 450),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.highest?.title == "HIGH")
        #expect(w.highest?.value == 12_500)
        #expect(w.fastest?.title == "HIGH")
        #expect(w.closest?.title == "NEAR")
        #expect(w.closest?.value == 450)
    }

    @Test func noReadingsMeansNoRecords() throws {
        let rows = (1...3).map { row("2026-01-0\($0)", altitude: nil, speed: nil, slant: 0) }
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.highest == nil && w.fastest == nil && w.closest == nil)
        #expect(!WrappedPage.pages(for: w).contains(.records))
    }

    @Test func longestRouteNeedsBothEndpoints() throws {
        let airports: [String: GuessAirport] = [
            "KSFO": GuessAirport(icao: "KSFO", iata: "SFO", city: "San Francisco", lat: 37.62, lon: -122.38,
                                 continent: "NA", major: true),
            "YSSY": GuessAirport(icao: "YSSY", iata: "SYD", city: "Sydney", lat: -33.95, lon: 151.18,
                                 continent: "OC", major: true),
            "KLAX": GuessAirport(icao: "KLAX", iata: "LAX", city: "Los Angeles", lat: 33.94, lon: -118.41,
                                 continent: "NA", major: true),
        ]
        let rows = [
            row("2026-01-01", title: "SHORT", origin: "KLAX", dest: "KSFO"),
            row("2026-01-02", title: "QFA73", origin: "YSSY", dest: "ksfo"),
            row("2026-01-03", title: "HALF", origin: "KSFO", dest: "EGLL"),
            row("2026-01-04", title: "LOOP", origin: "KSFO", dest: "KSFO"),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows, airports: airports))
        let route = try #require(w.longestRoute)
        #expect(route.title == "QFA73")
        #expect(route.from == "SYD" && route.to == "SFO")
        #expect(route.meters > 11_000_000 && route.meters < 12_500_000)
        // Every endpoint counts toward airports, resolved or not.
        #expect(w.airports == 4)
    }

    @Test func countriesKeepFirstSeenOrderAndPlacesRank() throws {
        let rows = [
            row("2026-01-01", country: "US", place: "Berkeley, CA"),
            row("2026-01-02", country: "ID", place: "Canggu"),
            row("2026-01-03", country: "US", place: "Berkeley, CA"),
            row("2026-01-04", country: " ", place: nil),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.countries == ["US", "ID"])
        #expect(w.places == 2)
        #expect(w.topPlace?.name == "Berkeley, CA")
        #expect(w.topPlace?.count == 2)
    }

    @Test func newCountsComeFromTheRows() throws {
        let rows = [
            row("2026-01-01", newAirframe: true, newType: true),
            row("2026-01-02", newAirframe: false, newType: false),
            row("2026-01-03", newAirframe: true, newType: false),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.newAirframes == 2)
        #expect(w.newTypes == 1)
        #expect(w.points == 30)
    }

    // MARK: - Review fixes

    @Test func aMultiCatchPressCountsANewTypeOnce() throws {
        // Every plane of one press shares a caughtAt, so both rows are
        // "first of type"; the year still has one new type.
        let press = Self.noonUTC("2026-03-01")
        var a = row("2026-03-01", icao: "aaa111", typecode: "E75L", newType: true)
        var b = row("2026-03-01", icao: "bbb222", typecode: "E75L", newType: true)
        a.caughtAt = press; b.caughtAt = press
        let w = try #require(Wrapped.build(year: 2026, rows: [a, b, row("2026-03-02", icao: "aaa111", newAirframe: false)]))
        #expect(w.newTypes == 1)
        #expect(w.newAirframes == 2)
    }

    @Test func typesSharingANameShareARow() throws {
        let rows = [
            row("2026-01-01", typecode: "E75L", typeName: "Embraer 175"),
            row("2026-01-02", typecode: "E75S", typeName: "Embraer 175"),
            row("2026-01-03", typecode: "E75L", typeName: "Embraer 175"),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.topTypes.count == 1)
        #expect(w.topTypes.first?.count == 3)
        #expect(w.topTypes.first?.code == "E75L")
        // Still two designators caught.
        #expect(w.types == 2)
    }

    @Test func anOperatorKeepsItsFirstCode() throws {
        let rows = [
            row("2026-01-01", title: "SWA1598"),
            row("2026-01-02", title: "N8710M"),
            row("2026-01-03", title: "N8711M"),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.topOperators.first?.code == "SWA")
    }

    @Test func countryNamesFoldIntoTheirCodes() {
        #expect(Wrapped.countryKey("United States") == "US")
        #expect(Wrapped.countryKey("us") == "US")
        #expect(Wrapped.countryKey("  ") == nil)
        #expect(Wrapped.countryKey("Atlantis") == "Atlantis")
    }

    @Test func catchesElsewhereIgnoreRowsWithNoPlace() throws {
        let rows = [
            row("2026-01-01", place: "Berkeley, CA"),
            row("2026-01-02", place: "Berkeley, CA"),
            row("2026-01-03", place: "Oakland, CA"),
            row("2026-01-04", place: nil),
            row("2026-01-05", place: nil),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        #expect(w.placedCount == 3)
        #expect(w.awayFromTopPlace == 1)
    }

    // MARK: - Pages

    @Test func pagesSkipWhatTheYearHasNothingFor() throws {
        // One month, no routes, no airlines, no places, no records.
        let rows = (1...3).map { row("2026-07-0\($0)", operatorName: nil, slant: 0) }
        let w = try #require(Wrapped.build(year: 2026, rows: rows))
        let pages = WrappedPage.pages(for: w)
        #expect(pages.first == .cover)
        #expect(pages.last == .pass)
        #expect(!pages.contains(.months))
        #expect(!pages.contains(.airlines))
        #expect(!pages.contains(.route))
        #expect(!pages.contains(.places))
        #expect(!pages.contains(.records))
        #expect(pages.contains(.rarest) && pages.contains(.tiers) && pages.contains(.types))
    }

    @Test func aFullYearGetsEveryPage() throws {
        let airports: [String: GuessAirport] = [
            "KSFO": GuessAirport(icao: "KSFO", iata: "SFO", city: "San Francisco", lat: 37.62, lon: -122.38,
                                 continent: "NA", major: true),
            "KJFK": GuessAirport(icao: "KJFK", iata: "JFK", city: "New York", lat: 40.64, lon: -73.78,
                                 continent: "NA", major: true),
        ]
        let rows = [
            row("2026-01-01", origin: "KSFO", dest: "KJFK", altitude: 10_000, country: "US"),
            row("2026-05-01", rarity: .rare),
            row("2026-09-01", place: "Oakland, CA"),
        ]
        let w = try #require(Wrapped.build(year: 2026, rows: rows, airports: airports))
        #expect(WrappedPage.pages(for: w) == WrappedPage.allCases)
        #expect(WrappedPage.pages(for: nil) == [.cover])
    }
}
