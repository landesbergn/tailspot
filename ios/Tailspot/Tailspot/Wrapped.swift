//
//  Wrapped.swift
//  Tailspot
//
//  Tailspot Wrapped: the year in review. A tap-through story of the user's
//  calendar year of catches (WrappedViews.swift draws it), shown from
//  December 1 to January 31 and ending on a shareable "boarding pass".
//
//  Everything is computed on the device from the Hangar, like the weekly
//  recap (WeeklyRecap.swift). The work is split in two, and both
//  halves run off the main thread (WrappedStoryHost reads the Hangar through
//  HangarBackgroundWork):
//   1. `WrappedRow.rows(year:from:)` copies the year's catches into plain
//      values, so no `Catch` leaves the context that fetched it.
//   2. `Wrapped.build(year:rows:)` is pure: it only counts and ranks, and
//      tests call it directly with hand-made rows.
//
//  The year a catch belongs to comes from its frozen local day key
//  (Streaks.dayKey), so a catch lands in the same year here as it does for
//  the streak, even after a timezone change.
//

import Foundation
import SwiftData

// MARK: - Input rows

/// One catch of the year, as plain values.
nonisolated struct WrappedRow: Sendable, Equatable {
    var dayKey: String
    var caughtAt: Date
    /// Lowercased hex: the airframe identity.
    var icao24: String
    /// Trimmed, uppercased ICAO type designator, or nil.
    var typecode: String?
    /// "Boeing 737-800", or nil when the type is unknown.
    var typeName: String?
    /// Airline / operator name. nil for private flights and unknown operators.
    var operatorName: String?
    var rarity: Rarity
    var points: Int
    /// What the catch is called on its card: callsign, else registration, else hex.
    var title: String
    var originIcao: String?
    var destIcao: String?
    /// IATA code when known ("SFO"), else the ICAO code.
    var originDisplay: String?
    var destDisplay: String?
    var altitudeMeters: Double?
    var velocityMps: Double?
    var slantMeters: Double
    var country: String?
    var placeName: String?
    var photoFilename: String?
    var focusX: Double?
    var focusY: Double?
    /// This was the airframe's first-ever catch (across the whole Hangar).
    var isNewAirframe: Bool
    /// This was the typecode's first-ever catch.
    var isNewType: Bool

    /// The year's rows, from the whole Hangar (first-ever catches are judged
    /// across every year, so "new" means new to the Hangar).
    static func rows(year: Int, from catches: [Catch], timeZone: TimeZone = .current) -> [WrappedRow] {
        let prefix = String(format: "%04d-", year)
        var firstOfAirframe: [String: Date] = [:]
        var firstOfType: [String: Date] = [:]
        var inYear: [(Catch, String)] = []
        for c in catches where !c.isDeleted {
            let tail = c.icao24.lowercased()
            if firstOfAirframe[tail].map({ c.caughtAt < $0 }) ?? true { firstOfAirframe[tail] = c.caughtAt }
            if let tc = Wrapped.normalizedTypecode(c.typecode),
               firstOfType[tc].map({ c.caughtAt < $0 }) ?? true { firstOfType[tc] = c.caughtAt }
            let day = Streaks.dayKey(for: c, timeZone: timeZone)
            if day.hasPrefix(prefix) { inYear.append((c, day)) }
        }
        return inYear.map { c, day in
            let tail = c.icao24.lowercased()
            let tc = Wrapped.normalizedTypecode(c.typecode)
            let isNewType = tc.map { firstOfType[$0] == c.caughtAt } ?? false
            let airline = Airlines.operatorLabel(operatorName: c.operatorName, callsign: c.callsign)
            let isPrivate = airline == "Private" || airline == "Operator unknown"
            return WrappedRow(
                dayKey: day,
                caughtAt: c.caughtAt,
                icao24: tail,
                typecode: tc,
                typeName: AircraftNaming.canonical(
                    typecode: c.typecode, manufacturer: c.manufacturer, model: c.model
                ).displayName,
                operatorName: isPrivate ? nil : airline,
                rarity: c.resolvedRarity,
                points: c.pointsLedger(localFirstOfType: isNewType).total,
                title: Wrapped.cardTitle(callsign: c.callsign, registration: c.registration, icao24: c.icao24),
                originIcao: c.originIcao,
                destIcao: c.destIcao,
                originDisplay: c.displayOrigin,
                destDisplay: c.displayDest,
                altitudeMeters: c.altitudeMeters,
                velocityMps: c.velocityMps,
                slantMeters: c.slantDistanceMeters,
                country: Wrapped.countryKey(c.country),
                placeName: c.placeName,
                photoFilename: c.photoFilename,
                focusX: c.photoFocusX,
                focusY: c.photoFocusY,
                isNewAirframe: firstOfAirframe[tail] == c.caughtAt,
                isNewType: isNewType
            )
        }
    }
}

