//
//  YearWrapped.swift
//  Tailspot
//
//  Tailspot Wrapped: a year of catches as a short animated story you tap
//  through, ending in two pictures to share (your catch of the year, and
//  your year on a bag tag).
//
//  This file is the numbers: what happened in the year, worked out once
//  from the Hangar and kept as plain values. The other files:
//   - YearWrappedPen.swift     drawing helpers, colours and type
//   - YearWrappedStory.swift   what each page draws
//   - YearWrappedMedia.swift   the user's own cards and photos
//   - YearWrappedView.swift    the full-screen player
//   - YearWrappedShare.swift   the two share images
//   - YearWrappedEntry.swift   the season and the ways in
//
//  Rules the numbers follow:
//   - Wrapped counts PLANES: a plane is a distinct icao24, so a plane
//     caught three times counts once. (A "catch" elsewhere in the app is
//     a plane on a day; Wrapped never shows a catch count.)
//   - A catch's day is its frozen day key (Streaks.swift), so travel can't
//     move it to another date.
//   - No `Catch` object is kept: this is built on a background context, and
//     a stored model that gets deleted traps when it is read. A catch the
//     story shows is a `CatchRef`, looked up again when its card is drawn.
//

import Foundation
import CoreGraphics
import SwiftData

nonisolated struct YearWrapped: Sendable, Equatable {

    /// One catch the story shows by name.
    struct CatchRef: Sendable, Equatable, Identifiable {
        let id: PersistentIdentifier
        /// Lowercased icao24.
        let plane: String
        /// "Gulfstream G650", else the tail number.
        let name: String
        /// "Santa Cruz", when the place is known.
        let place: String?
        let dayKey: String
        /// The first of its type in the whole Hangar, as the phone sees it.
        var firstOfType = false
    }

    /// A passport stamp.
    struct Stamp: Sendable, Equatable {
        let place: String
        let firstDayKey: String
        let planes: Int
    }

    /// The running total at the end of one day (0 = January 1).
    struct Point: Sendable, Equatable {
        let day: Int
        let total: Int
    }

    struct BestDay: Sendable, Equatable {
        let day: Int
        let dayKey: String
        let planes: Int
    }

    struct Streak: Sendable, Equatable {
        let first: Int
        let last: Int
        var days: Int { last - first + 1 }
    }

    /// How many of each type had been caught by each sampled day.
    struct Race: Sendable, Equatable {
        struct Runner: Sendable, Equatable {
            let name: String
            let totals: [Int]
        }
        /// Most caught first.
        let runners: [Runner]
        let firstDay: Int
        let lastDay: Int
        var winner: Runner { runners[0] }
    }

    struct Record: Sendable, Equatable {
        let ref: CatchRef
        /// Meters, or meters per second for the fastest.
        let value: Double
        let altitudeMeters: Double?
    }

    struct Airport: Sendable, Equatable {
        let code: String
        let city: String
    }

    struct Route: Sendable, Equatable {
        let from: Airport
        let to: Airport
        let meters: Double
        /// "SIA24", or the tail number.
        let flight: String
        let ref: CatchRef
    }

    /// A card offered as the catch of the year.
    struct Pick: Sendable, Equatable {
        let ref: CatchRef
        /// "Your rarest"
        let reason: String
        /// The same on the seal: "Rarest"
        let seal: String
    }

    /// One row of "choose from all".
    struct Plane: Sendable, Equatable, Identifiable {
        let ref: CatchRef
        let title: String
        let rarity: Rarity
        let photoFilename: String?
        let focus: CGPoint?
        var id: String { ref.plane }
    }

    let year: Int
    /// Distinct planes, newest catch first.
    let planes: [Plane]
    /// Most planes first, eight at most.
    let stamps: [Stamp]
    let placeCount: Int
    let routeCount: Int
    /// Days with at least one catch → planes caught that day.
    let dayCounts: [Int: Int]
    /// A day with this many planes gets the middle shade, then the dark one.
    let dayShades: [Int]
    let points: [Point]
    let bestDay: BestDay
    let streak: Streak?
    /// Planes by local hour of the first catch, midnight first.
    let hours: [Int]
    let race: Race?
    let highest: Record?
    let fastest: Record?
    let farthest: Record?
    let longestRoute: Route?
    let picks: [Pick]

    var planeCount: Int { planes.count }
    var daysOut: Int { dayCounts.count }

    // MARK: - Pages

    enum Page: String, CaseIterable, Sendable {
        case runway, passport, climb, seats, hours, signs, highest, fastest, farthest, route, pick, result, end
    }

    /// A page appears only when the year has enough in it for the page to
    /// say something. The count, the catch of the year and the year's card
    /// are always there, so one catch still gets a story.
    var pages: [Page] {
        Page.allCases.filter { page in
            switch page {
            case .runway, .result, .end: true
            case .passport: placeCount >= 2
            case .climb: planeCount >= 8 && points.count >= 4 && bestDay.planes >= 2
            case .seats: daysOut >= 8
            case .hours: planeCount >= 12
            case .signs: race != nil
            // With one or two planes these would show the same card again.
            case .highest: highest != nil && planeCount >= 3
            case .fastest: fastest != nil && planeCount >= 3
            case .farthest: farthest != nil && planeCount >= 8
            case .route: longestRoute != nil && planeCount >= 8
            case .pick: picks.count >= 2
            }
        }
    }

    // MARK: - Build

    /// Everything about `year`, or nil when it has no catches.
    static func build(
        year: Int,
        rows allRows: [Catch],
        timeZone: TimeZone = .current,
        airports: [String: GuessAirport] = GuessOptions.airportsByIcao
    ) -> YearWrapped? {
        let prefix = String(format: "%04d-", year)
        let calendar = YearWrappedCalendar(year: year)
        var typeStart: [String: Date] = [:]
        for c in allRows {
            if let code = c.typecode { typeStart[code] = min(typeStart[code] ?? c.caughtAt, c.caughtAt) }
        }
        let rows: [Row] = allRows
            .map { ($0, Streaks.dayKey(for: $0, timeZone: timeZone)) }
            .filter { $0.1.hasPrefix(prefix) }
            .sorted { $0.0.caughtAt < $1.0.caughtAt }
            .compactMap { c, key in
                calendar.day(key).map {
                    Row(c: c, id: planeID(c), key: key, day: $0, place: place(c.placeName),
                        firstOfType: c.typecode.map { typeStart[$0] == c.caughtAt } ?? false)
                }
            }
        guard !rows.isEmpty else { return nil }

        // First row of each airframe, in order, and every row of it.
        var firsts: [Row] = []
        var byPlane: [String: [Row]] = [:]
        for r in rows {
            if byPlane[r.id] == nil { firsts.append(r) }
            byPlane[r.id, default: []].append(r)
        }

        let planes: [Plane] = byPlane.values.map { mine -> Plane in
            let r = mine.first { $0.c.photoFilename != nil } ?? mine[0]
            return Plane(ref: ref(r), title: title(r.c), rarity: r.c.resolvedRarity,
                         photoFilename: r.c.photoFilename, focus: focus(r.c))
        }.sorted { ($0.ref.dayKey, $0.id) > ($1.ref.dayKey, $1.id) }

        // Days.
        var planesByDay: [Int: Set<String>] = [:]
        for r in rows { planesByDay[r.day, default: []].insert(r.id) }
        let dayCounts = planesByDay.mapValues(\.count)
        let best = dayCounts.max { ($0.value, $1.key) < ($1.value, $0.key) }!

        var newByDay: [Int: Int] = [:]
        for r in firsts { newByDay[r.day, default: 0] += 1 }
        var total = 0
        let everyDay = newByDay.keys.sorted().map { day -> Point in
            total += newByDay[day]!
            return Point(day: day, total: total)
        }

        // Places.
        let regions = regionsByTown(rows)
        var byPlace: [String: (first: String, planes: Set<String>)] = [:]
        for r in rows {
            guard let p = town(r.c.placeName, regions: regions) else { continue }
            byPlace[p, default: (r.key, [])].planes.insert(r.id)
        }
        let stamps = byPlace
            .map { Stamp(place: place($0.key) ?? $0.key, firstDayKey: $0.value.first, planes: $0.value.planes.count) }
            .sorted { ($1.planes, $0.firstDayKey, $0.place) < ($0.planes, $1.firstDayKey, $1.place) }

        var hours = Array(repeating: 0, count: 24)
        for r in firsts { hours[min(23, max(0, Int(localHour(r.c, timeZone: timeZone))))] += 1 }

        var typeDays: [String: [Int]] = [:]
        for r in firsts {
            if let name = typeName(r.c) { typeDays[name, default: []].append(r.day) }
        }

        let routes = longest(rows, airports: airports)

        // The caps drop broken ADS-B values, not real aircraft.
        func record(_ value: @escaping (Catch) -> Double?) -> Record? {
            let top = rows.lazy.compactMap { r in value(r.c).map { (r, $0) } }.max { $0.1 < $1.1 }
            return top.map { Record(ref: ref($0.0), value: $0.1, altitudeMeters: $0.0.c.altitudeMeters) }
        }
        let highest = record { c in c.altitudeMeters.flatMap { $0 > 0 && $0 < 25_000 ? $0 : nil } }
        let fastest = record { c in c.velocityMps.flatMap { $0 > 0 && $0 < 700 ? $0 : nil } }
        // A restored row has distance 0, which means "unknown".
        let farthest = record { c in c.slantDistanceMeters > 0 && c.slantDistanceMeters < 400_000 ? c.slantDistanceMeters : nil }

        return YearWrapped(
            year: year,
            planes: planes,
            stamps: Array(stamps.prefix(8)),
            placeCount: stamps.count,
            routeCount: routes.count,
            dayCounts: dayCounts,
            dayShades: shades(Array(dayCounts.values)),
            points: thinned(everyDay, to: 40),
            bestDay: BestDay(day: best.key, dayKey: calendar.key(best.key), planes: best.value),
            streak: streak(dayCounts.keys.sorted()),
            hours: hours,
            race: race(typeDays, planes: firsts.count, from: rows[0].day, to: rows.map(\.day).max()!),
            highest: highest,
            fastest: fastest,
            farthest: farthest,
            longestRoute: routes.longest,
            picks: picks(rows)
        )
    }

    /// Off the main thread: the largest Hangars hold over 20,000 rows.
    static func load(year: Int, in container: ModelContainer) async -> YearWrapped? {
        await HangarBackgroundWork.withAllCatches(in: container) { rows in
            build(year: year, rows: rows)
        }
    }

    // MARK: - Pieces

    private struct Row {
        let c: Catch
        let id: String
        let key: String
        let day: Int
        let place: String?
        let firstOfType: Bool
    }

    static func planeID(_ c: Catch) -> String {
        c.icao24.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    static func title(_ c: Catch) -> String {
        clean(c.registration) ?? Callsign.clean(c.callsign) ?? c.icao24.uppercased()
    }

    private static func typeName(_ c: Catch) -> String? {
        clean(AircraftNaming.canonical(typecode: c.typecode, manufacturer: c.manufacturer, model: c.model).displayName)
    }

    private static func focus(_ c: Catch) -> CGPoint? {
        guard let x = c.photoFocusX, let y = c.photoFocusY else { return nil }
        return CGPoint(x: x, y: y)
    }

    private static func ref(_ r: Row) -> CatchRef {
        CatchRef(id: r.c.persistentModelID, plane: r.id, name: typeName(r.c) ?? title(r.c),
                 place: r.place, dayKey: r.key, firstOfType: r.firstOfType)
    }

    /// "Berkeley" from "Berkeley, CA" or "Berkeley, CA, United States": the
    /// geocoder has written the same town several ways over the year.
    static func place(_ raw: String?) -> String? {
        clean(raw.flatMap { $0.split(separator: ",").first.map(String.init) })
    }

    /// Every region seen with each town name: Portland has two.
    private static func regionsByTown(_ rows: [Row]) -> [String: Set<String>] {
        var seen: [String: Set<String>] = [:]
        for r in rows {
            let parts = (r.c.placeName ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            if parts.count > 1 { seen[parts[0], default: []].insert(parts[1]) }
        }
        return seen
    }

    /// Town and region, so Portland, OR and Portland, ME stay apart. A bare
    /// "Berkeley" joins the only Berkeley the year has.
    private static func town(_ raw: String?, regions: [String: Set<String>]) -> String? {
        guard let name = place(raw) else { return nil }
        let parts = (raw ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count > 1 { return "\(name), \(parts[1])" }
        if let known = regions[name], known.count == 1, let only = known.first { return "\(name), \(only)" }
        return name
    }

    /// The longest run of days in a row, three at least.
    static func streak(_ days: [Int]) -> Streak? {
        var best: Streak?
        var start = 0
        for i in days.indices {
            if i > 0, days[i] != days[i - 1] + 1 { start = i }
            let run = Streak(first: days[start], last: days[i])
            if run.days > (best?.days ?? 2) { best = run }
        }
        return best
    }

    /// Where the seat map's shades change: about half the days stay light and
    /// the busiest eighth go dark.
    static func shades(_ counts: [Int]) -> [Int] {
        let s = counts.sorted()
        guard !s.isEmpty else { return [2, 3] }
        let mid = max(2, s[s.count / 2] + 1)
        return [mid, max(mid + 1, s[min(s.count - 1, s.count * 7 / 8)])]
    }

    /// At most `n` points, always keeping the first and the last.
    private static func thinned(_ p: [Point], to n: Int) -> [Point] {
        guard p.count > n else { return p }
        let step = Double(p.count - 1) / Double(n - 1)
        return (0..<n).map { p[Int((Double($0) * step).rounded())] }
    }

    /// Up to twelve types that end up most caught, sampled across the year.
    private static func race(_ typeDays: [String: [Int]], planes: Int, from first: Int, to last: Int) -> Race? {
        let top = typeDays.sorted { ($1.value.count, $0.key) < ($0.value.count, $1.key) }.prefix(12)
        guard top.count >= 3, planes >= 12, last - first >= 7,
              let lead = top.first, lead.value.count >= 3 else { return nil }
        let samples = min(80, last - first + 1)
        return Race(
            runners: top.map { name, days in
                let sorted = days.sorted()
                var i = 0
                return Race.Runner(name: name, totals: (0..<samples).map { k in
                    let day = first + (last - first) * k / (samples - 1)
                    while i < sorted.count, sorted[i] <= day { i += 1 }
                    return i
                })
            },
            firstDay: first, lastDay: last)
    }

    /// Different airport pairs caught, and the longest one worth showing.
    ///
    /// The route feed sometimes strings a flight's stops together, so a
    /// 747 freighter that refuels in Anchorage can read as Singapore to
    /// Dallas. No airline flies further than Singapore–New York (9,537 mi),
    /// and no 747 or MD-11 flies 7,000 mi in one go in normal service.
    private static func longest(_ rows: [Row], airports: [String: GuessAirport]) -> (count: Int, longest: Route?) {
        func find(_ icao: String?) -> GuessAirport? { clean(icao).flatMap { airports[$0.uppercased()] } }
        let mile = 1609.344
        var seen = Set<String>()
        var best: (row: Row, from: GuessAirport, to: GuessAirport, meters: Double)?
        for r in rows {
            guard let from = find(r.c.originIcao), let to = find(r.c.destIcao), from.icao != to.icao else { continue }
            seen.insert("\(from.icao)>\(to.icao)")
            let meters = Geo.distance(fromLat: from.lat, lon: from.lon, toLat: to.lat, lon: to.lon)
            guard meters > (best?.meters ?? 0), meters < 9_560 * mile else { continue }
            let code = clean(r.c.typecode)?.uppercased() ?? ""
            if code.hasPrefix("B74") || code == "MD11" || code == "DC10", meters > 7_000 * mile { continue }
            best = (r, from, to, meters)
        }
        let route = best.map { b in
            func airport(_ a: GuessAirport) -> Airport { Airport(code: a.iata.isEmpty ? a.icao : a.iata, city: a.city) }
            return Route(from: airport(b.from), to: airport(b.to), meters: b.meters,
                         flight: Callsign.clean(b.row.c.callsign) ?? title(b.row.c), ref: ref(b.row))
        }
        return (seen.count, route)
    }

    // MARK: - Catch of the year

    /// Planes with a story of their own, by type.
    private static let storied: [String: (reason: String, seal: String)] = {
        var out: [String: (reason: String, seal: String)] = [
            "DC3": ("1930s airliner", "Classic"),
            "F22": ("Stealth fighter", "Stealth"), "F35": ("Stealth fighter", "Stealth"),
            "B2": ("Stealth bomber", "Stealth"),
        ]
        for t in ["P51", "SPIT", "P40", "CORS", "P47", "HURI"] { out[t] = ("World War II fighter", "Warbird") }
        for t in ["B17", "B24", "B25", "B29", "A26", "LANC"] { out[t] = ("World War II bomber", "Warbird") }
        for t in ["T6", "ST75"] { out[t] = ("World War II trainer", "Warbird") }
        return out
    }()

    /// Up to five different planes, each with a reason, the strongest first.
    /// Catches with a photo win: this is the picture people share. A claim
    /// like "Your rarest" still has to be true of the whole year, so it is
    /// dropped when the real one has no photo.
    private static func picks(_ rows: [Row]) -> [Pick] {
        let withPhoto = rows.filter { $0.c.photoFilename != nil }
        let pool = Set(withPhoto.map(\.id)).count >= 2 ? withPhoto : rows
        var out: [Pick] = []
        func add(_ r: Row?, _ reason: String, _ seal: String) {
            guard out.count < 5, let r, !out.contains(where: { $0.ref.plane == r.id }) else { return }
            out.append(Pick(ref: ref(r), reason: reason, seal: seal))
        }
        func top(_ value: @escaping (Catch) -> Double?) -> Row? {
            guard let best = pool.lazy.compactMap({ r in value(r.c).map { (r, $0) } }).max(by: { $0.1 < $1.1 }),
                  let overall = rows.lazy.compactMap({ value($0.c) }).max(), best.1 >= overall else { return nil }
            return best.0
        }
        // One plane is not the rarest, closest or fastest of anything.
        guard Set(rows.map(\.id)).count > 1 else {
            add(pool[0], "Your first of the year", "First")
            return out
        }
        if let rare = pool.max(by: { rank($0.c) < rank($1.c) }), rare.c.resolvedRarity != .common || rare.c.claimsNotable,
           !rows.contains(where: { rank($0.c).0 > rank(rare.c).0 || (rank($0.c).0 == rank(rare.c).0 && rank($0.c).1 > rank(rare.c).1) }) {
            add(rare, "Your rarest", "Rarest")
        }
        add(top { $0.slantDistanceMeters > 30 ? -$0.slantDistanceMeters : nil }, "Your closest", "Closest")
        func story(_ r: Row) -> (reason: String, seal: String)? {
            clean(r.c.typecode).flatMap { storied[$0.uppercased()] }
        }
        if let r = pool.first(where: { story($0) != nil }), let s = story(r) { add(r, s.reason, s.seal) }
        add(top { c in
            AircraftNaming.dimensionsFeet(forTypecode: c.typecode).flatMap { d in
                let size = (d.wingspan ?? 0) + (d.length ?? 0)
                return size > 0 ? size : nil
            }
        }, "Your biggest", "Biggest")
        add(top { $0.slantDistanceMeters > 0 && $0.slantDistanceMeters < 400_000 ? $0.slantDistanceMeters : nil },
            "Your farthest", "Farthest")
        add(top { c in c.velocityMps.flatMap { $0 < 700 ? $0 : nil } }, "Your fastest", "Fastest")
        add(top { c in c.altitudeMeters.flatMap { $0 < 25_000 ? $0 : nil } }, "Your highest", "Highest")
        if pool[0].id == rows[0].id { add(pool[0], "Your first of the year", "First") }
        // Not enough claims left: the rarest of the photographed ones, with
        // where they were caught instead of a claim.
        if out.count < 3 {
            for r in pool.sorted(by: { rank($0.c) > rank($1.c) }) where out.count < 3 {
                add(r, r.place.map { "Caught in \($0)" } ?? "One of your catches", "My pick")
            }
        }
        return out
    }

    /// Rarest first, then a notable plane, then the earliest.
    private static func rank(_ c: Catch) -> (Int, Int, Double) {
        (c.resolvedRarity.ordinal, c.claimsNotable ? 1 : 0, -c.caughtAt.timeIntervalSince1970)
    }

    /// The local clock time of a catch. No time zone is stored with a catch,
    /// so a catch made on a trip would read in the phone's zone of today.
    /// When the longitude can't belong to that zone, use the zone the
    /// longitude implies instead (good to an hour or so). The
    /// limit clears Spain and Argentina, whose clocks run 1.6 hours off the
    /// sun, and catches California to New York; a trip one zone over goes
    /// unnoticed, and far western China is corrected when it shouldn't be.
    static func localHour(_ c: Catch, timeZone: TimeZone) -> Double {
        let device = Double(timeZone.secondsFromGMT(for: c.caughtAt)) / 3600
        let standard = device - timeZone.daylightSavingTimeOffset(for: c.caughtAt) / 3600
        var offset = device
        if c.observerLat != 0 || c.observerLon != 0 {
            let solar = c.observerLon / 15
            let gap = abs((standard - solar + 36).truncatingRemainder(dividingBy: 24) - 12)
            if gap > 2.25 {
                offset = solar.rounded()
                // Summer time: the Americas and Europe keep it on nearly the
                // same dates, Asia and the tropics not at all.
                if (25..<66).contains(c.observerLat), c.observerLon < 45,
                   (3...10).contains(Calendar.gmtGregorian.component(.month, from: c.caughtAt)) { offset += 1 }
            }
        }
        let utcHours = c.caughtAt.timeIntervalSince1970 / 3600 + offset
        let h = utcHours.truncatingRemainder(dividingBy: 24)
        return h < 0 ? h + 24 : h
    }
}

nonisolated private extension Calendar {
    static let gmtGregorian: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = .gmt
        return c
    }()
}

// MARK: - Calendar

/// Day numbers within one Gregorian year, 0 = January 1.
nonisolated struct YearWrappedCalendar: Sendable, Equatable {
    let year: Int
    /// The day number each month starts on.
    let monthStarts: [Int]
    let dayCount: Int
    /// Weekday of January 1, 0 = Sunday.
    let firstWeekday: Int

    init(year: Int) {
        self.year = year
        let leap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        let lengths = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        monthStarts = lengths.indices.map { lengths[..<$0].reduce(0, +) }
        dayCount = leap ? 366 : 365
        let y = year - 1
        firstWeekday = (1 + y + y / 4 - y / 100 + y / 400) % 7
    }

    func day(_ key: String) -> Int? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, p[0] == year, (1...12).contains(p[1]), p[2] >= 1 else { return nil }
        return min(dayCount - 1, monthStarts[p[1] - 1] + p[2] - 1)
    }

    func key(_ day: Int) -> String {
        let m = monthStarts.lastIndex { $0 <= day } ?? 0
        return String(format: "%04d-%02d-%02d", year, m + 1, day - monthStarts[m] + 1)
    }
}

// MARK: - Dates in words

nonisolated enum YearWrappedDates {
    private static func formatter(_ template: String, _ locale: Locale) -> DateFormatter {
        let f = DateFormatter()
        f.locale = locale
        // Day keys and month counts are Gregorian, so their names must be too.
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        cal.timeZone = TimeZone(identifier: "UTC")!
        f.calendar = cal
        f.timeZone = cal.timeZone
        f.setLocalizedDateFormatFromTemplate(template)
        return f
    }

    private static func date(_ key: String) -> Date? {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        return cal.date(from: DateComponents(year: p[0], month: p[1], day: p[2], hour: 12))
    }

    /// "October 10"
    static func day(_ key: String, locale: Locale = .current) -> String {
        date(key).map { formatter("MMMMd", locale).string(from: $0) } ?? key
    }

    /// "Oct 10"
    static func shortDay(_ key: String, locale: Locale = .current) -> String {
        date(key).map { formatter("MMMd", locale).string(from: $0) } ?? key
    }

    /// "Oct 10, 2026"
    static func fullDay(_ key: String, locale: Locale = .current) -> String {
        date(key).map { formatter("MMMdyyyy", locale).string(from: $0) } ?? key
    }

    /// "Oct 10" for every day of a year, made once: a page that counts
    /// through the days can't build a formatter per frame.
    static func shortDays(_ calendar: YearWrappedCalendar, locale: Locale = .current) -> [String] {
        let f = formatter("MMMd", locale)
        return (0..<calendar.dayCount).map { d in
            let key = calendar.key(d)
            return date(key).map { f.string(from: $0) } ?? key
        }
    }

    /// "Jan"… "Dec"
    static func shortMonths(locale: Locale = .current) -> [String] {
        let f = formatter("LLL", locale)
        return (1...12).map { date(String(format: "2026-%02d-15", $0)).map { f.string(from: $0) } ?? "" }
    }

    /// "4 PM", or "16:00" where people use the 24-hour clock.
    static func hour(_ h: Int, locale: Locale = .current) -> String {
        // "j" alone gives a bare "16" on a 24-hour clock.
        let h24 = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("H") ?? false
        let at = Date(timeIntervalSince1970: Double(((h % 24) + 24) % 24 * 3600))
        return formatter(h24 ? "jmm" : "j", locale).string(from: at)
    }
}
