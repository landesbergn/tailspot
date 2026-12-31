//
//  YearWrappedTests.swift
//  TailspotTests
//
//  Pins what Tailspot Wrapped says about a year (YearWrapped.swift), when it
//  appears, and that every page draws. Every row sets its own day key
//  and every build passes a zone, so nothing here depends on the wall clock.
//

import Testing
import SwiftUI
import Foundation
import CoreGraphics
import SwiftData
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
                    place: String? = nil, photo: String? = nil) -> Catch {
        let c = Catch(
            icao24: icao, callsign: nil, model: nil, manufacturer: nil, photoFilename: photo,
            caughtAt: Self.at(day, hour), observerLat: lat, observerLon: lon,
            slantDistanceMeters: slant, registration: "N\(icao)", typecode: typecode,
            altitudeMeters: altitude, velocityMps: speed, originIcao: from, destIcao: to, placeName: place)
        c.caughtDayKey = day
        return c
    }

    private func build(_ rows: [Catch]) -> YearWrapped? {
        YearWrapped.build(year: 2026, rows: rows, timeZone: .gmt)
    }

    nonisolated private static let us = DisplayUnits(altitude: .feet, speed: .mph, distance: .miles)

    private func story(_ w: YearWrapped, units: DisplayUnits = us) -> WrappedStory {
        WrappedStory(w, units: units, handle: "noah", media: WrappedMedia(), locale: Locale(identifier: "en_US"))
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
        #expect(w.points.first == .init(day: 0, total: 1))
    }

    @Test("A plane caught again counts once, whatever case its id is in")
    func distinctPlanes() throws {
        let w = try #require(build([
            mk("2026-03-01", "abc"), mk("2026-03-01", "ABC", hour: 13),
            mk("2026-04-02", "abc"), mk("2026-04-02", "def"),
        ]))
        #expect(w.planeCount == 2)
        #expect(w.daysOut == 2)
        #expect(w.points.map(\.total) == [1, 2])
    }

    @Test("The best day has the most different planes, not the most catches")
    func bestDay() throws {
        let w = try #require(build([
            mk("2026-05-01", "a1", hour: 9), mk("2026-05-01", "a1", hour: 10),
            mk("2026-05-01", "a1", hour: 11), mk("2026-05-01", "a2", hour: 12),
            mk("2026-06-01", "b2", hour: 15), mk("2026-06-01", "b1", hour: 14), mk("2026-06-01", "b3", hour: 16),
        ]))
        #expect(w.bestDay == .init(day: 151, dayKey: "2026-06-01", planes: 3))
    }

    @Test("A catch made far from the phone's zone reads in the local hour there")
    func tripHours() {
        let pacific = TimeZone(identifier: "America/Los_Angeles")!
        // 08:00 UTC: midnight in California, 4 PM in Bali.
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 8, lat: -8.7, lon: 115.2), timeZone: pacific) == 16)
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 8, lat: 37.9, lon: -122.3), timeZone: pacific) == 0)
        // New York is three hours over, in winter and in summer.
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 17, lat: 40.7, lon: -74), timeZone: pacific) == 12)
        #expect(YearWrapped.localHour(mk("2026-07-10", "a", hour: 17, lat: 40.7, lon: -74), timeZone: pacific) == 13)
        // Spain's clock is far from the sun but right.
        let madrid = TimeZone(identifier: "Europe/Madrid")!
        #expect(YearWrapped.localHour(mk("2026-07-10", "a", hour: 10, lat: 42.2, lon: -8.7), timeZone: madrid) == 12)
        // No position saved: the phone's zone is all there is.
        #expect(YearWrapped.localHour(mk("2026-01-10", "a", hour: 8), timeZone: pacific) == 0)
    }

    @Test("Routes are distinct pairs; a half-known one counts for nothing")
    func routes() throws {
        let w = try #require(build([
            mk("2026-03-01", "a1", from: "KSFO", to: "KJFK"), mk("2026-03-01", "a2", from: "KSFO", to: "KJFK"),
            mk("2026-03-01", "a3", from: "KSFO", to: "KLAX"), mk("2026-03-01", "a4", from: "KSEA"),
            mk("2026-03-01", "a5", from: "KSFO", to: "KSFO"),
        ]))
        #expect(w.routeCount == 2)
        #expect(w.longestRoute?.to.code == "JFK")
    }

    @Test("Stops strung together can't be the longest route")
    func impossibleRoutes() throws {
        let sane = mk("2026-03-01", "a1", typecode: "A359", from: "WSSS", to: "KJFK")
        let freighter = mk("2026-03-01", "a2", typecode: "B748", from: "VHHH", to: "KMIA")      // 8,900 mi
        let tooFar = mk("2026-03-01", "a3", typecode: "B77W", from: "WSSS", to: "MMMX")         // 10,300 mi
        #expect(try #require(build([sane, freighter, tooFar])).longestRoute?.flight == "Na1")
        #expect(try #require(build([freighter, tooFar])).longestRoute == nil)
    }

    @Test("Records skip rows with no real distance or a broken speed")
    func records() throws {
        let w = try #require(build([
            mk("2026-03-01", "a1", altitude: 3000, slant: 5000, speed: 200),
            mk("2026-03-01", "a2", altitude: 12_000, slant: 0, speed: 250),      // restored row
            mk("2026-03-01", "a3", altitude: 2000, slant: 9000, speed: 5000),    // broken speed
        ]))
        #expect(w.highest?.ref.plane == "a2")
        #expect(w.fastest?.ref.plane == "a2")
        #expect(w.farthest?.ref.plane == "a3")
    }

    @Test("Places: one town written three ways is one stamp, most planes first")
    func stamps() throws {
        let w = try #require(build([
            mk("2026-05-01", "a1", place: "Reno, NV"),
            mk("2026-05-02", "a2", place: "Berkeley, CA"), mk("2026-05-03", "a3", place: "Berkeley, CA, United States"),
            mk("2026-05-04", "a2", place: "Berkeley"), mk("2026-05-05", "a4", place: " "),
        ]))
        #expect(w.stamps == [.init(place: "Berkeley", firstDayKey: "2026-05-02", planes: 2),
                             .init(place: "Reno", firstDayKey: "2026-05-01", planes: 1)])
        #expect(w.placeCount == 2)
    }

    @Test("The longest run of days needs three, and the first one wins a tie")
    func streak() {
        #expect(YearWrapped.streak([1, 2, 4, 5]) == nil)
        #expect(YearWrapped.streak([1, 2, 3, 9, 10, 11]) == .init(first: 1, last: 3))
        #expect(YearWrapped.streak([0, 5, 6, 7, 8, 364]) == .init(first: 5, last: 8))
        #expect(YearWrapped.streak([]) == nil)
    }

    @Test("Day numbers and weekdays, leap years included")
    func calendar() {
        let y = YearWrappedCalendar(year: 2026)
        #expect(y.firstWeekday == 4)      // Thursday
        #expect(y.dayCount == 365)
        #expect(y.day("2026-12-31") == 364)
        #expect(y.key(364) == "2026-12-31")
        #expect(y.day("2025-12-31") == nil)
        let leap = YearWrappedCalendar(year: 2028)
        #expect(leap.firstWeekday == 6)   // Saturday
        #expect(leap.day("2028-03-01") == 60)
        #expect(leap.key(59) == "2028-02-29")
        #expect(leap.key(365) == "2028-12-31")
    }

    // MARK: Catch of the year

    @Test("Picks are different planes with a reason each, the rarest first")
    func picks() throws {
        let w = try #require(build([
            mk("2026-03-01", "a1", altitude: 3000, slant: 5000, speed: 200),
            mk("2026-09-01", "a2", typecode: "B52", altitude: 9000, slant: 20_000, speed: 230),
            mk("2026-10-01", "a3", typecode: "P51", altitude: 500, slant: 900, speed: 90),
            mk("2026-10-02", "a4", typecode: "A388", altitude: 11_000, slant: 60_000, speed: 260),
        ]))
        #expect(w.picks.first?.ref.plane == "a2")
        #expect(w.picks.first?.seal == "Rarest")
        #expect(w.picks.contains { $0.ref.plane == "a3" })
        #expect(w.picks.count <= 5)
        #expect(Set(w.picks.map(\.ref.plane)).count == w.picks.count)
    }

    @Test("Once two planes have photos, only planes with photos are suggested")
    func picksWithPhotos() throws {
        let w = try #require(build([
            mk("2026-03-01", "a1", typecode: "B52"), mk("2026-03-02", "a2", photo: "x.jpg"), mk("2026-03-03", "a3", slant: 900, photo: "y.jpg"),
        ]))
        #expect(!w.picks.contains { $0.ref.plane == "a1" })
        #expect(w.planes.count == 3)      // still there under "Choose from all"
    }

    @Test("A claim on a card is true of the whole year, not only of the photographed planes")
    func honestPicks() throws {
        // a1 is the rarest, first and highest, but its photo is gone (a restored Hangar).
        let w = try #require(build([
            mk("2026-01-05", "a1", typecode: "B52", altitude: 12_000),
            mk("2026-12-01", "a2", altitude: 3000, slant: 900, place: "Berkeley, CA", photo: "x.jpg"),
            mk("2026-12-02", "a3", altitude: 2000, slant: 5000, photo: "y.jpg"),
        ]))
        let said = Dictionary(uniqueKeysWithValues: w.picks.map { ($0.reason, $0.ref.plane) })
        #expect(said["Your rarest"] == nil && said["Your first of the year"] == nil && said["Your highest"] == nil)
        #expect(said["Your closest"] == "a2")
        #expect(Set(w.picks.map(\.ref.plane)) == ["a2", "a3"])
    }

    @Test("Two towns with one name are two places")
    func sameName() throws {
        let w = try #require(build([
            mk("2026-05-02", "a1", place: "Portland, OR"), mk("2026-05-03", "a2", place: "Portland, ME"),
        ]))
        #expect(w.placeCount == 2)
        #expect(w.stamps.map(\.place) == ["Portland", "Portland"])
    }

    @Test("A tapped invite closes Wrapped before it opens anything")
    func invite() {
        #expect(ChallengeInvitePresentation.plan(sheetOpen: nil, covered: true) == .dismissThenPresent)
        #expect(ChallengeInvitePresentation.plan(sheetOpen: nil) == .presentNow)
    }

    @Test("The big count is drawn whatever digits the phone uses")
    func digits() {
        let arabic = 12_408.formatted(.number.locale(Locale(identifier: "en_US@numbers=arab")))
        #expect(!arabic.contains("1"))
        for c in arabic { #expect(!WrappedDigits.glyph(c).path.boundingRect.isEmpty) }
        // French "12 408" must not turn into "12,408".
        #expect(WrappedDigits.glyph("\u{202F}").path.isEmpty)
        #expect(WrappedDigits.glyph("٧").advance == WrappedDigits.glyph("7").advance)
    }

    @Test("The camera banner waits for a few catches in the year it is about")
    func banner() throws {
        let box = try ModelContainer(for: Catch.self, configurations: .init(isStoredInMemoryOnly: true))
        TestContainerRetention.retain(box)
        for (day, plane) in [("2025-06-01", "a1"), ("2026-06-01", "a2"), ("2026-06-02", "a3")] { box.mainContext.insert(mk(day, plane)) }
        try box.mainContext.save()
        #expect(!YearWrappedBanner.enough(in: 2026, box.mainContext))
        box.mainContext.insert(mk("2026-06-03", "a4"))
        try box.mainContext.save()
        #expect(YearWrappedBanner.enough(in: 2026, box.mainContext))
        #expect(!YearWrappedBanner.enough(in: 2025, box.mainContext))
    }

    // MARK: Drawing

    @Test("Text is outlined in any script, and a counter doesn't change width")
    func outlines() {
        for s in ["722 planes", "東京", "القاهرة", "São Paulo"] {
            let line = WrappedLines.line(s, WrappedFont.display(40))
            #expect(!line.path.isEmpty && line.width > 20, "\(s)")
            #expect(abs(line.path.boundingRect.width - line.width) < 14, "\(s)")
        }
        #expect(WrappedLines.line("1", WrappedFont.mono(20)).width == WrappedLines.line("8", WrappedFont.mono(20)).width)
        #expect(WrappedLines.line("1,000", WrappedFont.mono(20)).width < WrappedLines.line("10000", WrappedFont.mono(20)).width)
    }

    @Test("The gentle ease starts at 0, ends at 1, and never lurches")
    func soft() {
        #expect(WrappedMotion.soft(-1) == 0 && WrappedMotion.soft(0) == 0)
        #expect(abs(WrappedMotion.soft(1) - 1) < 1e-9 && abs(WrappedMotion.soft(2) - 1) < 1e-9)
        let v = stride(from: 0.0, through: 1, by: 0.01).map(WrappedMotion.soft)
        let steps = zip(v, v.dropFirst()).map { $1 - $0 }
        #expect(steps.allSatisfy { $0 >= 0 && $0 < 0.0135 })
        #expect(zip(steps, steps.dropFirst()).allSatisfy { abs($1 - $0) < 0.001 })
    }

    @Test("A page stops its clock only after its last tap on the phone")
    func rests() {
        let s = story(YearWrappedSample.year(planes: 722))
        for page in s.wrapped.pages {
            guard let rest = s.rest(page) else { continue }
            #expect(rest >= s.length(page), "\(page)")
            #expect(s.beats(page).allSatisfy { $0.at < rest }, "\(page)")
        }
    }

    // MARK: Pages and words

    @Test("One catch still tells a story, in the singular")
    func oneCatch() throws {
        let w = try #require(build([mk("2026-08-03", "a1")]))
        #expect(w.pages == [.runway, .result, .end])
        #expect(story(w).spoken(.runway) == "1 plane caught in 2026.")
        #expect(YearWrappedShare.message(.end, story(w)).contains("1 plane with"))
    }

    @Test("A full year shows every page, in order")
    func fullYear() {
        #expect(YearWrappedSample.year(planes: 722).pages == YearWrapped.Page.allCases)
    }

    @Test("The runway counts up to the total and never repeats it")
    func milestones() {
        #expect(WrappedStory.milestones(1) == [1])
        #expect(WrappedStory.milestones(5) == [1, 2, 3, 4, 5])
        for n in [9, 10, 11, 99, 100, 101, 722, 12_408, 100_000] {
            let m = WrappedStory.milestones(n)
            #expect(m.last == n)
            #expect(zip(m, m.dropFirst()).allSatisfy { $0 < $1 })
            #expect(m.count <= 12)
        }
    }

    @Test("Headlines use the user's units")
    func units() throws {
        let w = try #require(build([mk("2026-03-01", "a1", altitude: 12_000, slant: 32_187, speed: 250)]))
        #expect(story(w).headline(.highest)[1] == "39,370 feet")
        #expect(story(w).headline(.fastest)[1] == "559 mph")
        #expect(story(w).headline(.farthest)[1] == "20.0 miles away")
        let metric = story(w, units: .init(altitude: .meters, speed: .kph, distance: .kilometers))
        #expect(metric.headline(.highest)[1] == "12,000 meters")
        #expect(metric.headline(.fastest)[1] == "900 km/h")
        #expect(metric.headline(.farthest)[1] == "32.2 kilometers away")
        #expect(story(w, units: .init(altitude: .feet, speed: .knots, distance: .miles)).headline(.fastest)[1] == "486 kt")
    }

    @Test("Type names take a plural")
    func plurals() {
        #expect(WrappedStory.plural("Boeing 737-800") == "Boeing 737-800s")
        #expect(WrappedStory.plural("Bombardier Global Express") == "Bombardier Global Expresses")
        #expect(WrappedStory.plural("Boeing 737 MAX") == "Boeing 737 MAXes")
    }

    @Test("Long names break into three lines at most")
    func wrapping() {
        let lines = WrappedStory.wrap("Bombardier BD-700 Global Express XRS") { $0.count <= 12 }
        #expect(lines == ["Bombardier", "BD-700", "Global Express XRS"])
        #expect(WrappedStory.wrap("A380") { _ in false } == ["A380"])
    }

    @Test("Hours and days read right on other clocks and calendars")
    func locales() {
        #expect(YearWrappedDates.hour(16, locale: Locale(identifier: "en_GB")) == "16:00")
        #expect(YearWrappedDates.hour(16, locale: Locale(identifier: "en_US")).hasSuffix("PM"))
        #expect(YearWrappedDates.day("2026-10-10", locale: Locale(identifier: "en_US@calendar=islamic")) == "October 10")
        #expect(YearWrappedDates.shortDays(YearWrappedCalendar(year: 2026), locale: Locale(identifier: "en_US"))[364] == "Dec 31")
    }

    // MARK: Photo crop

    @Test("The crop stays in the photo, around the plane, inside the old brackets")
    func crop() {
        let photo = CGSize(width: 1728, height: 3072)
        let small = WrappedPhotoCrop.rect(photo: photo, focus: CGPoint(x: 900, y: 1500), plane: CGRect(x: 880, y: 1490, width: 40, height: 20))
        #expect(small.needsBrackets)
        // The widest clean cut stays inside the strokes the composer burned in,
        // so no old corner shows beside the new brackets. The larger the
        // screen, the smaller the burned-in box is on the photo.
        let empty = WrappedPhotoCrop.rect(photo: photo, focus: CGPoint(x: 900, y: 1500), plane: nil)
        let wide = WrappedPhotoCrop.rect(photo: photo, focus: CGPoint(x: 900, y: 1500), plane: CGRect(x: 770, y: 1450, width: 250, height: 90))
        #expect(wide.needsBrackets)
        for screen in [CGSize(width: 375, height: 812), CGSize(width: 393, height: 852),
                       CGSize(width: 420, height: 912), CGSize(width: 440, height: 956)] {
            // 110: the smallest bracket any photo carries (see `rect`).
            let inner = (min(110, CatchPhotoComposer.bracketScreenBoxSize)
                - CatchPhotoComposer.bracketScreenLineWidth
                - 2 * CatchPhotoComposer.bracketScreenHaloWidth)
                / AspectFillTransform(screenSize: screen, photoSize: photo).scale
            #expect(empty.rect.width < inner, "\(screen)")
            #expect(wide.rect.width < inner, "\(screen)")
        }
        #expect(abs(small.rect.midX - 900) < 1 && abs(small.rect.midY - 1500) < 1)
        #expect(small.rect.width < 505 * 0.86)
        let corner = WrappedPhotoCrop.rect(photo: photo, focus: CGPoint(x: 5, y: 3070), plane: nil)
        #expect(CGRect(origin: .zero, size: photo).contains(corner.rect))
        // A plane that fills the brackets is shown whole, old brackets and all.
        let close = WrappedPhotoCrop.rect(photo: photo, focus: CGPoint(x: 900, y: 1500), plane: CGRect(x: 600, y: 1400, width: 600, height: 200))
        #expect(!close.needsBrackets)
        #expect(close.rect.contains(CGRect(x: 600, y: 1400, width: 600, height: 200)))
    }

    // MARK: Ways in

    @Test("It opens by itself once a season, and not after it was opened or hidden")
    func autoOpen() throws {
        let name = "wrapped.\(UUID().uuidString)"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        #expect(!YearWrappedOpener.isDue(year: nil, store))
        #expect(YearWrappedOpener.isDue(year: 2026, store))
        for key in [YearWrappedSeason.autoOpenedKey, YearWrappedSeason.openedKey, YearWrappedSeason.hiddenKey] {
            store.set("2026", forKey: key)
            #expect(!YearWrappedOpener.isDue(year: 2026, store))
            #expect(YearWrappedOpener.isDue(year: 2027, store))
            store.removeObject(forKey: key)
        }
        YearWrappedSeason.saveChoice("a1", year: 2026, store)
        #expect(YearWrappedSeason.choice(year: 2026, store) == "a1")
        #expect(YearWrappedSeason.choice(year: 2027, store) == nil)
    }

    // MARK: Size

    @Test("The largest Hangar builds within a couple of seconds")
    func bigHangar() {
        let rows = YearWrappedSample.rows(planes: 22_000)
        let t = ContinuousClock().measure { _ = build(rows) }
        #expect(t < .seconds(20))   // a loose ceiling: CI is slow, a quadratic pass is slower
    }

    @Test("The contrail rounds a jagged line without moving its ends or turning back")
    func contrail() {
        let steps = [CGPoint(x: 0, y: 400), .init(x: 100, y: 400), .init(x: 101, y: 100), .init(x: 200, y: 100), .init(x: 201, y: 0)]
        let path = WrappedStory.flown(steps)
        #expect(path.first == steps.first && path.last == steps.last)
        #expect(zip(path, path.dropFirst()).allSatisfy { $0.x <= $1.x + 0.001 && $0.y >= $1.y - 0.001 })
        // Two trails run 9 points either side, so no corner may be sharper.
        let turns = path.indices.dropFirst(12).dropLast(12).map { i -> Double in
            let a = path[i - 3], b = path[i], c = path[i + 3]
            return abs(atan2(c.y - b.y, c.x - b.x) - atan2(b.y - a.y, b.x - a.x))
        }
        #expect((turns.max() ?? 0) < 7.5 / 9)
        #expect(WrappedStory.flown([]).isEmpty)
    }

    // MARK: Touch

    @Test("Touches: taps and swipes")
    func touch() {
        let p = CGPoint(x: 40, y: 50)
        func t(_ w: CGFloat, _ h: CGFloat) -> WrappedTouch {
            .classify(translation: CGSize(width: w, height: h), start: p)
        }
        #expect(t(2, 3) == .tap(p))
        #expect(t(-90, 10) == .swipeLeft)
        #expect(t(90, 10) == .swipeRight)
        #expect(t(10, 160) == .swipeDown)
        #expect(t(20, 30) == .none)
    }

    @Test("The artboard fits any phone, and a touch maps back onto it")
    func stage() {
        for size in [CGSize(width: 375, height: 667), CGSize(width: 393, height: 852), CGSize(width: 440, height: 956)] {
            let s = WrappedStage(size: size)
            let p = s.artboard(s.point(345, 806))
            #expect(abs(p.x - 345) < 0.01 && abs(p.y - 806) < 0.01)
            #expect(s.point(345, 806).x + 26 * s.scale < size.width)
        }
    }
}