// MARK: - The year

nonisolated struct Wrapped: Sendable, Equatable {

    /// A name and how many times it was caught ("Boeing 737-800", 42).
    /// Names are unique within a board (types are grouped by name), so the
    /// name is the identity.
    struct Ranked: Sendable, Equatable, Identifiable {
        let name: String
        /// Short code shown beside the name on the board ("B738", "SWA"), if any.
        let code: String?
        let count: Int
        var id: String { name }
    }

    /// One catch worth naming on a page.
    struct Moment: Sendable, Equatable {
        let title: String
        let typeName: String?
        let rarity: Rarity
        let route: String?
        let caughtAt: Date
        let dayKey: String
        let photoFilename: String?
        let focusX: Double?
        let focusY: Double?
        /// The record's reading (meters, m/s or slant meters), when it is one.
        let value: Double?

        var focus: CGPoint? {
            guard let focusX, let focusY else { return nil }
            return CGPoint(x: focusX, y: focusY)
        }
    }

    /// The longest flight among the year's catches, airport to airport.
    struct Route: Sendable, Equatable {
        let title: String
        let from: String
        let to: String
        let fromCity: String
        let toCity: String
        let meters: Double
    }

    let year: Int
    let catchCount: Int
    /// Different airframes caught this year.
    let airframes: Int
    /// Airframes caught for the first time ever this year.
    let newAirframes: Int
    /// Different typecodes caught this year.
    let types: Int
    let newTypes: Int
    /// Days with at least one catch.
    let activeDays: Int
    let points: Int
    /// Catches per month, January first.
    let monthCounts: [Int]
    /// Longest run of consecutive days with a catch, inside the year.
    let longestRun: Int
    /// The busiest single day ("yyyy-MM-dd") and its count.
    let busiestDayKey: String?
    let busiestDayCount: Int
    /// Catches per tier, aligned with `Rarity.allCases` (common first).
    let tierCounts: [Int]
    let topTypes: [Ranked]
    let topOperators: [Ranked]
    let operators: Int
    /// Catches with no airline: private, GA, military, unknown.
    let privateCount: Int
    /// Different airports on the routes of the year's catches.
    let airports: Int
    let longestRoute: Route?
    let countries: [String]
    let places: Int
    /// Catches that have a place name (older rows and failed geocodes don't).
    let placedCount: Int
    let topPlace: Ranked?
    let rarest: Moment
    let firstCatch: Moment
    let highest: Moment?
    let fastest: Moment?
    let closest: Moment?

    /// Fewer catches than this and the year gets no Wrapped: a two-card
    /// story would only underline how little there is.
    static let minimumCatches = 3

    // MARK: Build

    /// The year in review, or nil when it has fewer than `minimumCatches`.
    /// `airports` resolves route endpoints to cities and coordinates (the
    /// bundled table; tests pass their own).
    static func build(
        year: Int,
        rows: [WrappedRow],
        airports: [String: GuessAirport] = GuessOptions.airportsByIcao
    ) -> Wrapped? {
        let rows = rows.sorted { $0.caughtAt < $1.caughtAt }
        guard rows.count >= minimumCatches, let first = rows.first else { return nil }

        var months = Array(repeating: 0, count: 12)
        var days: [String: Int] = [:]
        var tiers = Array(repeating: 0, count: Rarity.allCases.count)
        // Keyed by display name: two typecodes can share one ("E75L" and
        // "E75S" are both Embraer 175), and the board shows names. The first
        // typecode seen labels the tile.
        var types: [String: (code: String, count: Int)] = [:]
        var typecodes = Set<String>()
        var newTypeSet = Set<String>()
        var newAirframeSet = Set<String>()
        var operatorCounts: [String: (code: String?, count: Int)] = [:]
        var placeCounts: [String: Int] = [:]
        var countries: [String] = []
        var airframes = Set<String>()
        var airportSet = Set<String>()
        var privateCount = 0, points = 0

        for r in rows {
            if let m = month(of: r.dayKey) { months[m - 1] += 1 }
            days[r.dayKey, default: 0] += 1
            if let i = Rarity.allCases.firstIndex(of: r.rarity) { tiers[i] += 1 }
            airframes.insert(r.icao24)
            // Distinct, not per row: every plane of one multi-catch press
            // shares a `caughtAt`, so two can both be "first of type".
            if r.isNewAirframe { newAirframeSet.insert(r.icao24) }
            points += r.points
            if let tc = r.typecode {
                typecodes.insert(tc)
                if r.isNewType { newTypeSet.insert(tc) }
                let name = r.typeName ?? tc
                types[name] = (types[name]?.code ?? tc, (types[name]?.count ?? 0) + 1)
            }
            if let op = r.operatorName {
                let prior = operatorCounts[op]
                operatorCounts[op] = (prior?.code ?? code(callsignOf: r.title), (prior?.count ?? 0) + 1)
            } else {
                privateCount += 1
            }
            if let place = trimmed(r.placeName) { placeCounts[place, default: 0] += 1 }
            if let country = trimmed(r.country), !countries.contains(country) { countries.append(country) }
            for ident in [r.originIcao, r.destIcao].compactMap({ normalizedTypecode($0) }) {
                airportSet.insert(ident)
            }
        }

        let busiest = days.max { a, b in a.value == b.value ? a.key > b.key : a.value < b.value }

        let topTypes = types
            .map { Ranked(name: $0.key, code: $0.value.code, count: $0.value.count) }
            .sorted(by: rankOrder)
        let topOperators = operatorCounts
            .map { Ranked(name: $0.key, code: $0.value.code, count: $0.value.count) }
            .sorted(by: rankOrder)
        let topPlace = placeCounts
            .map { Ranked(name: $0.key, code: nil, count: $0.value) }
            .sorted(by: rankOrder)
            .first

        // Records. Readings at or under zero are missing data, not records.
        let highest = rows.filter { ($0.altitudeMeters ?? 0) > 0 }
            .max { ($0.altitudeMeters ?? 0) < ($1.altitudeMeters ?? 0) }
        let fastest = rows.filter { ($0.velocityMps ?? 0) > 0 }
            .max { ($0.velocityMps ?? 0) < ($1.velocityMps ?? 0) }
        let closest = rows.filter { $0.slantMeters > 0 }
            .min { $0.slantMeters < $1.slantMeters }

        // The rarest: highest tier, then a photo, then a first-of-type, then
        // the most recent (the weekly recap's standout order).
        let rarest = rows.max { a, b in standoutRank(a) < standoutRank(b) } ?? first

        return Wrapped(
            year: year,
            catchCount: rows.count,
            airframes: airframes.count,
            newAirframes: newAirframeSet.count,
            types: typecodes.count,
            newTypes: newTypeSet.count,
            activeDays: days.count,
            points: points,
            monthCounts: months,
            longestRun: longestRun(Set(days.keys)),
            busiestDayKey: busiest?.key,
            busiestDayCount: busiest?.value ?? 0,
            tierCounts: tiers,
            topTypes: Array(topTypes.prefix(5)),
            topOperators: Array(topOperators.prefix(5)),
            operators: operatorCounts.count,
            privateCount: privateCount,
            airports: airportSet.count,
            longestRoute: longestRoute(rows, airports: airports),
            countries: countries,
            places: placeCounts.count,
            placedCount: placeCounts.values.reduce(0, +),
            topPlace: topPlace,
            rarest: moment(rarest),
            firstCatch: moment(first),
            highest: highest.map { moment($0, value: $0.altitudeMeters) },
            fastest: fastest.map { moment($0, value: $0.velocityMps) },
            closest: closest.map { moment($0, value: $0.slantMeters) }
        )
    }

    // MARK: Derived

    /// Index into `monthCounts` of the busiest month, or nil for an empty year.
    var busiestMonth: Int? {
        guard let peak = monthCounts.max(), peak > 0 else { return nil }
        return monthCounts.firstIndex(of: peak)
    }

    var activeMonths: Int { monthCounts.filter { $0 > 0 }.count }

    /// Catches with a place name other than the most frequent one.
    var awayFromTopPlace: Int { placedCount - (topPlace?.count ?? 0) }

    func count(_ tier: Rarity) -> Int {
        Rarity.allCases.firstIndex(of: tier).map { tierCounts[$0] } ?? 0
    }

    /// Catches above Common.
    var aboveCommon: Int { catchCount - count(.common) }

    /// The highest tier caught this year.
    var topTier: Rarity {
        Rarity.allCases.last { count($0) > 0 } ?? .common
    }

    // MARK: Pieces

    static func normalizedTypecode(_ raw: String?) -> String? {
        guard let t = raw?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              !t.isEmpty else { return nil }
        return t
    }

    static func cardTitle(callsign: String?, registration: String?, icao24: String) -> String {
        if let cs = Callsign.clean(callsign) { return cs }
        if let reg = trimmed(registration) { return reg.uppercased() }
        return icao24.uppercased()
    }

    private static func trimmed(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /// One key per country. `Catch.country` is the ISO region code when the
    /// geocoder had one, else the country's display name (ReverseGeocode),
    /// so a name is mapped back to its code where it matches one, in English
    /// or the device language. Unknown names pass through.
    static func countryKey(_ raw: String?) -> String? {
        guard let t = trimmed(raw) else { return nil }
        if t.count <= 3 { return t.uppercased() }
        return regionCodesByName[t.lowercased()] ?? t
    }

    private static let regionCodesByName: [String: String] = {
        var map: [String: String] = [:]
        let locales = [Locale(identifier: "en_US"), Locale.current]
        for region in Locale.Region.isoRegions {
            let code = region.identifier
            guard code.count == 2 else { continue }
            for locale in locales {
                if let name = locale.localizedString(forRegionCode: code) {
                    map[name.lowercased()] = code
                }
            }
        }
        return map
    }()

    /// Month 1–12 of a "yyyy-MM-dd" key.
    static func month(of key: String) -> Int? {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), (1...12).contains(m) else { return nil }
        return m
    }

    /// The airline designator of an airline-format callsign ("SWA" of "SWA1598").
    private static func code(callsignOf title: String) -> String? {
        Airlines.isAirlineFormat(title) ? String(title.prefix(3)) : nil
    }

    /// Most caught first; ties alphabetical so the board never reshuffles.
    private static func rankOrder(_ a: Ranked, _ b: Ranked) -> Bool {
        a.count == b.count ? a.name < b.name : a.count > b.count
    }

    /// Longest run of consecutive day keys.
    static func longestRun(_ days: Set<String>) -> Int {
        var best = 0
        for day in days {
            // Count only from the first day of a run.
            if let prev = Streaks.key(byAdding: -1, to: day), days.contains(prev) { continue }
            var run = 1
            var cursor = day
            while let next = Streaks.key(byAdding: 1, to: cursor), days.contains(next) {
                run += 1
                cursor = next
            }
            best = max(best, run)
        }
        return best
    }

    private static func standoutRank(_ r: WrappedRow) -> (Int, Int, Int, Date) {
        (r.rarity.basePoints, r.photoFilename == nil ? 0 : 1, r.isNewType ? 1 : 0, r.caughtAt)
    }

    private static func routeLabel(_ r: WrappedRow) -> String? {
        switch (r.originDisplay, r.destDisplay) {
        case let (o?, d?): "\(o) → \(d)"
        case let (o?, nil): "From \(o)"
        case let (nil, d?): "To \(d)"
        default: nil
        }
    }

    private static func moment(_ r: WrappedRow, value: Double? = nil) -> Moment {
        Moment(title: r.title, typeName: r.typeName, rarity: r.rarity, route: routeLabel(r),
               caughtAt: r.caughtAt, dayKey: r.dayKey, photoFilename: r.photoFilename,
               focusX: r.focusX, focusY: r.focusY, value: value)
    }

    /// The longest airport-to-airport route among the rows whose two
    /// endpoints both resolve. Same-airport hops don't count.
    static func longestRoute(_ rows: [WrappedRow], airports: [String: GuessAirport]) -> Route? {
        var best: Route?
        for r in rows {
            guard let o = normalizedTypecode(r.originIcao), let d = normalizedTypecode(r.destIcao), o != d,
                  let a = airports[o], let b = airports[d] else { continue }
            let meters = Geo.distance(fromLat: a.lat, lon: a.lon, toLat: b.lat, lon: b.lon)
            guard meters > (best?.meters ?? 0) else { continue }
            best = Route(
                title: r.title,
                from: a.iata.isEmpty ? a.icao : a.iata,
                to: b.iata.isEmpty ? b.icao : b.iata,
                fromCity: a.city, toCity: b.city, meters: meters
            )
        }
        return best
    }
}

