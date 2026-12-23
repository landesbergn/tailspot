//
//  YearWrappedTests.swift
//  TailspotTests
//
//  Pins what Tailspot Wrapped says about a year (YearWrapped.swift), when it
//  appears, and how the lights are laid out. Every row sets its own day key
//  and every build passes a zone, so nothing here depends on the wall clock.
//

import Testing
import Foundation
import CoreGraphics
@testable import Tailspot

@Suite("YearWrapped")
@MainActor
struct YearWrappedTests {

    private static func at(_ key: String, _ hour: Double) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        let p = key.split(separator: "-").compactMap { Int($0) }
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))!
            .addingTimeInterval(hour * 3600)
    }

    private func mk(_ day: String, _ icao: String, hour: Double = 12, typecode: String? = "B738",
                    altitude: Double? = nil, slant: Double = 0, speed: Double? = nil,
                    from: String? = nil, to: String? = nil, lat: Double = 0, lon: Double = 0,
                    pose: (heading: Double, elevation: Double)? = nil) -> Catch {
        let c = Catch(
            icao24: icao, callsign: nil, model: nil, manufacturer: nil, photoFilename: nil,
            caughtAt: Self.at(day, hour), observerLat: lat, observerLon: lon,
            slantDistanceMeters: slant, registration: "N\(icao)", typecode: typecode,
            altitudeMeters: altitude, velocityMps: speed, originIcao: from, destIcao: to)
        c.caughtDayKey = day
        if let pose {
            c.captureDiagnosticsJSON = CatchCaptureDiagnostics(
                headingDeg: pose.heading, cameraElevationDeg: pose.elevation).jsonString()
        }
        return c
    }

    private func build(_ rows: [Catch], today: String = "2026-12-23") -> YearWrapped? {
        YearWrapped.build(year: 2026, rows: rows, now: Self.at(today, 12), timeZone: .gmt)
    }

    private func copy(_ page: YearWrapped.Page, _ w: YearWrapped, perLight: Int = 1) -> WrappedCopy {
        WrappedCopy(page, w, units: .localized(for: Locale(identifier: "en_US")), planesPerLight: perLight, locale: Locale(identifier: "en_US"))
    }

    // MARK: Season

    @Test("In season from December 15 to January 31, about the right year")
    func season() {
        #expect(YearWrappedSeason.year(todayKey: "2026-12-14") == nil)
        #expect(YearWrappedSeason.year(todayKey: "2026-12-15") == 2026)
        #expect(YearWrappedSeason.year(todayKey: "2026-12-31") == 2026)
        #expect(YearWrappedSeason.year(todayKey: "2027-01-01") == 2026)
        #expect(YearWrappedSeason.year(todayKey: "2027-01-31") == 2026)
        #expect(YearWrappedSeason.year(todayKey: "2027-02-01") == nil)
        #expect(YearWrappedSeason.year(todayKey: "") == nil)
    }

    // MARK: Counting

    @Test("Only the year's catches count, and none means no Wrapped")
    func yearOnly() throws {
        #expect(build([]) == nil)
        #expect(build([mk("2025-12-31", "a1"), mk("2027-01-01", "a2")]) == nil)
        let w = try #require(build([mk("2025-12-31", "a1"), mk("2026-01-01", "a2"), mk("2026-12-23", "a3")]))
        #expect(w.planeCount == 2)
        #expect(w.firstDayKey == "2026-01-01")
    }

    @Test("A plane caught again is one light, whatever case its id is in")
    func distinctPlanes() throws {
        let w = try #require(build([
            mk("2026-03-01", "abc"), mk("2026-03-01", "ABC", hour: 13),
            mk("2026-04-02", "abc"), mk("2026-04-02", "def"),
        ]))
        #expect(w.planeCount == 2)
        #expect(w.daysOut == 2)
        #expect(w.monthCounts[2] == 1)
        #expect(w.monthCounts[3] == 1)
    }

    @Test("The best day has the most different planes, not the most catches")
    func bestDay() throws {
        let w = try #require(build([
            mk("2026-05-01", "a1", hour: 9), mk("2026-05-01", "a1", hour: 10),
            mk("2026-05-01", "a1", hour: 11), mk("2026-05-01", "a2", hour: 12),
            mk("2026-06-01", "b2", hour: 15), mk("2026-06-01", "b1", hour: 14), mk("2026-06-01", "b3", hour: 16),
        ]))
        let day = try #require(w.bestDay)
        #expect(day.dayKey == "2026-06-01")
        #expect(day.entries.map(\.title) == ["Nb1", "Nb2", "Nb3"])
    }

    @Test("A regular needs three different days")
    func friend() throws {
        let twice = [mk("2026-05-01", "a1"), mk("2026-05-01", "a1", hour: 13), mk("2026-05-02", "a1")]
        #expect(try #require(build(twice)).friend == nil)
        let w = try #require(build(twice + [mk("2026-07-09", "a1")]))
        #expect(w.friend?.dayKeys == ["2026-05-01", "2026-05-02", "2026-07-09"])
        #expect(copy(.friend, w).sub.hasSuffix("caught on 3 different days from May 1 to July 9."))
    }

    @Test("The busiest window wraps past midnight")
    func peakWindow() {
        let night = YearWrapped.peakWindow(hours: [23.5, 0.2, 1.1, 12])
        #expect(night.start == 23)
        #expect(night.count == 3)
        #expect(WrappedCopy.persona(peakHour: 23) == "You're a night owl.")
        #expect(YearWrapped.peakWindow(hours: [16, 16.5, 17]).start == 15)
        #expect(WrappedSky.inWindow(0.5, start: 23))
        #expect(!WrappedSky.inWindow(2.5, start: 23))
    }

    @Test("A catch made far from the phone's zone reads in the local hour there")
    func tripHours() {
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        // 08:00 UTC: midnight in California, 4 PM in Bali.
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 8, lat: -8.7, lon: 115.2), timeZone: pacific) == (16, true))
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 8, lat: 37.9, lon: -122.3), timeZone: pacific) == (0, false))
        // New York is three hours over, in winter and in summer.
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 17, lat: 40.7, lon: -74), timeZone: pacific) == (12, true))
        #expect(YearWrapped.localHour(mk("2026-07-10", "a", hour: 17, lat: 40.7, lon: -74), timeZone: pacific).inferred)
        // Spain's clock is far from the sun but right.
        let madrid = TimeZone(identifier: "Europe/Madrid")!
        #expect(YearWrapped.localHour(mk("2026-07-10", "a", hour: 10, lat: 42.2, lon: -8.7), timeZone: madrid) == (12, false))
        // No position saved: the phone's zone is all there is.
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 8), timeZone: pacific) == (0, false))
    }

    @Test("Routes are distinct pairs; a half-known one adds an airport, not a line")
    func routes() throws {
        let w = try #require(build([
            mk("2026-03-01", "a1", from: "KSFO", to: "KJFK"), mk("2026-03-01", "a2", from: "KSFO", to: "KJFK"),
            mk("2026-03-01", "a3", from: "KSFO", to: "KLAX"), mk("2026-03-01", "a4", from: "KSEA"),
            mk("2026-03-01", "a5", from: "KSFO", to: "KSFO"),
        ]))
        #expect(w.routes.count == 2)
        #expect(w.airportCount == 4)
        #expect(w.longestRoute?.to.code == "JFK")
    }

    @Test("Records skip rows with no real distance or a broken speed")
    func records() throws {
        let w = try #require(build([
            mk("2026-03-01", "a1", altitude: 3000, slant: 5000, speed: 200),
            mk("2026-03-01", "a2", altitude: 12_000, slant: 0, speed: 250),      // restored row
            mk("2026-03-01", "a3", altitude: 2000, slant: 9000, speed: 5000),    // broken speed
        ]))
        #expect(w.highest.map { w.lights[$0.light].id } == "a1")
        #expect(w.fastest.map { w.lights[$0.light].id } == "a1")
        #expect(w.farthest.map { w.lights[$0.light].id } == "a3")
        #expect(w.lights[0].groundMeters == 4000)
    }

    @Test("A plane holding two records from different days keeps both places")
    func splitRecords() throws {
        let w = try #require(build([
            mk("2026-05-01", "a1", altitude: 3000, slant: 50_000, speed: 100),
            mk("2026-08-01", "a1", altitude: 12_000, slant: 13_000, speed: 90),
            mk("2026-08-01", "a2", altitude: 2000, slant: 3000, speed: 50),
        ]))
        #expect(w.farthest?.light == w.highest?.light)
        #expect(w.farthest?.altitudeMeters == 3000)
        #expect(w.highest?.altitudeMeters == 12_000)
        #expect((w.farthest?.groundMeters ?? 0) > 49_000)
    }

    @Test("The best day names its rarest planes, in the order they came")
    func bestDayList() throws {
        let rows = (0..<12).map { mk("2026-04-10", "a\($0)", hour: Double($0), typecode: $0 == 11 ? "B52" : "B738") }
        let day = try #require(build(rows)?.bestDay)
        #expect(day.entries.count == 12)
        #expect(day.listed.map(\.title) == ["Na0", "Na1", "Na2", "Na3", "Na4", "Na5", "Na11"])
    }

    @Test("With nothing but commons, the star is the first catch and says so")
    func allCommon() throws {
        let w = try #require(build((0..<6).map { mk("2026-0\($0 + 2)-01", "a\($0)", typecode: "B738") }))
        #expect(w.star.isFirstCatch)
        #expect(w.lights[w.star.light].id == "a0")
        #expect(copy(.star, w).eyebrow == "FIRST CATCH OF THE YEAR")
        #expect(YearWrappedPoster.starLabel(w) == "First catch of the year")
    }

    @Test("The catch of the year is the rarest")
    func star() throws {
        let w = try #require(build([mk("2026-03-01", "a1"), mk("2026-09-01", "a2", typecode: "B52"), mk("2026-10-01", "a3")]))
        #expect(w.lights[w.star.light].id == "a2")
        #expect(w.star.rarity == .legendary)
        #expect(!w.star.isFirstCatch)
    }

    // MARK: Directions

    @Test("A light sits where the plane was, else where the phone pointed, else nowhere")
    func skyPoint() throws {
        #expect(YearWrapped.skyPoint(mk("2026-03-01", "a")) == nil)
        let aimed = try #require(YearWrapped.skyPoint(mk("2026-03-01", "a", pose: (-10, 100))))
        #expect(aimed == .init(bearing: 350, elevation: 90))

        let c = mk("2026-03-01", "a", lat: 37, lon: -122)
        var d = CatchCaptureDiagnostics(headingDeg: 200, cameraElevationDeg: 5)
        d.aircraftLat = 37.09; d.aircraftLon = -122; d.aircraftAltitudeMeters = 10_000
        c.captureDiagnosticsJSON = d.jsonString()
        let real = try #require(YearWrapped.skyPoint(c))
        #expect(abs(real.bearing) < 0.5 || abs(real.bearing - 360) < 0.5)
        #expect(abs(real.elevation - 45) < 1)

        // Seen from high ground: the aim corrects the height.
        d.cameraElevationDeg = 36; d.targetOffsetDeg = 1
        c.captureDiagnosticsJSON = d.jsonString()
        #expect(YearWrapped.skyPoint(c)?.elevation == 39)
    }

    @Test("Too few directions: laid out by order, with no compass words")
    func fewDirections() throws {
        let rows = (0..<30).map { mk("2026-03-01", "a\($0)", hour: Double($0) / 3, pose: $0 < 2 ? (90, 30) : nil) }
        let w = try #require(build(rows))
        #expect(!w.chartsDirections)
        #expect(copy(.sky, w).sub == "Your first catch is in the middle, your latest at the edge.")
        #expect(!YearWrappedPoster.caption(w).contains("where I saw it"))
        let some = try #require(build((0..<30).map { mk("2026-03-01", "a\($0)", pose: $0 < 12 ? (90, 30) : nil) }))
        #expect(!some.chartsDirections)
        let most = try #require(build((0..<30).map { mk("2026-03-01", "a\($0)", pose: $0 < 20 ? (90, 30) : nil) }))
        #expect(most.chartsDirections)
        #expect(copy(.sky, most).sub.hasSuffix("Lights outside it have no saved direction."))
        #expect(YearWrappedPoster.caption(most).contains("Inside the ring: where I saw it."))
    }

    @Test("Chart: zenith in the middle, north up, east to the right; unknown outside the rim")
    func dome() {
        let d = WrappedDome(center: CGPoint(x: 100, y: 100), radius: 90)
        func near(_ p: CGPoint, _ x: CGFloat, _ y: CGFloat) -> Bool { hypot(p.x - x, p.y - y) < 0.01 }
        #expect(near(d.point(.init(bearing: 200, elevation: 90)), 100, 100))
        #expect(near(d.point(.init(bearing: 0, elevation: 0)), 100, 10))
        #expect(near(d.point(.init(bearing: 90, elevation: 0)), 190, 100))
    }

    @Test("The constellation joins every plane of the best day once")
    func constellation() throws {
        func day(_ n: Int) -> [Catch] {
            (0..<n).map { mk("2026-04-10", "a\($0)", hour: Double($0), pose: (Double($0) * 40, 30)) }
        }
        let w = try #require(build(day(8)))
        #expect(WrappedDome.constellation(w, among: Set(0..<8)).count == 7)
        #expect(WrappedDome.constellation(w, among: Set(0..<4)).isEmpty)
        let few = try #require(build(day(4)))
        #expect(WrappedDome.constellation(few, among: Set(0..<4)).isEmpty)
    }

    // MARK: Pages and words

    @Test("One catch still tells a story, in the singular")
    func oneCatch() throws {
        let w = try #require(build([mk("2026-08-03", "a1")]))
        #expect(w.pages == [.cover, .star, .sky])
        for page in w.pages {
            let c = copy(page, w)
            #expect(!c.head.contains("1 planes") && !c.sub.contains("1 planes"))
            #expect(!c.head.isEmpty && !c.sub.isEmpty)
        }
        #expect(copy(.cover, w).head == "This light is a plane you caught.")
        #expect(YearWrappedPoster.caption(w).hasPrefix("This light is"))
        #expect(YearWrappedPoster.message(w).contains("1 plane caught"))
    }

    @Test("The count is \"so far\" until the last day of the year")
    func soFar() throws {
        let rows = [mk("2026-08-03", "a1"), mk("2026-08-04", "a2")]
        #expect(copy(.count, try #require(build(rows, today: "2026-12-30"))).eyebrow == "THE COUNT SO FAR")
        #expect(copy(.count, try #require(build(rows, today: "2026-12-31"))).eyebrow == "THE COUNT")
        #expect(copy(.count, try #require(build(rows, today: "2027-01-09"))).eyebrow == "THE COUNT")
    }

    @Test("Hours and months read right on other clocks and calendars")
    func locales() {
        #expect(YearWrappedDates.hour(16, locale: Locale(identifier: "en_GB")) == "16:00")
        #expect(YearWrappedDates.hour(16, locale: Locale(identifier: "en_US")).hasSuffix("PM"))
        #expect(YearWrappedDates.month(10, locale: Locale(identifier: "en_SA")) == "October")
        #expect(YearWrappedDates.day("2026-10-10", locale: Locale(identifier: "en_US@calendar=islamic")) == "October 10")
    }

    @Test("Tied months and tied types name no winner")
    func ties() throws {
        let rows = (0..<8).map { mk($0 < 4 ? "2026-03-01" : "2026-04-01", "a\($0)", typecode: $0 % 2 == 0 ? "B738" : "A320") }
        let w = try #require(build(rows))
        #expect(copy(.months, w).head == "Your sky filled up month by month.")
        #expect(copy(.types, w).sub == "No favorites yet.")
    }

    // MARK: Lights

    @Test("Past the cap the sky is a sample that keeps every light a page points at")
    func sample() throws {
        let w = YearWrappedSample.year(planes: 4000)
        let shown = WrappedSky.sample(w)
        #expect(shown.count <= WrappedSky.cap + 20)
        #expect(Set(shown).count == shown.count)
        #expect(shown.contains(w.star.light))
        for r in [w.highest, w.fastest, w.farthest].compactMap({ $0 }) { #expect(shown.contains(r.light)) }
        #expect(copy(.cover, w, perLight: 4).sub.contains("about 4"))
    }

    @Test("Every page gives every light a finite place", arguments: [1, 2, 7, 312, 4000])
    func layouts(planes: Int) {
        let w = YearWrappedSample.year(planes: planes)
        for size in [CGSize(width: 375, height: 667), CGSize(width: 440, height: 956)] {
            let sky = WrappedSky(w, stage: WrappedStage(size: size, safeTop: 20, safeBottom: 0))
            for page in w.pages {
                let spots = sky.spots(page)
                #expect(spots.count == sky.shown.count)
                #expect(spots.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.r.isFinite && $0.r >= 0 && $0.a >= 0 && $0.a <= 1 })
            }
        }
    }

    @Test("A light keeps its place from launch to launch")
    func stableSeeds() {
        let s = YearWrapped.seeds("a1b2c3")
        #expect(s == YearWrapped.seeds("a1b2c3"))
        #expect(s != YearWrapped.seeds("a1b2c4"))
        #expect((0..<1).contains(s.0) && (0..<1).contains(s.1))
    }

    @Test("The largest Hangar builds within a couple of seconds")
    func bigHangar() {
        let rows = YearWrappedSample.rows(planes: 22_000)
        let t = ContinuousClock().measure { _ = build(rows) }
        #expect(t < .seconds(20))   // a loose ceiling: CI is slow, a quadratic pass is slower
    }

    // MARK: Touch

    @Test("Touches: tap, hold, swipes")
    func touch() {
        let p = CGPoint(x: 40, y: 50)
        func t(_ w: CGFloat, _ h: CGFloat, _ held: Double = 0.1) -> WrappedTouch {
            .classify(translation: CGSize(width: w, height: h), start: p, held: held)
        }
        #expect(t(2, 3) == .tap(p))
        #expect(t(2, 3, 0.8) == .none)      // a hold pauses, and letting go stays
        #expect(t(-90, 10) == .swipeLeft)
        #expect(t(90, 10) == .swipeRight)
        #expect(t(10, 160) == .swipeDown)
        #expect(t(20, 30) == .none)
    }
}
