//
//  YearWrapped.swift
//  Tailspot
//
//  Tailspot Wrapped: a year of catches, told as one sky. The idea behind
//  every page is that each light IS a plane the user caught. The same
//  lights rearrange from page to page (months, a clock, routes on a globe,
//  altitude) and end as a chart of the user's own sky. Nothing on screen is
//  a decorative star.
//
//  This file is the numbers: what happened in the year, worked out once
//  from the Hangar and kept as plain values. The other files:
//   - YearWrappedSky.swift     where each light sits on each page, drawing
//   - YearWrappedView.swift    the full-screen story
//   - YearWrappedPoster.swift  the 9:16 share image
//   - YearWrappedEntry.swift   the season, the banner, the Profile card
//
//  Rules the numbers follow:
//   - A plane is a distinct icao24, like every catch count in the app
//     (2026-12-21), so a plane caught three times is one light.
//   - A catch's day is its frozen day key (Streaks.swift), so travel can't
//     move it to another date.
//   - No `Catch` object is kept: this is built on a background context, and
//     a stored model that gets deleted traps when it is read.
//

import Foundation
import CoreGraphics
import SwiftData

nonisolated struct YearWrapped: Sendable, Equatable {

    /// One caught plane.
    struct Light: Sendable, Equatable, Identifiable {
        /// Lowercased icao24.
        let id: String
        /// "Boeing 737-800", or nil when the type was never identified.
        let typeName: String?
        /// Registration, else callsign, else hex. What to call it.
        let title: String
        let rarity: Rarity
        /// The first day this year it was caught, and that day's month (1…12).
        let dayKey: String
        let month: Int
        /// Local clock time of that first catch, 0..<24.
        let hour: Double
        /// Where it was in the user's sky. nil when the app didn't record
        /// where the phone was pointing (before July 2026, or a row restored
        /// from the server). Never guessed.
        let sky: SkyPoint?
        /// The side view: height and distance over the ground from the user.
        var altitudeMeters: Double?
        var groundMeters: Double?
        /// Index into `routes`, when the plane had a two-ended route.
        let route: Int?
        /// Stable 0..<1 values from the hex, so a light keeps its own small
        /// offsets on every page and every launch.
        let seedA: Double
        let seedB: Double
    }

    struct SkyPoint: Sendable, Equatable {
        /// Degrees from true north, clockwise.
        let bearing: Double
        /// Degrees above the horizon, 0…90.
        let elevation: Double
    }

    struct Place: Sendable, Equatable {
        let code: String
        let city: String
        let lat: Double
        let lon: Double
    }

    struct Route: Sendable, Equatable {
        let from: Place
        let to: Place
        let meters: Double
    }

    struct DayEntry: Sendable, Equatable {
        let light: Int
        let minutes: Int
        /// The hour was worked out from the longitude (see `localHour`), so
        /// its minutes mean nothing and only the hour is shown.
        let hourOnly: Bool
        let title: String
        let typeName: String?
    }

    struct BestDay: Sendable, Equatable {
        let dayKey: String
        /// Distinct planes, in the order they were caught that day.
        let entries: [DayEntry]
        /// The few that get a line of their own: the rarest, in the order
        /// they were caught. The rest are "and 20 more".
        let listed: [DayEntry]

        static let most = 7
    }

    struct TypeCount: Sendable, Equatable {
        let name: String
        let count: Int
        let lights: [Int]
    }

    struct Friend: Sendable, Equatable {
        let light: Int
        /// The days it was caught on, in order.
        let dayKeys: [String]
        var days: Int { dayKeys.count }
        var firstDayKey: String { dayKeys.first ?? "" }
        var lastDayKey: String { dayKeys.last ?? "" }
    }

    struct Record: Sendable, Equatable {
        let light: Int
        let value: Double
        /// The side view of the catch that set it, which for a plane caught
        /// again can differ from where its light sits.
        let altitudeMeters: Double
        let groundMeters: Double
    }

    /// The catch of the year.
    struct Star: Sendable, Equatable {
        let light: Int
        /// Nothing stood out (every plane a plain common), so this is the
        /// year's first catch and is called that.
        let isFirstCatch: Bool
        let name: String
        let title: String
        let rarity: Rarity
        let dayKey: String
        let route: String?
        let photoFilename: String?
        let focus: CGPoint?
        /// "Team plane · Golden State Warriors" for a notable airframe.
        let notable: String?
    }

    let year: Int
    /// Today's key when built. Before Dec 31 the year isn't over yet.
    let throughDayKey: String
    let firstDayKey: String
    let lights: [Light]
    /// Days with at least one catch.
    let daysOut: Int
    /// Lights per month of their first catch, January first.
    let monthCounts: [Int]
    let bestDay: BestDay?
    /// Start hour of the busiest three-hour window, and the lights in it.
    let peakHour: Int
    let peakHourCount: Int
    let routes: [Route]
    let airportCount: Int
    let longestRoute: Route?
    let typeCount: Int
    let topTypes: [TypeCount]
    let friend: Friend?
    let highest: Record?
    let fastest: Record?
    let farthest: Record?
    let star: Star

    /// How many lights of each tier.
    let tierCounts: [Rarity: Int]

    /// Whether the last page can be a chart of real directions. Directions
    /// are only saved since mid-2026, so for an older Hangar it would be a
    /// chart of when that began; when most planes have none, the lights are
    /// laid out by order caught instead.
    let chartsDirections: Bool

    var planeCount: Int { lights.count }
    var yearIsOver: Bool { throughDayKey >= "\(year)-12-31" }

    // MARK: - Pages

    /// A page appears only when the year has enough in it to say something
    /// true and interesting. The cover, the catch of the year and the
    /// finished sky are always there, so one catch still gets a story.
    enum Page: String, CaseIterable, Sendable {
        case cover, count, months, bestDay, clock, routes, types, friend, records, star, sky
    }

    var pages: [Page] {
        Page.allCases.filter { page in
            switch page {
            case .cover, .star, .sky: true
            case .count: planeCount > 1
            case .months: planeCount >= 8 && monthCounts.filter { $0 > 0 }.count >= 2
            case .bestDay: (bestDay?.entries.count ?? 0) >= 3
            case .clock: planeCount >= 8
            case .routes: routes.count >= 3
            case .types: typeCount >= 3 && planeCount >= 5
            case .friend: friend != nil
            case .records: highest != nil && lights.count { $0.altitudeMeters != nil } >= 3
            }
        }
    }

    // MARK: - Build

    /// Everything about `year`, or nil when it has no catches.
    static func build(
        year: Int,
        rows allRows: [Catch],
        now: Date = Date(),
        timeZone: TimeZone = .current,
        airports: [String: GuessAirport] = GuessOptions.airportsByIcao
    ) -> YearWrapped? {
        let prefix = String(format: "%04d-", year)
        let rows: [(row: Catch, day: String)] = allRows
            .map { ($0, Streaks.dayKey(for: $0, timeZone: timeZone)) }
            .filter { $0.1.hasPrefix(prefix) }
            .sorted { $0.0.caughtAt < $1.0.caughtAt }
        guard !rows.isEmpty else { return nil }

        // Group by airframe, keeping first-seen order.
        var order: [String] = []
        var byPlane: [String: [(row: Catch, day: String)]] = [:]
        for r in rows {
            let id = planeID(r.row)
            if byPlane[id] == nil { order.append(id) }
            byPlane[id, default: []].append(r)
        }
        let indexOf = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })

        // Routes, as distinct airport pairs in first-seen order.
        var routes: [Route] = []
        var routeIndex: [String: Int] = [:]
        var airportCodes = Set<String>()
        func place(_ icao: String?) -> Place? {
            guard let code = clean(icao)?.uppercased(), let a = airports[code] else { return nil }
            return Place(code: a.iata.isEmpty ? a.icao : a.iata, city: a.city, lat: a.lat, lon: a.lon)
        }
        func route(for c: Catch) -> Int? {
            let from = place(c.originIcao), to = place(c.destIcao)
            for p in [from, to].compactMap({ $0 }) { airportCodes.insert(p.code) }
            guard let from, let to, from.code != to.code else { return nil }
            let key = "\(from.code)>\(to.code)"
            if let known = routeIndex[key] { return known }
            routes.append(Route(from: from, to: to, meters: Geo.distance(
                fromLat: from.lat, lon: from.lon, toLat: to.lat, lon: to.lon)))
            routeIndex[key] = routes.count - 1
            return routes.count - 1
        }

        var lights: [Light] = []
        lights.reserveCapacity(order.count)
        for id in order {
            let mine = byPlane[id]!
            let first = mine[0]
            // Later rows can know more than the first one did.
            var routeIdx: Int?
            for r in mine {
                let found = route(for: r.row)
                if routeIdx == nil { routeIdx = found }
            }
            let sky = mine.lazy.compactMap { skyPoint($0.row) }.first
            let profile = mine.lazy.compactMap { sideView($0.row) }.first
            let (a, b) = seeds(id)
            lights.append(Light(
                id: id,
                typeName: mine.lazy.compactMap { typeName($0.row) }.first,
                title: title(first.row),
                rarity: mine.map(\.row.resolvedRarity).max { $0.ordinal < $1.ordinal } ?? .common,
                dayKey: first.day,
                month: Int(first.day.dropFirst(5).prefix(2)) ?? 1,
                hour: localHour(first.row, timeZone: timeZone).hour,
                sky: sky,
                altitudeMeters: profile?.altitude,
                groundMeters: profile?.ground,
                route: routeIdx,
                seedA: a,
                seedB: b
            ))
        }

        // Records come from every row, and the light moves to the row that
        // set the record, so the ring lands on it.
        func record(_ value: (Catch) -> Double?) -> Record? {
            var best: (row: Catch, v: Double)?
            for r in rows {
                guard let v = value(r.row), best.map({ v > $0.v }) ?? true else { continue }
                best = (r.row, v)
            }
            guard let best, let i = indexOf[planeID(best.row)], let p = sideView(best.row) else { return nil }
            lights[i].altitudeMeters = p.altitude
            lights[i].groundMeters = p.ground
            return Record(light: i, value: best.v, altitudeMeters: p.altitude, groundMeters: p.ground)
        }
        // Only rows that can be drawn (height AND distance known) compete.
        // The caps drop broken ADS-B values, not real aircraft: nothing the
        // app can see flies above 20 km or at 1,000 m/s.
        let fastest = record { c in sideView(c) == nil ? nil : c.velocityMps.flatMap { $0 > 0 && $0 < 1000 ? $0 : nil } }
        let farthest = record { c in sideView(c) == nil ? nil : c.slantDistanceMeters }
        let highest = record { c in sideView(c)?.altitude }

        var monthCounts = Array(repeating: 0, count: 12)
        for l in lights where (1...12).contains(l.month) { monthCounts[l.month - 1] += 1 }

        let peak = peakWindow(hours: lights.map(\.hour))

        // Best day: most distinct planes, then the rarer haul, then earliest.
        var byDay: [String: [(row: Catch, day: String)]] = [:]
        for r in rows { byDay[r.day, default: []].append(r) }
        let days: [(key: String, planes: Int, points: Int)] = byDay.map { key, dayRows in
            let planes = Set(dayRows.map { planeID($0.row) })
            return (key, planes.count, planes.reduce(0) { $0 + lights[indexOf[$1]!].rarity.basePoints })
        }
        let best = days.max {
            ($0.planes, $0.points, $1.key) < ($1.planes, $1.points, $0.key)
        }
        let bestDay: BestDay? = best.map { best in
            var seen = Set<String>()
            let entries = byDay[best.key]!.compactMap { r -> DayEntry? in
                let id = planeID(r.row)
                guard seen.insert(id).inserted, let i = indexOf[id] else { return nil }
                let at = localHour(r.row, timeZone: timeZone)
                return DayEntry(light: i, minutes: Int(at.hour * 60), hourOnly: at.inferred,
                                title: title(r.row), typeName: lights[i].typeName)
            }
            let picked = Set(entries.enumerated()
                .sorted { (-lights[$0.element.light].rarity.ordinal, $0.offset) < (-lights[$1.element.light].rarity.ordinal, $1.offset) }
                .prefix(BestDay.most).map(\.element.light))
            return BestDay(dayKey: best.key, entries: entries, listed: entries.filter { picked.contains($0.light) })
        }

        // Types, by how many different planes of each.
        var byType: [String: [Int]] = [:]
        for (i, l) in lights.enumerated() {
            if let name = l.typeName { byType[name, default: []].append(i) }
        }
        let ranked = byType
            .map { TypeCount(name: $0.key, count: $0.value.count, lights: $0.value) }
            .sorted { ($1.count, $0.name) < ($0.count, $1.name) }

        // The plane met on the most different days (three at least).
        let friend: Friend? = order.enumerated().compactMap { i, id -> Friend? in
            let days = Set(byPlane[id]!.map(\.day)).sorted()
            guard days.count >= 3 else { return nil }
            return Friend(light: i, dayKeys: days)
        }.max { ($0.days, $1.light) < ($1.days, $0.light) }

        let top = rows.max { starRank($0.row) < starRank($1.row) }!
        let nothingStoodOut = top.row.resolvedRarity == .common && !top.row.claimsNotable
        let starRow = nothingStoodOut ? rows[0] : top
        let starIndex = indexOf[planeID(starRow.row)]!

        return YearWrapped(
            year: year,
            throughDayKey: min(Streaks.dayKey(for: now, timeZone: timeZone), "\(prefix)12-31"),
            firstDayKey: rows.map(\.day).min()!,
            lights: lights,
            daysOut: byDay.count,
            monthCounts: monthCounts,
            bestDay: bestDay,
            peakHour: peak.start,
            peakHourCount: peak.count,
            routes: routes,
            airportCount: airportCodes.count,
            longestRoute: routes.max { $0.meters < $1.meters },
            typeCount: byType.count,
            topTypes: Array(ranked.prefix(5)),
            friend: friend,
            highest: highest,
            fastest: fastest,
            farthest: farthest,
            star: star(starRow.row, light: starIndex, day: starRow.day, name: lights[starIndex].typeName, isFirst: nothingStoodOut),
            tierCounts: Dictionary(grouping: lights, by: \.rarity).mapValues(\.count),
            chartsDirections: lights.count { $0.sky != nil } * 2 >= lights.count
        )
    }

    /// Off the main thread: the largest Hangars hold over 20,000 rows.
    static func load(year: Int, in container: ModelContainer, now: Date = Date()) async -> YearWrapped? {
        await HangarBackgroundWork.withAllCatches(in: container) { rows in
            build(year: year, rows: rows, now: now)
        }
    }

    // MARK: - Pieces

    static func planeID(_ c: Catch) -> String {
        c.icao24.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func clean(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    private static func title(_ c: Catch) -> String {
        clean(c.registration) ?? Callsign.clean(c.callsign) ?? c.icao24.uppercased()
    }

    private static func typeName(_ c: Catch) -> String? {
        AircraftNaming.canonical(typecode: c.typecode, manufacturer: c.manufacturer, model: c.model).displayName
    }

    /// Where the plane was in the sky at the press. The plane's own ADS-B
    /// position is best; before that was recorded (2026-09-07) the phone's
    /// aim is within a few degrees of it.
    static func skyPoint(_ c: Catch) -> SkyPoint? {
        guard let d = CatchCaptureDiagnostics.from(json: c.captureDiagnosticsJSON) else { return nil }
        if let lat = d.aircraftLat, let lon = d.aircraftLon,
           let alt = d.aircraftAltitudeMeters ?? c.altitudeMeters,
           c.observerLat != 0 || c.observerLon != 0 {
            let ground = Geo.distance(fromLat: c.observerLat, lon: c.observerLon, toLat: lat, lon: lon)
            var el = Geo.elevation(observerAltMeters: 0, targetAltMeters: alt, groundDistanceMeters: ground)
            // The user's own height isn't saved, and from a mile-high city
            // that matters. The plane was `targetOffsetDeg` from where the
            // phone pointed, so it can't have been further off than that.
            if let aim = d.cameraElevationDeg, let off = d.targetOffsetDeg, aim.isFinite, off.isFinite {
                el = min(max(el, aim - abs(off) - 2), aim + abs(off) + 2)
            }
            if ground.isFinite, el.isFinite {
                return SkyPoint(
                    bearing: Geo.bearing(fromLat: c.observerLat, lon: c.observerLon, toLat: lat, lon: lon),
                    elevation: min(90, max(0, el)))
            }
        }
        guard let heading = d.headingDeg, let el = d.cameraElevationDeg,
              heading.isFinite, el.isFinite else { return nil }
        let wrapped = heading.truncatingRemainder(dividingBy: 360)
        return SkyPoint(bearing: wrapped < 0 ? wrapped + 360 : wrapped, elevation: min(90, max(0, el)))
    }

    /// Height and distance over the ground, when both are real. A restored
    /// row has slant 0, which means "unknown".
    static func sideView(_ c: Catch) -> (altitude: Double, ground: Double)? {
        guard let alt = c.altitudeMeters, alt > 0, alt < 20_000,
              c.slantDistanceMeters > 0, c.slantDistanceMeters < 400_000 else { return nil }
        let g2 = c.slantDistanceMeters * c.slantDistanceMeters - alt * alt
        return (alt, g2 > 0 ? g2.squareRoot() : 0)
    }

    /// The local clock time of a catch. No time zone is stored with a catch,
    /// so a catch made on a trip would read in the phone's zone of today.
    /// When the longitude can't belong to that zone, use the zone the
    /// longitude implies instead (`inferred`: good to an hour or so). The
    /// limit clears Spain and Argentina, whose clocks run 1.6 hours off the
    /// sun, and catches California to New York; a trip one zone over goes
    /// unnoticed, and far western China is corrected when it shouldn't be.
    static func localHour(_ c: Catch, timeZone: TimeZone) -> (hour: Double, inferred: Bool) {
        let device = Double(timeZone.secondsFromGMT(for: c.caughtAt)) / 3600
        let standard = device - timeZone.daylightSavingTimeOffset(for: c.caughtAt) / 3600
        var offset = device
        var inferred = false
        if c.observerLat != 0 || c.observerLon != 0 {
            let solar = c.observerLon / 15
            let gap = abs((standard - solar + 36).truncatingRemainder(dividingBy: 24) - 12)
            if gap > 2.25 { offset = solar.rounded(); inferred = true }
        }
        let utcHours = c.caughtAt.timeIntervalSince1970 / 3600 + offset
        let h = utcHours.truncatingRemainder(dividingBy: 24)
        return (h < 0 ? h + 24 : h, inferred)
    }

    /// The three-hour window holding the most lights. Ties go to the window
    /// whose middle hour is busiest, then the earliest.
    static func peakWindow(hours: [Double]) -> (start: Int, count: Int) {
        var bins = Array(repeating: 0, count: 24)
        for h in hours { bins[min(23, max(0, Int(h)))] += 1 }
        var best = (start: 0, count: -1, mid: -1)
        for start in 0..<24 {
            let mid = bins[(start + 1) % 24]
            let count = bins[start] + mid + bins[(start + 2) % 24]
            if count > best.count || (count == best.count && mid > best.mid) {
                best = (start, count, mid)
            }
        }
        return (best.start, best.count)
    }

    /// Two stable values in 0..<1 from an id (FNV-1a). `hashValue` is
    /// reseeded on every launch, which would move the lights around.
    static func seeds(_ id: String) -> (Double, Double) {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in id.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        h ^= h >> 29; h = h &* 0xbf58_476d_1ce4_e5b9; h ^= h >> 32
        return (Double(h & 0xFFFF_FFFF) / 4_294_967_296, Double(h >> 32) / 4_294_967_296)
    }

    /// Rarest first; then a notable plane, one with a photo, the earliest.
    private static func starRank(_ c: Catch) -> (Int, Int, Int, Double) {
        (c.resolvedRarity.ordinal,
         c.claimsNotable ? 1 : 0,
         c.photoFilename == nil ? 0 : 1,
         -c.caughtAt.timeIntervalSince1970)
    }

    private static func star(_ c: Catch, light: Int, day: String, name: String?, isFirst: Bool) -> Star {
        let route: String? = switch (clean(c.originIata ?? c.originIcao), clean(c.destIata ?? c.destIcao)) {
        case let (o?, d?): "\(o) → \(d)"
        case let (o?, nil): "From \(o)"
        case let (nil, d?): "To \(d)"
        default: nil
        }
        let focus: CGPoint? = if let x = c.photoFocusX, let y = c.photoFocusY { CGPoint(x: x, y: y) } else { nil }
        let notable = c.claimsNotable
            ? NotablePlane(kind: c.notableKind, label: c.notableLabel, name: c.notableName) : nil
        return Star(
            light: light,
            isFirstCatch: isFirst,
            name: name ?? title(c),
            title: title(c),
            rarity: c.resolvedRarity,
            dayKey: day,
            route: route,
            photoFilename: c.photoFilename,
            focus: focus,
            notable: notable.map { n in n.name.map { "\(n.label) · \($0)" } ?? n.label }
        )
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

    /// "Saturday, October 10"
    static func weekday(_ key: String, locale: Locale = .current) -> String {
        date(key).map { formatter("EEEEMMMMd", locale).string(from: $0) } ?? key
    }

    /// "October", for 1…12.
    static func month(_ m: Int, locale: Locale = .current) -> String {
        date(String(format: "2026-%02d-15", m)).map { formatter("LLLL", locale).string(from: $0) } ?? ""
    }

    /// "J F M A …"
    static func monthLetters(locale: Locale = .current) -> [String] {
        var cal = Calendar(identifier: .gregorian)
        cal.locale = locale
        return cal.veryShortStandaloneMonthSymbols
    }

    /// "4 PM", or "16:00" where people use the 24-hour clock.
    static func hour(_ h: Int, locale: Locale = .current) -> String {
        // "j" alone gives a bare "16" on a 24-hour clock.
        let h24 = DateFormatter.dateFormat(fromTemplate: "j", options: 0, locale: locale)?.contains("H") ?? false
        return clock(minutes: ((h % 24) + 24) % 24 * 60, template: h24 ? "jmm" : "j", locale: locale)
    }

    /// "4:05 PM"
    static func clock(minutes: Int, template: String = "jmm", locale: Locale = .current) -> String {
        let d = Date(timeIntervalSince1970: Double(minutes) * 60)
        return formatter(template, locale).string(from: d)
    }

    static func time(_ e: YearWrapped.DayEntry, locale: Locale = .current) -> String {
        e.hourOnly ? hour(e.minutes / 60, locale: locale) : clock(minutes: e.minutes, locale: locale)
    }
}