// MARK: - Season

/// When Wrapped is offered: all of December for the year that is ending,
/// and all of January for the year just ended.
nonisolated enum WrappedSeason {
    /// The year to show on `todayKey` ("yyyy-MM-dd"), or nil out of season.
    static func year(todayKey: String) -> Int? {
        let parts = todayKey.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        switch parts[1] {
        case 12: return parts[0]
        case 1: return parts[0] - 1
        default: return nil
        }
    }

    static func year(now: Date = Date(), timeZone: TimeZone = .current) -> Int? {
        #if DEBUG
        // Launch-argument override (`-tailspot.debug.wrappedAnyDate YES`), so
        // the story can be looked at out of season. Release never reads it.
        if UserDefaults.standard.bool(forKey: debugAnyDateKey) {
            return year(todayKey: Streaks.dayKey(for: now, timeZone: timeZone))
                ?? Calendar(identifier: .gregorian).component(.year, from: now)
        }
        #endif
        return year(todayKey: Streaks.dayKey(for: now, timeZone: timeZone))
    }

    #if DEBUG
    static let debugAnyDateKey = "tailspot.debug.wrappedAnyDate"
    #endif

    /// Cheap check for the entry points: does `year` have enough catches?
    /// One pass over day keys, no ranking.
    @MainActor
    static func hasWrapped(year: Int, catches: [Catch], timeZone: TimeZone = .current) -> Bool {
        let prefix = String(format: "%04d-", year)
        var n = 0
        for c in catches where Streaks.dayKey(for: c, timeZone: timeZone).hasPrefix(prefix) {
            n += 1
            if n >= Wrapped.minimumCatches { return true }
        }
        return false
    }
}

// MARK: - When the Hangar shows the banner

nonisolated enum WrappedPresentation {
    /// The year whose banner the user closed (or watched to the end).
    static let dismissedYearKey = "tailspot.wrapped.dismissedYear"
    /// The year whose banner already sent `wrapped_shown`.
    static let shownYearKey = "tailspot.wrapped.shownYear"

    static func shouldShowBanner(year: Int?, dismissedYear: Int) -> Bool {
        guard let year else { return false }
        return year != dismissedYear
    }
}

// MARK: - Telemetry

enum WrappedTelemetry {
    static let shownEvent = "wrapped_shown"
    static let openedEvent = "wrapped_opened"
    static let pageViewedEvent = "wrapped_page_viewed"
    static let completedEvent = "wrapped_completed"
    static let sharedEvent = "wrapped_shared"
    static let dismissedEvent = "wrapped_dismissed"

    /// App Store campaign for installs that come from a shared Wrapped.
    static let campaign = "Tailspot Wrapped"

    static func fire(_ event: String, year: Int, _ extra: [String: AnalyticsValue] = [:]) {
        Analytics.capture(event, ["year": .int(year)].merging(extra) { _, new in new })
    }

    nonisolated static func properties(_ w: Wrapped) -> [String: AnalyticsValue] {
        [
            "catch_count": .int(w.catchCount),
            "types": .int(w.types),
            "active_days": .int(w.activeDays),
            "top_tier": .string(w.topTier.rawValue),
        ]
    }
}
